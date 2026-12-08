import Foundation
import SquatCore
import SquatPipeline

/// Where a saved video comes from (T4a).
public enum HistoryVideoSource: Sendable, Equatable {
    /// Clone the file as is.
    case full(URL)
    /// Export only `segments` (source player time) of the file; an export failure saves the entry without a video.
    case trimmed(URL, segments: [Range<TimeInterval>])

    public var url: URL {
        switch self {
        case let .full(url), let .trimmed(url, _): url
        }
    }
}

/// Saved analyses on disk (plain files, D2).
///
/// Layout: `<root>/<uuid>/{entry.json, candidates.sqdc, thumb.jpg, video.mov?}`. A save is written into
/// `<root>/.staging/<uuid>` and renamed into place, so an entry either appears whole or not at all; leftovers
/// in `.staging` are swept by `prepare()` at launch. Directories that cannot be read (corrupt or from a newer
/// app) are listed as unreadable and never deleted automatically.
public actor HistoryStore {
    public nonisolated let root: URL
    private let pipelineVersion: Int
    private let now: @Sendable () -> Date
    private let exporter: any TrimmedVideoExporting
    /// Bumped by `deleteAll`. A save or re-pick that suspended (export) checks it before writing anything into
    /// the root, so nothing reappears after "Delete all".
    private var deleteAllGeneration = 0

    /// Thrown internally when a `deleteAll` ran while a save was suspended; the staged directory is removed.
    struct DeletedDuringSave: Error {}

    static let entryFileName = "entry.json"
    static let candidatesFileName = "candidates.sqdc"
    static let thumbnailFileName = "thumb.jpg"
    static let videoFileName = "video.mov"
    static let stagingDirectoryName = ".staging"

    /// - Parameters:
    ///   - pipelineVersion: the "current" version (injectable for tests).
    ///   - now: clock for `createdAt`/`updatedAt`.
    public init(
        root: URL, pipelineVersion: Int = PipelineVersion.current, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(root: root, pipelineVersion: pipelineVersion, now: now, exporter: LiveTrimmedVideoExporter())
    }

    /// Test seam: the exporter used for `.trimmed` sources.
    init(
        root: URL, pipelineVersion: Int = PipelineVersion.current, now: @escaping @Sendable () -> Date = { Date() },
        exporter: any TrimmedVideoExporting
    ) {
        self.root = root
        self.pipelineVersion = pipelineVersion
        self.now = now
        self.exporter = exporter
    }

    /// Application Support/History.
    public static func defaultRoot() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("History", isDirectory: true)
    }

    private var fileManager: FileManager { FileManager.default }
    private var stagingRoot: URL { root.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true) }

    /// Creates the root, marks it excluded from backup, deletes everything under `.staging`.
    public func prepare() throws {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = root
        try url.setResourceValues(values)
        if fileManager.fileExists(atPath: stagingRoot.path) {
            try fileManager.removeItem(at: stagingRoot)
        }
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    }

    /// Saves a finished session as a new entry (`id` new unless given). `videoSource` (if any) is cloned to
    /// `video.mov`; `thumbnail` is JPEG data. Atomic: either the whole entry appears or nothing does.
    @discardableResult
    public func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?, id: UUID = UUID()) async throws -> HistoryEntry {
        try await save(session, thumbnail: thumbnail, video: videoSource.map(HistoryVideoSource.full), id: id)
    }

    /// Saves a finished session as a new entry (`id` new unless given). Atomic: either the whole entry appears or
    /// nothing does.
    ///
    /// - `.full`, or `.trimmed` with no segments: the file is cloned to `video.mov` (`trimmedVideo == nil`).
    /// - `.trimmed` with segments: the exporter writes `video.mov` inside the staged directory, before it is moved
    ///   into place. Any export error (cancellation included) removes what it wrote and saves the entry without a
    ///   video (`hasVideo == false`, `trimmedVideo == nil`); it is never rethrown.
    @discardableResult
    public func save(
        _ session: AnalysisSession, thumbnail: Data, video: HistoryVideoSource?, id: UUID = UUID()
    ) async throws -> HistoryEntry {
        let generation = deleteAllGeneration
        let date = now()
        var entry = HistoryEntry(
            id: id, createdAt: date, updatedAt: date, pipelineVersion: pipelineVersion, hasVideo: false,
            choice: StoredChoice(session.choice), anchor: Self.anchor(for: session),
            analyzerConfiguration: StoredAnalyzerConfiguration(session.analyzerConfiguration),
            summary: Self.summary(of: session))

        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let staged = stagingRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            if fileManager.fileExists(atPath: staged.path) { try fileManager.removeItem(at: staged) }
            try fileManager.createDirectory(at: staged, withIntermediateDirectories: false)
            try CandidateSetCodec.encode(session.candidates)
                .write(to: staged.appendingPathComponent(Self.candidatesFileName))
            try thumbnail.write(to: staged.appendingPathComponent(Self.thumbnailFileName))
            if let video {
                let destination = staged.appendingPathComponent(Self.videoFileName)
                switch try await stageVideo(video, at: destination) {
                case let .kept(trimmed):
                    entry.hasVideo = true
                    entry.trimmedVideo = trimmed
                case .notKept:
                    break
                }
            }
            try Self.encode(entry).write(to: staged.appendingPathComponent(Self.entryFileName))
            guard generation == deleteAllGeneration else { throw DeletedDuringSave() }
            try fileManager.moveItem(at: staged, to: directory(for: id))
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
        return entry
    }

    private enum StagedVideo { case kept(StoredTrimmedVideo?), notKept }

    /// Writes `video` to `destination` (which must not exist). A clone error is thrown (the caller decides);
    /// an export error removes any partial file and returns `.notKept`.
    private func stageVideo(_ video: HistoryVideoSource, at destination: URL) async throws -> StagedVideo {
        switch video {
        case let .trimmed(source, segments) where !segments.isEmpty:
            do {
                try await exporter.export(source: source, segments: segments, to: destination)
                return .kept(StoredTrimmedVideo(ranges: segments))
            } catch {
                try? fileManager.removeItem(at: destination)
                return .notKept
            }
        case let .full(source), let .trimmed(source, _):
            // copyItem clones on APFS, so keeping the video costs no extra space until either copy changes.
            try fileManager.copyItem(at: source, to: destination)
            return .kept(nil)
        }
    }

    /// Reads `entry.json` files only. Newest `createdAt` first, then unreadable ones (by directory name).
    /// `.staging` and stray files are ignored. Nothing is deleted.
    public func list() throws -> [HistoryListing] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        var entries: [HistoryEntry] = []
        var unreadable: [UnreadableHistoryEntry] = []
        for name in try fileManager.contentsOfDirectory(atPath: root.path) where !name.hasPrefix(".") {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            switch readEntry(in: dir, directoryName: name) {
            case let .success(entry):
                entries.append(entry)
            case let .failure(failure):
                unreadable.append(UnreadableHistoryEntry(
                    directoryName: name, reason: failure.reason, bytes: (try? Self.bytes(under: dir)) ?? 0))
            }
        }
        entries.sort { a, b in
            a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id.uuidString < b.id.uuidString
        }
        unreadable.sort { $0.directoryName < $1.directoryName }
        return entries.map(HistoryListing.entry) + unreadable.map(HistoryListing.unreadable)
    }

    /// Decodes the candidates and rebuilds the session with `PosePipeline` off the main thread.
    ///
    /// When the entry was measured with another pipeline version, a stored `.track` choice is replaced by a
    /// `.point` at the stored median anchor (track ids may differ between versions); if that point finds
    /// nobody, the stored track id is used when it still exists.
    public func load(_ id: UUID) async throws -> LoadedHistoryEntry {
        let dir = directory(for: id)
        let entry = try existingEntry(id)
        let candidatesData: Data
        do {
            candidatesData = try Data(contentsOf: dir.appendingPathComponent(Self.candidatesFileName))
        } catch {
            throw HistoryStoreError.unreadable
        }
        let videoFile = dir.appendingPathComponent(Self.videoFileName)
        let videoURL = entry.hasVideo && fileManager.fileExists(atPath: videoFile.path) ? videoFile : nil
        let remeasured = entry.pipelineVersion != pipelineVersion

        // Detached so the CPU work never runs on the caller's (possibly main) actor nor blocks this store.
        let session = try await Task.detached(priority: .userInitiated) {
            let set: CandidateSet
            do {
                set = try CandidateSetCodec.decode(candidatesData)
            } catch {
                throw HistoryStoreError.unreadable
            }
            return Self.rebuild(set: set, entry: entry, remeasured: remeasured, videoURL: videoFile)
        }.value
        return LoadedHistoryEntry(entry: entry, session: session, videoURL: videoURL, remeasured: remeasured)
    }

    /// Stores `session.choice` (+ anchor, summary, updatedAt) for an existing entry after a re-pick.
    @discardableResult
    public func updateChoice(id: UUID, session: AnalysisSession) async throws -> HistoryEntry {
        try await updateChoice(id: id, session: session, video: nil)
    }

    /// Stores `session.choice` (+ anchor, summary, updatedAt) for an existing entry after a re-pick, and, when
    /// `video` is given, replaces the saved video for the new person (`.trimmed` re-exports, `.full` clones).
    ///
    /// The new `video.mov` and `entry.json` are built in a staged copy of the entry directory and swapped in with
    /// one atomic directory exchange, so the file and `trimmedVideo` always change together. If staging the video
    /// fails (export error, clone error) or the swap fails, the old video and old segments are kept and only the
    /// choice is recorded; staging is left clean. `video: nil` leaves the video alone.
    @discardableResult
    public func updateChoice(id: UUID, session: AnalysisSession, video: HistoryVideoSource?) async throws -> HistoryEntry {
        let generation = deleteAllGeneration
        var entry = try existingEntry(id)
        var video = video
        // Same person windows as the saved file (or a full clone again): nothing to re-export.
        if entry.hasVideo, let requested = video {
            switch requested {
            case let .trimmed(_, segments) where !segments.isEmpty:
                if entry.trimmedVideo == StoredTrimmedVideo(ranges: segments) { video = nil }
            case .full, .trimmed:
                if entry.trimmedVideo == nil { video = nil }
            }
        }
        entry.choice = StoredChoice(session.choice)
        entry.anchor = Self.anchor(for: session)
        entry.summary = Self.summary(of: session)
        entry.analyzerConfiguration = StoredAnalyzerConfiguration(session.analyzerConfiguration)
        // The re-pick was measured (and its track ids assigned) by the current pipeline.
        entry.pipelineVersion = pipelineVersion
        entry.updatedAt = now()
        if let video, let swapped = await replaceVideo(of: entry, with: video, generation: generation) {
            return swapped
        }
        // While the export was running the entry may have been deleted; never resurrect it.
        guard generation == deleteAllGeneration else { throw HistoryStoreError.notFound }
        _ = try existingEntry(id)
        try Self.encode(entry).write(to: directory(for: id).appendingPathComponent(Self.entryFileName), options: .atomic)
        return entry
    }

    /// Stages a copy of the entry directory with the new video and `entry` (its video fields updated), then
    /// exchanges it with the live directory. Returns the written entry, or nil (nothing changed, staging clean)
    /// on any failure.
    private func replaceVideo(
        of entry: HistoryEntry, with video: HistoryVideoSource, generation: Int
    ) async -> HistoryEntry? {
        let staged = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: staged) }
        do {
            try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
            guard case let .kept(trimmed) = try await stageVideo(
                video, at: staged.appendingPathComponent(Self.videoFileName))
            else { return nil }
            guard generation == deleteAllGeneration else { return nil }
            let live = directory(for: entry.id)
            // The entry may have been deleted while the export ran.
            guard fileManager.fileExists(atPath: live.appendingPathComponent(Self.entryFileName).path) else { return nil }
            for name in try fileManager.contentsOfDirectory(atPath: live.path)
            where name != Self.videoFileName && name != Self.entryFileName {
                try fileManager.copyItem(at: live.appendingPathComponent(name), to: staged.appendingPathComponent(name))
            }
            var updated = entry
            updated.hasVideo = true
            updated.trimmedVideo = trimmed
            try Self.encode(updated).write(to: staged.appendingPathComponent(Self.entryFileName))
            try Self.exchange(staged, live)
            // `staged` now holds the old directory; the deferred removal deletes it.
            return updated
        } catch {
            return nil
        }
    }

    /// Atomically swaps two directories on the same volume (`renamex_np` with `RENAME_SWAP`).
    private static func exchange(_ a: URL, _ b: URL) throws {
        let result = a.withUnsafeFileSystemRepresentation { pa in
            b.withUnsafeFileSystemRepresentation { pb -> Int32 in
                guard let pa, let pb else { return -1 }
                return renamex_np(pa, pb, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    public func delete(_ id: UUID) throws {
        let dir = directory(for: id)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try fileManager.removeItem(at: dir)
    }

    /// Removes every entry (readable or not) and any staging leftovers; the root itself stays.
    public func deleteAll() throws {
        deleteAllGeneration += 1
        guard fileManager.fileExists(atPath: root.path) else { return }
        for name in try fileManager.contentsOfDirectory(atPath: root.path) {
            try fileManager.removeItem(at: root.appendingPathComponent(name))
        }
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    }

    /// Sum of file sizes under the root (including unreadable entries, excluding nothing).
    public func totalBytes() throws -> Int64 {
        guard fileManager.fileExists(atPath: root.path) else { return 0 }
        return try Self.bytes(under: root)
    }

    public nonisolated func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public nonisolated func thumbnailURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent(Self.thumbnailFileName)
    }

    // MARK: Reading entries

    private struct ReadFailure: Error { var reason: UnreadableHistoryEntry.Reason }

    /// Only the version field, so a newer format is recognised even if the rest no longer decodes.
    private struct VersionProbe: Decodable { var formatVersion: Int }

    private func readEntry(in dir: URL, directoryName: String) -> Result<HistoryEntry, ReadFailure> {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(Self.entryFileName)),
              let probe = try? JSONDecoder().decode(VersionProbe.self, from: data)
        else { return .failure(ReadFailure(reason: .corrupt)) }
        if probe.formatVersion > HistoryEntry.currentFormatVersion {
            return .failure(ReadFailure(reason: .unsupportedVersion(probe.formatVersion)))
        }
        guard probe.formatVersion >= 1,
              let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data),
              entry.id.uuidString == directoryName
        else { return .failure(ReadFailure(reason: .corrupt)) }
        return .success(entry)
    }

    private func existingEntry(_ id: UUID) throws -> HistoryEntry {
        let dir = directory(for: id)
        guard fileManager.fileExists(atPath: dir.appendingPathComponent(Self.entryFileName).path) else {
            throw HistoryStoreError.notFound
        }
        switch readEntry(in: dir, directoryName: id.uuidString) {
        case let .success(entry): return entry
        case .failure: throw HistoryStoreError.unreadable
        }
    }

    private static func encode(_ entry: HistoryEntry) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(entry)
    }

    private static func bytes(under dir: URL) throws -> Int64 {
        let fm = FileManager.default
        var sum: Int64 = 0
        for sub in try fm.subpathsOfDirectory(atPath: dir.path) {
            let attrs = try fm.attributesOfItem(atPath: dir.appendingPathComponent(sub).path)
            if attrs[.type] as? FileAttributeType == .typeRegular {
                sum += (attrs[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return sum
    }

    // MARK: Pure helpers

    static func summary(of session: AnalysisSession) -> HistoryRepSummary {
        let reps = session.report.analysis.reps
        return HistoryRepSummary(
            total: reps.count,
            passed: reps.filter { $0.verdict == .pass }.count,
            failed: reps.filter { $0.verdict == .fail }.count,
            uncertain: reps.filter { $0.verdict == .uncertain }.count)
    }

    /// Median anchor (x and y separately) of the track the session's choice resolves to, plus the frame whose
    /// detection anchor is nearest it (aspect-corrected, same metric as `.point` resolution). nil when the
    /// choice resolves to nobody.
    static func anchor(for session: AnalysisSession) -> StoredAnchor? {
        let selection = session.selection
        guard let id = selection.resolve(session.choice), let track = selection.track(id: id) else { return nil }
        let points: [(frame: Int, x: Double, y: Double)] = track.detections.compactMap { frame, det in
            guard let a = det.anchor, a.x.isFinite, a.y.isFinite else { return nil }
            return (frame, a.x, a.y)
        }
        guard !points.isEmpty else { return nil }
        let mx = median(points.map(\.x)), my = median(points.map(\.y))
        let aspect = selection.imageAspectRatio
        func distance(_ p: (frame: Int, x: Double, y: Double)) -> Double { hypot((p.x - mx) * aspect, p.y - my) }
        guard let nearest = points.min(by: { p, q in
            let dp = distance(p), dq = distance(q)
            return dp != dq ? dp < dq : p.frame < q.frame
        }) else { return nil }
        return StoredAnchor(x: mx, y: my, frameIndex: nearest.frame)
    }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// Stages 2 and 3 from stored candidates. Pure and synchronous (run detached in `load`).
    static func rebuild(set: CandidateSet, entry: HistoryEntry, remeasured: Bool, videoURL: URL) -> AnalysisSession {
        let configuration = entry.analyzerConfiguration.configuration
        let analyzer = SquatAnalyzer(configuration: configuration)
        let selection = SubjectSelection.select(from: set)
        var choice = entry.choice.choice
        if remeasured, case .track = choice, let a = entry.anchor {
            let point = SubjectChoice.point(x: a.x, y: a.y, frameIndex: a.frameIndex)
            // Prefer the stored position; keep the old id only if the position finds nobody but the id does.
            if selection.resolve(point) != nil || selection.resolve(choice) == nil { choice = point }
        }
        let report = PosePipeline.report(from: set, selection: selection, choice: choice, analyzer: analyzer)
        return AnalysisSession(
            videoURL: videoURL, candidates: set, selection: selection, choice: choice, report: report,
            analyzerConfiguration: configuration)
    }
}
