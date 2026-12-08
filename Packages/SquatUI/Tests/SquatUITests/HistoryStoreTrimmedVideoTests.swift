import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// T4a: `HistoryStore` saving the trimmed video (`HistoryVideoSource.trimmed`) through an injected exporter.
/// Every test uses its own temp root and a `FakeTrimmedVideoExporter`.
@Suite("HistoryStore trimmed video", .timeLimit(.minutes(1)))
struct HistoryStoreTrimmedVideoTests {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
    private let sourceBytes = Data("full-source-video".utf8)
    private let segments: [Range<TimeInterval>] = [0.5..<1.5, 4.0..<5.25]
    private let otherSegments: [Range<TimeInterval>] = [2.0..<3.0]

    private func rig(exporter: FakeTrimmedVideoExporter = FakeTrimmedVideoExporter()) async throws
        -> (store: HistoryStore, root: URL, exporter: FakeTrimmedVideoExporter, source: URL)
    {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, now: { Date(timeIntervalSince1970: 1_800_000_000) }, exporter: exporter)
        try await store.prepare()
        let source = try Fixtures.tempDirectory().appendingPathComponent("clip.mov")
        try sourceBytes.write(to: source)
        return (store, root, exporter, source)
    }

    private func session() -> AnalysisSession {
        SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])]))
    }

    private func dir(_ root: URL, _ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    private func video(_ root: URL, _ id: UUID) -> URL { dir(root, id).appendingPathComponent("video.mov") }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func stagingIsEmpty(_ root: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".staging").path)) ?? []).isEmpty
    }
    private func readEntry(_ root: URL, _ id: UUID) throws -> HistoryEntry {
        try JSONDecoder().decode(HistoryEntry.self, from: Data(contentsOf: dir(root, id).appendingPathComponent("entry.json")))
    }
    private func fileNames(_ root: URL, _ id: UUID) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: dir(root, id).path))
    }

    // MARK: Round trip

    @Test func aTrimmedSaveExportsIntoStagingAndStoresTheSegments() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))

        #expect(entry.hasVideo)
        #expect(entry.trimmedVideo == StoredTrimmedVideo(ranges: segments))
        let call = try #require(exporter.calls.first)
        #expect(exporter.calls.count == 1)
        #expect(call.source == source)
        #expect(call.segments == segments)
        #expect(call.destination.lastPathComponent == "video.mov")
        #expect(call.destination.path.contains("/.staging/"), "exported into staging, moved in with the rest")
        #expect(try Data(contentsOf: video(root, entry.id)) == Data("trimmed-video".utf8), "the exported file, not a clone")
        #expect(try readEntry(root, entry.id) == entry)
        #expect(try fileNames(root, entry.id) == ["entry.json", "candidates.sqdc", "thumb.jpg", "video.mov"])
        #expect(stagingIsEmpty(root))
        #expect(exists(source), "the working copy is untouched")
    }

    @Test func loadReturnsTheSavedSegmentsAndTheEntrysVideoFile() async throws {
        let (store, root, _, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        let loaded = try await store.load(entry.id)
        #expect(loaded.savedSegments == segments)
        #expect(loaded.videoURL?.resolvingSymlinksInPath() == video(root, entry.id).resolvingSymlinksInPath())
        #expect(loaded.entry.trimmedVideo == entry.trimmedVideo)
    }

    @Test func listShowsTheTrimmedEntryAsReadable() async throws {
        let (store, _, _, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        #expect(try await store.list() == [.entry(entry)])
    }

    // MARK: Old entries

    @Test func anOldEntryOnDiskLoadsWithNoSavedSegments() async throws {
        let (store, root, _, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .full(source))
        // Rewrite entry.json the way a pre-T4a build wrote it: no `trimmedVideo` key at all.
        let url = dir(root, entry.id).appendingPathComponent("entry.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["trimmedVideo"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        let loaded = try await store.load(entry.id)
        #expect(loaded.entry.trimmedVideo == nil)
        #expect(loaded.savedSegments == nil)
        #expect(loaded.videoURL != nil, "plays as today")
    }

    // MARK: Export failure

    @Test func aFailingExportStillSavesTheEntryWithoutAVideo() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.fail(with: TrimmedVideoError.exportFailed, leavePartialFile: true)
        let (store, root, _, source) = try await rig(exporter: exporter)
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))

        #expect(exporter.calls.count == 1)
        #expect(entry.hasVideo == false)
        #expect(entry.trimmedVideo == nil)
        #expect(!exists(video(root, entry.id)))
        #expect(try fileNames(root, entry.id) == ["entry.json", "candidates.sqdc", "thumb.jpg"])
        #expect(try readEntry(root, entry.id) == entry)
        #expect(stagingIsEmpty(root), "the partial file is gone")
        #expect(try await store.list() == [.entry(entry)])
        let loaded = try await store.load(entry.id)
        #expect(loaded.videoURL == nil)
        #expect(loaded.savedSegments == nil)
    }

    @Test func everyExporterErrorKindSavesWithoutAVideo() async throws {
        for error: any Error in [
            TrimmedVideoError.noSegments, TrimmedVideoError.durationMismatch, TrimmedVideoError.transformMismatch,
            TrimmedVideoError.unreadableSource, FakeTrimmedVideoExporter.Boom(),
        ] {
            let exporter = FakeTrimmedVideoExporter()
            exporter.fail(with: error)
            let (store, root, _, source) = try await rig(exporter: exporter)
            let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
            #expect(!entry.hasVideo && entry.trimmedVideo == nil, "\(error)")
            #expect(!exists(video(root, entry.id)))
            #expect(stagingIsEmpty(root))
        }
    }

    // MARK: Nothing trimmed

    @Test func aFullSourceIsClonedWithoutCallingTheExporter() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .full(source))
        #expect(exporter.calls.isEmpty)
        #expect(entry.hasVideo)
        #expect(entry.trimmedVideo == nil)
        #expect(try Data(contentsOf: video(root, entry.id)) == sourceBytes)
    }

    @Test func aTrimmedSourceWithNoSegmentsIsClonedWithoutCallingTheExporter() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: []))
        #expect(exporter.calls.isEmpty)
        #expect(entry.hasVideo)
        #expect(entry.trimmedVideo == nil)
        #expect(try Data(contentsOf: video(root, entry.id)) == sourceBytes)
    }

    @Test func theOldVideoSourceOverloadStillClones() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, videoSource: source)
        #expect(exporter.calls.isEmpty)
        #expect(try Data(contentsOf: video(root, entry.id)) == sourceBytes)
    }

    @Test func noVideoMeansNoExport() async throws {
        let (store, root, exporter, _) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: nil)
        #expect(exporter.calls.isEmpty)
        #expect(!entry.hasVideo && entry.trimmedVideo == nil)
        #expect(!exists(video(root, entry.id)))
    }

    // MARK: Atomicity

    @Test func aFailureAfterAGoodExportLeavesNothingNewBehind() async throws {
        let (store, root, exporter, source) = try await rig()
        let first = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.setPayload(Data("second-export".utf8))
        // Same id: the export succeeds, then moving the staged directory into place fails.
        await #expect(throws: (any Error).self) {
            try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: otherSegments), id: first.id)
        }
        #expect(exporter.calls.count == 2)
        #expect(try Data(contentsOf: video(root, first.id)) == Data("trimmed-video".utf8), "the existing entry is untouched")
        #expect(try readEntry(root, first.id) == first)
        #expect(stagingIsEmpty(root))
        let visible = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".staging" }
        #expect(visible == [first.id.uuidString])
    }

    @Test func aMissingSourceFileForAFullCloneStillLeavesNothing() async throws {
        let (store, root, _, _) = try await rig()
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).mov")
        await #expect(throws: (any Error).self) {
            try await store.save(session(), thumbnail: jpeg, video: .full(missing))
        }
        #expect(try await store.list().isEmpty)
        #expect(stagingIsEmpty(root))
    }

    // MARK: Re-pick

    @Test func aRepickReExportsForTheNewWindowsAndReplacesTheVideo() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.setPayload(Data("second-export".utf8))
        var repicked = session()
        repicked.choice = .track(7)
        let updated = try await store.updateChoice(id: entry.id, session: repicked, video: .trimmed(source, segments: otherSegments))

        #expect(exporter.calls.count == 2)
        let call = try #require(exporter.calls.dropFirst().first)
        #expect(call.source == source && call.segments == otherSegments)
        #expect(call.destination.path.contains("/.staging/"))
        #expect(updated.hasVideo)
        #expect(updated.trimmedVideo == StoredTrimmedVideo(ranges: otherSegments))
        #expect(updated.choice == StoredChoice(.track(7)))
        #expect(try Data(contentsOf: video(root, entry.id)) == Data("second-export".utf8))
        #expect(try readEntry(root, entry.id) == updated)
        #expect(try fileNames(root, entry.id) == ["entry.json", "candidates.sqdc", "thumb.jpg", "video.mov"])
        #expect(stagingIsEmpty(root))
        #expect(try await store.load(entry.id).savedSegments == otherSegments)
    }

    @Test func aFailedReExportKeepsTheOldVideoWithTheOldSegments() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.fail(with: TrimmedVideoError.exportFailed, leavePartialFile: true)
        var repicked = session()
        repicked.choice = .track(7)
        let updated = try await store.updateChoice(id: entry.id, session: repicked, video: .trimmed(source, segments: otherSegments))

        #expect(exporter.calls.count == 2)
        #expect(updated.hasVideo)
        #expect(updated.trimmedVideo == StoredTrimmedVideo(ranges: segments), "the segments still describe the file")
        #expect(updated.choice == StoredChoice(.track(7)), "the pick itself is still recorded")
        #expect(try Data(contentsOf: video(root, entry.id)) == Data("trimmed-video".utf8))
        #expect(try readEntry(root, entry.id) == updated)
        #expect(try fileNames(root, entry.id) == ["entry.json", "candidates.sqdc", "thumb.jpg", "video.mov"])
        #expect(stagingIsEmpty(root))
        #expect(try await store.load(entry.id).savedSegments == segments)
    }

    @Test func aRepickWithoutAVideoSourceLeavesTheSavedVideoAlone() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        var repicked = session()
        repicked.choice = .track(7)
        let updated = try await store.updateChoice(id: entry.id, session: repicked)
        #expect(exporter.calls.count == 1, "no second export")
        #expect(updated.trimmedVideo == StoredTrimmedVideo(ranges: segments))
        #expect(try Data(contentsOf: video(root, entry.id)) == Data("trimmed-video".utf8))
    }

    /// New person with nothing trimmed: the saved file must describe the new person, so it becomes a full clone.
    @Test func aRepickToAFullSourceReplacesTheTrimmedVideoWithAClone() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        let updated = try await store.updateChoice(id: entry.id, session: session(), video: .full(source))
        #expect(exporter.calls.count == 1)
        #expect(updated.hasVideo)
        #expect(updated.trimmedVideo == nil)
        #expect(try Data(contentsOf: video(root, entry.id)) == sourceBytes)
        #expect(stagingIsEmpty(root))
    }

    @Test func aRepickOfAnEntryThatNeverGotAVideoDoesNotCreateOneOnFailure() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.fail()
        let (store, root, _, source) = try await rig(exporter: exporter)
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        #expect(!entry.hasVideo)
        let updated = try await store.updateChoice(id: entry.id, session: session(), video: .trimmed(source, segments: otherSegments))
        #expect(!updated.hasVideo && updated.trimmedVideo == nil)
        #expect(!exists(video(root, entry.id)))
        #expect(stagingIsEmpty(root))
    }

    // MARK: Delete all / delete while an export is suspended

    private func visibleEntries(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".staging" }
    }

    @Test func aDeleteAllDuringTheFirstSaveExportLeavesNothing() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.createParentDirectories()
        exporter.hold()
        let (store, root, _, source) = try await rig(exporter: exporter)
        let s = session()
        let segments = segments
        let jpeg = jpeg
        let saving = Task { try await store.save(s, thumbnail: jpeg, video: .trimmed(source, segments: segments)) }
        await exporter.waitForCalls(1)
        try await store.deleteAll()
        exporter.release()
        _ = await saving.result
        #expect(try await store.list().isEmpty)
        #expect(try visibleEntries(root).isEmpty)
        #expect(stagingIsEmpty(root))
        #expect(exporter.calls.count == 1)
    }

    @Test func aDeleteAllDuringARepickExportKeepsTheEntryGone() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.createParentDirectories()
        let (store, root, _, source) = try await rig(exporter: exporter)
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.hold()
        var repicked = session()
        repicked.choice = .track(7)
        let other = otherSegments
        let updating = Task {
            try await store.updateChoice(id: entry.id, session: repicked, video: .trimmed(source, segments: other))
        }
        await exporter.waitForCalls(2)
        try await store.deleteAll()
        exporter.release()
        _ = await updating.result
        #expect(try await store.list().isEmpty)
        #expect(try visibleEntries(root).isEmpty)
        #expect(stagingIsEmpty(root))
    }

    @Test func aDeleteDuringARepickExportKeepsTheEntryGone() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.createParentDirectories()
        let (store, root, _, source) = try await rig(exporter: exporter)
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.hold()
        var repicked = session()
        repicked.choice = .track(7)
        let other = otherSegments
        let updating = Task {
            try await store.updateChoice(id: entry.id, session: repicked, video: .trimmed(source, segments: other))
        }
        await exporter.waitForCalls(2)
        try await store.delete(entry.id)
        exporter.release()
        let result = await updating.result
        #expect((try? result.get()) == nil, "the update reports the entry as gone")
        #expect(try await store.list().isEmpty)
        #expect(!exists(dir(root, entry.id)))
        #expect(stagingIsEmpty(root))
    }

    // MARK: Re-pick with unchanged segments

    @Test func aRepickWithTheSameSegmentsDoesNotReExport() async throws {
        let (store, root, exporter, source) = try await rig()
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        exporter.setPayload(Data("second-export".utf8))
        var repicked = session()
        repicked.choice = .track(7)
        let updated = try await store.updateChoice(id: entry.id, session: repicked, video: .trimmed(source, segments: segments))
        #expect(exporter.calls.count == 1, "no second export for the same segments")
        #expect(updated.choice == StoredChoice(.track(7)))
        #expect(updated.hasVideo && updated.trimmedVideo == StoredTrimmedVideo(ranges: segments))
        #expect(try Data(contentsOf: video(root, entry.id)) == Data("trimmed-video".utf8))
        #expect(try readEntry(root, entry.id) == updated)
        #expect(stagingIsEmpty(root))
    }

    @Test func aRepickWithTheSameSegmentsStillExportsWhenTheFirstExportFailed() async throws {
        let exporter = FakeTrimmedVideoExporter()
        exporter.fail()
        let (store, root, _, source) = try await rig(exporter: exporter)
        let entry = try await store.save(session(), thumbnail: jpeg, video: .trimmed(source, segments: segments))
        #expect(!entry.hasVideo)
        exporter.succeed()
        let updated = try await store.updateChoice(id: entry.id, session: session(), video: .trimmed(source, segments: segments))
        #expect(exporter.calls.count == 2)
        #expect(updated.hasVideo && updated.trimmedVideo == StoredTrimmedVideo(ranges: segments))
        #expect(exists(video(root, entry.id)))
    }
}
