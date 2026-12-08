import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// Contract for T3.2 (HistoryEntry + HistoryStore). Every test uses its own temp root.
@Suite("HistoryStore")
struct HistoryStoreTests {
    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(
        pipelineVersion: Int = PipelineVersion.current, now: @escaping @Sendable () -> Date = { HistoryStoreTests.fixedNow }
    ) throws -> (HistoryStore, URL) {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, pipelineVersion: pipelineVersion, now: now)
        return (store, root)
    }

    private func ready(
        pipelineVersion: Int = PipelineVersion.current, now: @escaping @Sendable () -> Date = { HistoryStoreTests.fixedNow }
    ) async throws -> (HistoryStore, URL) {
        let (store, root) = try makeStore(pipelineVersion: pipelineVersion, now: now)
        try await store.prepare()
        return (store, root)
    }

    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    private func oneLifter() -> AnalysisSession { SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])])) }

    /// Two people side by side; returns the set and the pickable track ids left to right.
    private func twoPeople() -> (set: CandidateSet, left: TrackID, right: TrackID) {
        let set = SyntheticScene.candidates([
            SyntheticLifter(depths: [0.4, 0.4], cx: 0.25), SyntheticLifter(depths: [-0.3, -0.3], cx: 0.75),
        ])
        let sel = SubjectSelection.select(from: set)
        let ids = sel.pickableTracks()
        return (set, ids[0], ids[1])
    }

    private func readEntry(_ root: URL, _ id: UUID) throws -> HistoryEntry {
        let data = try Data(contentsOf: root.appendingPathComponent(id.uuidString).appendingPathComponent("entry.json"))
        return try JSONDecoder().decode(HistoryEntry.self, from: data)
    }

    private func writeEntry(_ entry: HistoryEntry, _ root: URL) throws {
        let enc = JSONEncoder()
        try enc.encode(entry).write(to: root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("entry.json"))
    }

    private static func regularFileBytes(under root: URL) throws -> Int64 {
        var sum: Int64 = 0
        for sub in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(sub).path)
            if attrs[.type] as? FileAttributeType == .typeRegular { sum += (attrs[.size] as? NSNumber)?.int64Value ?? 0 }
        }
        return sum
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: layout and save

    @Test func saveWritesTheDocumentedLayoutWithoutVideo() async throws {
        let (store, root) = try await ready()
        let session = oneLifter()
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)
        let dir = root.appendingPathComponent(entry.id.uuidString)
        #expect(exists(dir.appendingPathComponent("entry.json")))
        #expect(exists(dir.appendingPathComponent("candidates.sqdc")))
        #expect(try Data(contentsOf: dir.appendingPathComponent("thumb.jpg")) == jpeg)
        #expect(!exists(dir.appendingPathComponent("video.mov")))
        #expect(entry.hasVideo == false)
        #expect(entry.formatVersion == HistoryEntry.currentFormatVersion)
        #expect(entry.pipelineVersion == PipelineVersion.current)
        #expect(entry.createdAt == Self.fixedNow)
        #expect(try readEntry(root, entry.id) == entry)
        #expect(store.thumbnailURL(for: entry.id) == dir.appendingPathComponent("thumb.jpg"))
    }

    @Test func saveCopiesTheVideoWhenGiven() async throws {
        let (store, root) = try await ready()
        let src = try Fixtures.tempDirectory().appendingPathComponent("clip.mov")
        try Data("video-bytes".utf8).write(to: src)
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: src)
        #expect(entry.hasVideo)
        #expect(try Data(contentsOf: root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("video.mov")) == Data("video-bytes".utf8))
        #expect(exists(src), "the working copy is cloned, not moved")
    }

    @Test func saveRecordsSummaryAndLeavesNoStaging() async throws {
        let (store, root) = try await ready()
        let session = oneLifter()
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)
        let reps = session.report.analysis.reps
        #expect(entry.summary.total == reps.count)
        #expect(entry.summary.passed == reps.filter { $0.verdict == .pass }.count)
        #expect(entry.summary.failed == reps.filter { $0.verdict == .fail }.count)
        #expect(entry.summary.uncertain == reps.filter { $0.verdict == .uncertain }.count)
        #expect(entry.summary.total > 0)
        let staging = root.appendingPathComponent(".staging")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty ?? true)
    }

    @Test func failedSaveLeavesNothingBehind() async throws {
        let (store, root) = try await ready()
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).mov")
        await #expect(throws: (any Error).self) {
            try await store.save(oneLifter(), thumbnail: jpeg, videoSource: missing)
        }
        #expect(try await store.list().isEmpty)
        let visible = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".staging" }
        #expect(visible.isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".staging").path))?.isEmpty ?? true)
    }

    // MARK: launch housekeeping

    @Test func prepareSweepsStagingAndKeepsEntries() async throws {
        let (store, root) = try await ready()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let junk = root.appendingPathComponent(".staging/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: junk.appendingPathComponent("candidates.sqdc"))
        try await store.prepare()
        #expect(!exists(junk))
        #expect(try await store.list().count == 1)
        #expect(exists(root.appendingPathComponent(entry.id.uuidString)))
    }

    @Test func rootIsExcludedFromBackup() async throws {
        let (_, root) = try await ready()
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    // MARK: list

    @Test func listReadsEntryJsonOnlyAndIsNewestFirst() async throws {
        let clock = Box(Date(timeIntervalSince1970: 1_000))
        let (store, root) = try await ready(now: { clock.value })
        let a = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        clock.value = Date(timeIntervalSince1970: 2_000)
        let b = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        for e in [a, b] {  // list must not touch the heavy files
            try FileManager.default.removeItem(at: root.appendingPathComponent(e.id.uuidString).appendingPathComponent("candidates.sqdc"))
        }
        let listing = try await store.list()
        #expect(listing == [.entry(b), .entry(a)])
    }

    @Test func emptyRootListsNothing() async throws {
        let (store, _) = try await ready()
        #expect(try await store.list().isEmpty)
        #expect(try await store.totalBytes() == 0)
    }

    @Test func corruptAndFutureEntriesAreListedAsUnreadableAndNeverDeleted() async throws {
        let (store, root) = try await ready()
        let good = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)

        let corrupt = root.appendingPathComponent("corrupt-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: corrupt.appendingPathComponent("entry.json"))

        let emptyDir = root.appendingPathComponent("no-entry-json", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        let future = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        var futureEntry = try readEntry(root, future.id)
        futureEntry.formatVersion = HistoryEntry.currentFormatVersion + 1
        try writeEntry(futureEntry, root)

        let listing = try await store.list()
        var unreadable: [String: UnreadableHistoryEntry] = [:]
        for case .unreadable(let u) in listing { unreadable[u.directoryName] = u }
        #expect(listing.count == 4)
        #expect(listing.contains(.entry(good)))
        #expect(unreadable["corrupt-dir"]?.reason == .corrupt)
        #expect(unreadable["no-entry-json"]?.reason == .corrupt)
        #expect(unreadable[future.id.uuidString]?.reason == .unsupportedVersion(HistoryEntry.currentFormatVersion + 1))
        #expect((unreadable["corrupt-dir"]?.bytes ?? 0) > 0)
        // Never auto-deleted, not by list, not by prepare.
        try await store.prepare()
        _ = try await store.list()
        #expect(exists(corrupt) && exists(emptyDir) && exists(root.appendingPathComponent(future.id.uuidString)))
        // Unreadable entries come after readable ones.
        if case .entry = listing.first {} else { Issue.record("readable entries must sort first") }
    }

    // MARK: load

    @Test func loadRebuildsTheSessionFromStoredCandidates() async throws {
        let (store, _) = try await ready()
        var config = SquatAnalyzer.Configuration()
        config.depthBand = 0.05
        config.minRepConfidence = 0.61
        config.minDepthHoldFrames = 4
        config.maxRepKneeAngleDegrees = 111
        let set = SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])])
        let session = SyntheticScene.session(set, configuration: config)
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)

        let loaded = try await store.load(entry.id)
        #expect(loaded.session.candidates == set)
        #expect(loaded.session.analyzerConfiguration == config)
        #expect(loaded.session.choice == session.choice)
        #expect(loaded.session.selection == session.selection)
        #expect(loaded.session.report.analysis == session.report.analysis)
        #expect(loaded.session.report.diagnostics.originalStartTime == session.report.diagnostics.originalStartTime)
        #expect(loaded.entry == entry)
        #expect(loaded.remeasured == false)
        #expect(loaded.videoURL == nil)
    }

    @Test func loadExposesTheStoredVideo() async throws {
        let (store, root) = try await ready()
        let src = try Fixtures.tempDirectory().appendingPathComponent("clip.mov")
        try Data("v".utf8).write(to: src)
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: src)
        let loaded = try await store.load(entry.id)
        let expected = root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("video.mov")
        #expect(loaded.videoURL?.standardizedFileURL == expected.standardizedFileURL)
        #expect(loaded.session.videoURL.standardizedFileURL == expected.standardizedFileURL)
    }

    @Test func loadOfAnUnknownIdThrowsNotFound() async throws {
        let (store, _) = try await ready()
        await #expect(throws: HistoryStoreError.notFound) { try await store.load(UUID()) }
    }

    @Test func loadWithCorruptCandidatesThrowsAndKeepsTheEntry() async throws {
        let (store, root) = try await ready()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let file = root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("candidates.sqdc")
        try Data("garbage".utf8).write(to: file)
        await #expect(throws: (any Error).self) { try await store.load(entry.id) }
        #expect(exists(file))
        #expect(try await store.list().count == 1)
    }

    @Test func loadRunsOffTheMainThread() async throws {
        let (store, _) = try await ready()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let loaded = try await Task { @MainActor in try await store.load(entry.id) }.value
        #expect(loaded.session.report.analysis.reps.count == entry.summary.total)
    }

    // MARK: pipeline version, anchors

    @Test func pipelineVersionMismatchSetsRemeasured() async throws {
        let (store, root) = try await ready()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        var old = entry
        old.pipelineVersion = PipelineVersion.current - 1
        try writeEntry(old, root)
        let loaded = try await store.load(entry.id)
        #expect(loaded.remeasured)
        #expect(loaded.session.report.analysis.reps.count == entry.summary.total)
    }

    @Test func versionComparisonUsesTheStoresCurrentVersion() async throws {
        let (store, _) = try await ready(pipelineVersion: 41)
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        #expect(entry.pipelineVersion == 41)
        let newer = HistoryStore(root: store.root, pipelineVersion: 42)
        #expect(try await newer.load(entry.id).remeasured)
        #expect(try await store.load(entry.id).remeasured == false)
    }

    @Test func saveStoresTheChosenTracksMedianAnchor() async throws {
        let (store, _) = try await ready()
        let (set, left, right) = twoPeople()
        let entry = try await store.save(SyntheticScene.session(set, choice: .track(right)), thumbnail: jpeg, videoSource: nil)
        let anchor = try #require(entry.anchor)
        #expect(anchor.x > 0.6, "right person, not the left one")
        let leftEntry = try await store.save(SyntheticScene.session(set, choice: .track(left)), thumbnail: jpeg, videoSource: nil)
        #expect(try #require(leftEntry.anchor).x < 0.4)
        // The stored frame index must be a real frame where that person is detected near the anchor.
        #expect((0..<set.times.count).contains(anchor.frameIndex))
    }

    @Test func remeasuredEntryWhoseTrackIdVanishedFindsTheSamePersonByPoint() async throws {
        let (store, root) = try await ready()
        let (set, _, right) = twoPeople()
        let session = SyntheticScene.session(set, choice: .track(right))
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)
        var stale = entry
        stale.pipelineVersion = PipelineVersion.current - 1
        stale.choice = .track(9_999)  // ids changed between pipeline versions
        try writeEntry(stale, root)

        let loaded = try await store.load(entry.id)
        #expect(loaded.remeasured)
        guard case .point = loaded.session.choice else {
            Issue.record("expected a .point fallback, got \(loaded.session.choice)")
            return
        }
        #expect(loaded.session.report.analysis == session.report.analysis, "same person as before")
    }

    @Test func matchingVersionKeepsTheStoredTrackChoice() async throws {
        let (store, _) = try await ready()
        let (set, _, right) = twoPeople()
        let entry = try await store.save(SyntheticScene.session(set, choice: .track(right)), thumbnail: jpeg, videoSource: nil)
        #expect(try await store.load(entry.id).session.choice == .track(right))
    }

    // MARK: updateChoice

    @Test func updateChoicePersistsTheNewPersonAndKeepsTheEntryIdentity() async throws {
        let clock = Box(Date(timeIntervalSince1970: 1_000))
        let (store, root) = try await ready(now: { clock.value })
        let (set, left, right) = twoPeople()
        let entry = try await store.save(SyntheticScene.session(set, choice: .track(left)), thumbnail: jpeg, videoSource: nil)
        let repicked = SyntheticScene.session(set, choice: .track(right))
        clock.value = Date(timeIntervalSince1970: 5_000)
        let updated = try await store.updateChoice(id: entry.id, session: repicked)

        #expect(updated.id == entry.id)
        #expect(updated.createdAt == entry.createdAt)
        #expect(updated.updatedAt == Date(timeIntervalSince1970: 5_000))
        #expect(updated.choice == StoredChoice(.track(right)))
        #expect(try #require(updated.anchor).x > 0.6)
        #expect(try readEntry(root, entry.id) == updated)
        #expect(try await store.list() == [.entry(updated)])
        let loaded = try await store.load(entry.id)
        #expect(loaded.session.choice == .track(right))
        #expect(loaded.session.report.analysis == repicked.report.analysis)
    }

    @Test func updateChoiceOfAnUnknownIdThrowsNotFound() async throws {
        let (store, root) = try await ready()
        await #expect(throws: HistoryStoreError.notFound) { try await store.updateChoice(id: UUID(), session: oneLifter()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".staging" }.isEmpty)
    }

    // MARK: codable wrappers

    @Test func choiceWrapperRoundTripsEveryCase() throws {
        for c: SubjectChoice in [.automatic, .track(3), .point(x: 0.25, y: 0.75, frameIndex: 12)] {
            let data = try JSONEncoder().encode(StoredChoice(c))
            #expect(try JSONDecoder().decode(StoredChoice.self, from: data).choice == c)
        }
    }

    @Test func configurationWrapperRoundTripsEveryField() throws {
        var c = SquatAnalyzer.Configuration()
        c.validConfidence = 0.31; c.depthBand = 0.04; c.topOfKneeOffset = 0.02; c.smoothingWindow = 0.16
        c.maxInterpolationGap = 0.21; c.minExcursion = 0.26; c.phaseFraction = 0.11; c.minRepSeparation = 0.31
        c.minRepConfidence = 0.51; c.minValidFraction = 0.71; c.minSideCoverage = 0.61; c.frontViewRatio = 0.51
        c.frontViewFrameFraction = 0.52; c.bottomWindow = 0.16; c.minFrames = 6; c.minOverallConfidence = 0.52
        c.maxRepKneeAngleDegrees = 119; c.minDepthHoldFrames = 4; c.minDepthHoldSeconds = 0.12
        let data = try JSONEncoder().encode(StoredAnalyzerConfiguration(c))
        #expect(try JSONDecoder().decode(StoredAnalyzerConfiguration.self, from: data).configuration == c)
    }

    @Test func configurationWrapperRoundTripsTheTrimFields() throws {
        var c = SquatAnalyzer.Configuration()
        c.trimToSquats = false
        c.trimPadding = 2.5
        let data = try JSONEncoder().encode(StoredAnalyzerConfiguration(c))
        let back = try JSONDecoder().decode(StoredAnalyzerConfiguration.self, from: data).configuration
        #expect(back == c)
        #expect(back.trimToSquats == false && back.trimPadding == 2.5)
    }

    /// An entry saved before pipeline 2 has no trim keys: they decode to the defaults, the rest as stored.
    @Test func configurationWithoutTheTrimKeysDecodesToTheDefaults() throws {
        let old = Data(#"{"depthBand": 0.04, "minFrames": 6}"#.utf8)
        let c = try JSONDecoder().decode(StoredAnalyzerConfiguration.self, from: old).configuration
        let d = SquatAnalyzer.Configuration()
        #expect(c.trimToSquats == d.trimToSquats && c.trimPadding == d.trimPadding)
        #expect(c.trimToSquats == true && c.trimPadding == 5)
        #expect(c.depthBand == 0.04 && c.minFrames == 6)
    }

    @Test func entryJsonCarriesNoPathsOrVideoName() async throws {
        let (store, root) = try await ready()
        let session = oneLifter()
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)
        let text = try String(contentsOf: root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("entry.json"), encoding: .utf8)
        #expect(!text.contains("/fake/imports"))
        #expect(!text.contains(NSHomeDirectory()))
    }

    // MARK: delete, totals

    @Test func deleteRemovesOnlyThatEntry() async throws {
        let (store, root) = try await ready()
        let a = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let b = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        try await store.delete(a.id)
        #expect(!exists(root.appendingPathComponent(a.id.uuidString)))
        #expect(try await store.list() == [.entry(b)])
    }

    @Test func deleteOfAnUnknownIdIsHarmless() async throws {
        let (store, _) = try await ready()
        let a = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        try await store.delete(UUID())
        #expect(try await store.list() == [.entry(a)])
    }

    @Test func deleteAllRemovesEveryEntryIncludingUnreadableOnes() async throws {
        let (store, root) = try await ready()
        _ = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let bad = root.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: bad.appendingPathComponent("entry.json"))
        try await store.deleteAll()
        #expect(try await store.list().isEmpty)
        #expect(try await store.totalBytes() == 0)
        #expect(exists(root), "the root stays usable")
        let again = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        #expect(try await store.list() == [.entry(again)])
    }

    @Test func totalBytesSumsEveryFileAndShrinksOnDelete() async throws {
        let (store, root) = try await ready()
        let src = try Fixtures.tempDirectory().appendingPathComponent("clip.mov")
        try Data(count: 10_000).write(to: src)
        let a = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: src)
        let b = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let expected = try Self.regularFileBytes(under: root)
        let total = try await store.totalBytes()
        #expect(total == expected)
        #expect(total > 10_000)
        try await store.delete(a.id)
        let after = try await store.totalBytes()
        #expect(after < total - 9_000)
        #expect(after > 0)
        _ = b
    }
}

/// Mutable clock for tests (the store's `now` is `@Sendable`).
private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}
