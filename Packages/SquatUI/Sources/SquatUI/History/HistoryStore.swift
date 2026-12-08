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

    /// Saves a finished session as a new entry (`id` new unless given). `videoSource` (if any) is copied to
    /// `video.mov`; `thumbnail` is JPEG data. Atomic: either the whole entry appears or nothing does.
    @discardableResult
    public func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?, id: UUID = UUID()) throws -> HistoryEntry {
        try save(session, thumbnail: thumbnail, video: videoSource.map(HistoryVideoSource.full), id: id)
    }

    /// STUB (T4a): `.trimmed` is cloned like `.full`; the engineer implements the export.
    @discardableResult
    public func save(_ session: AnalysisSession, thumbnail: Data, video: HistoryVideoSource?, id: UUID = UUID()) throws -> HistoryEntry {
        let videoSource = video?.url
        let date = now()
        let entry = HistoryEntry(
            id: id, createdAt: date, updatedAt: date, pipelineVersion: pipelineVersion, hasVideo: videoSource != nil,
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
            if let videoSource {
                // copyItem clones on APFS, so keeping the video costs no extra space until either copy changes.
                try fileManager.copyItem(at: videoSource, to: staged.appendingPathComponent(Self.videoFileName))
            }
            try Self.encode(entry).write(to: staged.appendingPathComponent(Self.entryFileName))
            try fileManager.moveItem(at: staged, to: directory(for: id))
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
        return entry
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
    public func updateChoice(id: UUID, session: AnalysisSession) throws -> HistoryEntry {
        try updateChoice(id: id, session: session, video: nil)
    }

    /// STUB (T4a): `video` is ignored; the engineer implements the re-export.
    @discardableResult
    public func updateChoice(id: UUID, session: AnalysisSession, video: HistoryVideoSource?) throws -> HistoryEntry {
        var entry = try existingEntry(id)
        entry.choice = StoredChoice(session.choice)
        entry.anchor = Self.anchor(for: session)
        entry.summary = Self.summary(of: session)
        entry.analyzerConfiguration = StoredAnalyzerConfiguration(session.analyzerConfiguration)
        // The re-pick was measured (and its track ids assigned) by the current pipeline.
        entry.pipelineVersion = pipelineVersion
        entry.updatedAt = now()
        try Self.encode(entry).write(to: directory(for: id).appendingPathComponent(Self.entryFileName), options: .atomic)
        return entry
    }

    public func delete(_ id: UUID) throws {
        let dir = directory(for: id)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try fileManager.removeItem(at: dir)
    }

    /// Removes every entry (readable or not) and any staging leftovers; the root itself stays.
    public func deleteAll() throws {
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
