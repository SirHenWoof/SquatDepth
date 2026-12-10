import CoreGraphics
import Foundation
import ImageIO
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// T3.3: auto-save of finished results through `HistoryRecording` (D12), keep-video (D3), thumbnail.
//
// CONTRACT
//  * `.finished` (a run that ends in results, or a pick/re-pick) -> one `save` OFF the main actor with a JPEG thumbnail
//    and `videoSource == session.videoURL` only when `HistorySettings.keepVideos`, else nil.
//  * A re-pick from "Change person" calls `updateChoice(id:session:)` with the id `save` returned (no second save).
//  * A pick after an ambiguous run is the first `.finished`: one `save` with `choice == .track(id)`.
//  * "None of these" after an ambiguous run saves the ambiguous session as shown (automatic choice);
//    dismissing after "Change person" saves and updates nothing.
//  * Failed / cancelled runs save nothing.
//  * A throwing save or update leaves phase and playback exactly as without history.
//  * Saves and updates are tracked so `waitForInFlightWork()` covers them.
//  * Thumbnail: `FrameImageProviding.image(at:in:)` at `HistoryThumbnail.playerTime(for:)`, JPEG, longest side 320.
// Open question for the engineer (untested): a thumbnail failure should probably still save (the plan is silent).
// Not covered: `.interrupted` (T1.5 model not on this branch yet).

final class FakeHistory: HistoryRecording, @unchecked Sendable {
    struct Save {
        var session: AnalysisSession; var thumbnail: Data; var video: HistoryVideoSource?; var onMain: Bool; var id: UUID
        /// Whether the source file was on disk when `save` was called (false when nil).
        var videoSourceExisted: Bool = false
        /// The file the video comes from (`.full` or `.trimmed`), nil when none is kept.
        var videoSource: URL? { video?.url }
    }
    struct Update {
        var id: UUID; var session: AnalysisSession; var onMain: Bool; var video: HistoryVideoSource? = nil
        var videoSource: URL? { video?.url }
    }
    struct Boom: Error {}

    private let lock = NSLock()
    private var _saves: [Save] = []
    private var _updates: [Update] = []
    private var _failSave = false
    private var _failUpdate = false
    private var saveGate: DispatchSemaphore?

    var saves: [Save] { lock.withLock { _saves } }
    var updates: [Update] { lock.withLock { _updates } }
    func failSaves(_ on: Bool = true) { lock.withLock { _failSave = on } }
    func failUpdates(_ on: Bool = true) { lock.withLock { _failUpdate = on } }
    /// Subsequent saves block (at most 5 s, so a wrong implementation fails instead of hanging) until `openSaves()`.
    func gateSaves() { lock.withLock { saveGate = DispatchSemaphore(value: 0) } }
    func openSaves() { lock.withLock { saveGate }?.signal() }

    func save(_ session: AnalysisSession, thumbnail: Data, video: HistoryVideoSource?) async throws -> UUID {
        let main = pthread_main_np() != 0
        let id = UUID()
        let existed = video.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
        if let gate = lock.withLock({ saveGate }) { passGate(gate) }  // stays open for later saves
        let fail = lock.withLock { () -> Bool in
            _saves.append(Save(
                session: session, thumbnail: thumbnail, video: video, onMain: main, id: id,
                videoSourceExisted: existed))
            return _failSave
        }
        if fail { throw Boom() }
        return id
    }

    func updateChoice(id: UUID, session: AnalysisSession, video: HistoryVideoSource?) async throws {
        let main = pthread_main_np() != 0
        let fail = lock.withLock { () -> Bool in
            _updates.append(Update(id: id, session: session, onMain: main, video: video))
            return _failUpdate
        }
        if fail { throw Boom() }
    }
}

struct FakeSettings: HistorySettings { var keepVideos: Bool }

/// Blocks (at most 5 s) until `gate` is signalled, then re-signals it so it stays open for later callers.
private func passGate(_ gate: DispatchSemaphore) {
    _ = gate.wait(timeout: .now() + 5)
    gate.signal()
}

/// An importer whose working copies are real files (`copies[i]` for import i) and whose `discard` deletes them, like
/// `VideoImporter`. Used to check that history work still sees the working copy after reset or a new import.
final class DeletingImporter: VideoImporting, @unchecked Sendable {
    private let lock = NSLock()
    private let copies: [URL]
    private var imports = 0
    private var _discarded: [URL] = []
    init(copies: [URL]) { self.copies = copies }

    var discarded: [URL] { lock.withLock { _discarded } }

    func importVideo(from source: URL) async throws -> URL {
        lock.withLock { defer { imports += 1 }; return copies[imports] }
    }
    func discard(_ clip: URL) {
        lock.withLock { _discarded.append(clip) }
        try? FileManager.default.removeItem(at: clip)
    }
    func sweepStaleImports() {}
    func makeRecordingDestination() throws -> URL { throw FakeHistory.Boom() }
}

/// Throws when the clip is not on disk (as the live grabber would), and blocks every grab (at most 5 s) until `open()`.
final class GatedFrames: FrameImageProviding, @unchecked Sendable {
    let inner = FakeFrameImageProvider(width: 1280, height: 720)
    private let gate = DispatchSemaphore(value: 0)
    func open() { gate.signal() }

    func image(at playerTime: TimeInterval, in url: URL) async throws -> CGImage {
        passGate(gate)  // stays open
        guard FileManager.default.fileExists(atPath: url.path) else { throw FrameImageError.unreadable }
        return try await inner.image(at: playerTime, in: url)
    }
}

private func jpegInfo(_ data: Data) -> (type: String?, width: Int, height: Int)? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (CGImageSourceGetType(src) as String?, w, h)
}

@MainActor
@Suite("AnalysisViewModel history auto-save", .timeLimit(.minutes(1)))
struct AnalysisViewModelHistoryTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")

    struct Rig {
        let vm: AnalysisViewModel
        let analyzer: FakeAnalyzer
        let player: FakePlayer
        let importer: OrderRecordingImporter
        let history: FakeHistory
        let frames: FakeFrameImageProvider
        let playback: PlaybackModel
    }

    func make(keepVideos: Bool = false) -> Rig {
        let recorder = OrderRecorder()
        let analyzer = FakeAnalyzer()
        let importer = OrderRecordingImporter(recorder: recorder)
        let player = FakePlayer(recorder: recorder)
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let builds = BuildProbe(.ready(timeline))
        let playback = PlaybackModel(player: player, buildTimeline: builds.closure)
        let history = FakeHistory()
        let frames = FakeFrameImageProvider(width: 1280, height: 720)
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: ReanalyzeProbe().closure,
            history: history, historySettings: FakeSettings(keepVideos: keepVideos), thumbnails: frames)
        return Rig(vm: vm, analyzer: analyzer, player: player, importer: importer, history: history, frames: frames, playback: playback)
    }

    func chosen(_ url: URL) throws -> (AnalysisSession, [TrackID]) {
        let s = PersonScenes.session(PersonScenes.chosenCandidates, url: url)
        try #require(s.selection.status == .chosen)
        return (s, s.selection.pickableTracks())
    }

    func ambiguous(_ url: URL) throws -> (AnalysisSession, [TrackID]) {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: url)
        try #require(s.selection.status == .ambiguous)
        return (s, s.selection.pickableTracks())
    }

    /// Import -> analyzer completes -> wait for results or the picker -> let any save finish.
    func run(_ rig: Rig, _ session: AnalysisSession) async throws {
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.analyzer.complete(session)
        let ok = await waitForPhase(rig.vm, "results or picker") { $0.resultsSession != nil || $0.isChoosingPerson }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
    }

    // MARK: Save

    @Test func finishedSavesExactlyOnceWithAJPEGThumbnail() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try chosen(file)
        try await run(rig, s)
        #expect(rig.history.saves.count == 1)
        let save = try #require(rig.history.saves.first)
        #expect(same(save.session, s))
        #expect(save.videoSource == nil, "videos are not kept by default")
        #expect(jpegInfo(save.thumbnail)?.type == "public.jpeg")
        #expect(rig.history.updates.isEmpty)
    }

    @Test func theSaveRunsOffTheMainThread() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try chosen(file)
        try await run(rig, s)
        #expect(rig.history.saves.map(\.onMain) == [false])
    }

    @Test func keepVideoPassesTheWorkingCopyAsTheSource() async throws {
        let rig = make(keepVideos: true)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let url = file
        let (s, _) = try chosen(url)
        try await run(rig, s)
        #expect(rig.history.saves.first?.videoSource == url)
    }

    @Test func theThumbnailIsGrabbedFromTheWorkingCopyAtTheFirstRepBottom() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let url = file
        let (s, _) = try chosen(url)
        try await run(rig, s)
        #expect(rig.frames.requests == [.init(playerTime: HistoryThumbnail.playerTime(for: s), url: url)])
    }

    // MARK: Re-pick

    @Test func aRepickFromResultsUpdatesTheSameEntry() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, pickable) = try chosen(file)
        try await run(rig, s)
        let savedID = try #require(rig.history.saves.first?.id)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked results") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.count == 1, "a re-pick must not create a second entry")
        let update = try #require(rig.history.updates.first)
        #expect(rig.history.updates.count == 1)
        #expect(update.id == savedID)
        #expect(update.session.choice == .track(pickable[1]))
        #expect(update.onMain == false)
    }

    @Test func aPickAfterAnAmbiguousRunIsTheFirstSave() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, pickable) = try ambiguous(file)
        try await run(rig, s)
        #expect(rig.history.saves.isEmpty, "nothing is shown yet, nothing is saved")
        rig.vm.choosePerson(pickable[0])
        let ok = await waitForPhase(rig.vm, "results after pick") { $0.resultsSession != nil }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.count == 1)
        #expect(rig.history.saves.first?.session.choice == .track(pickable[0]))
        #expect(rig.history.updates.isEmpty)
    }

    @Test func noneOfTheseSavesTheAmbiguousSessionAsShown() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try ambiguous(file)
        try await run(rig, s)
        rig.vm.dismissChoice()
        let ok = await waitForPhase(rig.vm, "banner results") { $0.resultsSession != nil }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.count == 1)
        #expect(rig.history.saves.first.map { same($0.session, s) } == true)
        #expect(rig.history.saves.first?.session.choice == .automatic)
    }

    @Test func dismissingAfterChangePersonSavesAndUpdatesNothingMore() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try chosen(file)
        try await run(rig, s)
        rig.vm.changePerson()
        rig.vm.dismissChoice()
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.count == 1)
        #expect(rig.history.updates.isEmpty)
    }

    // MARK: Nothing to save

    @Test func aFailedRunSavesNothing() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.analyzer.fail(FakeHistory.Boom())
        let ok = await waitForPhase(rig.vm, "failed") { if case .failed = $0 { true } else { false } }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.isEmpty && rig.history.updates.isEmpty)
    }

    @Test func aCancelledRunSavesNothing() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.vm.cancel()
        let (s, _) = try chosen(file)
        rig.analyzer.complete(s)  // a late result is dropped
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.isEmpty && rig.history.updates.isEmpty)
    }

    // MARK: Errors do not leak

    @Test func aThrowingSaveLeavesPhaseAndPlaybackUntouched() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.history.failSaves()
        let (s, _) = try chosen(file)
        try await run(rig, s)
        #expect(rig.history.saves.count == 1, "the save was attempted")
        #expect(same(rig.vm.phase, .results(s)))
        let ready = await waitForPlayback(rig.playback, "ready") { $0.isReady }
        #expect(ready)
        #expect(rig.player.loads.count == 1)
    }

    @Test func aThrowingUpdateLeavesTheRepickedResultsShown() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.history.failUpdates()
        let (s, pickable) = try chosen(file)
        try await run(rig, s)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked results") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.updates.count == 1)
        #expect(rig.vm.phase.resultsSession?.choice == .track(pickable[1]))
    }

    // MARK: The working copy outlives pending history work

    /// A rig whose importer hands out (and deletes) the real files `copies`, with thumbnail grabs held until opened.
    func makeDeleting(copies: [URL], keepVideos: Bool) -> (AnalysisViewModel, FakeAnalyzer, DeletingImporter, FakeHistory, GatedFrames) {
        let analyzer = FakeAnalyzer()
        let importer = DeletingImporter(copies: copies)
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let playback = PlaybackModel(player: FakePlayer(recorder: OrderRecorder()), buildTimeline: BuildProbe(.ready(timeline)).closure)
        let history = FakeHistory()
        let frames = GatedFrames()
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: ReanalyzeProbe().closure,
            history: history, historySettings: FakeSettings(keepVideos: keepVideos), thumbnails: frames)
        return (vm, analyzer, importer, history, frames)
    }

    @Test func aResetRightAfterResultsStillSavesTheThumbnailAndTheKeptVideo() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (vm, analyzer, importer, history, frames) = makeDeleting(copies: [file], keepVideos: true)
        let (s, _) = try chosen(file)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s)
        let ok = await waitForPhase(vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        vm.reset()  // the thumbnail grab is still held: the save has not run yet
        frames.open()
        await vm.waitForInFlightWork()
        let save = try #require(history.saves.first)
        #expect(history.saves.count == 1)
        #expect(jpegInfo(save.thumbnail)?.type == "public.jpeg", "the thumbnail was grabbed from the working copy")
        #expect(save.videoSource == file)
        #expect(save.videoSourceExisted, "the kept video still existed when save was called")
        #expect(importer.discarded == [file], "the working copy is still discarded, after the save")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(vm.phase == .idle)
    }

    @Test func aNewImportRightAfterResultsStillSavesTheFirstClipsThumbnail() async throws {
        let first = try makeVideoFile("first.mov")
        let second = try makeVideoFile("second.mov")
        defer { removeVideoFile(first); removeVideoFile(second) }
        let (vm, analyzer, importer, history, frames) = makeDeleting(copies: [first, second], keepVideos: false)
        let (s1, _) = try chosen(first)
        let (s2, _) = try chosen(second)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s1)
        let ok = await waitForPhase(vm, "first results") { $0.resultsSession != nil }
        try #require(ok)
        vm.importVideo(from: picked)  // the first clip's thumbnail grab is still held
        await analyzer.waitForCalls(2)
        analyzer.complete(s2, call: 1)
        let ok2 = await waitForPhase(vm, "second results") { $0.resultsSession?.videoURL == second }
        try #require(ok2)
        frames.open()
        await vm.waitForInFlightWork()
        let saved = history.saves.first { $0.session.videoURL == first }
        let save = try #require(saved)
        #expect(history.saves.count == 2)
        #expect(save.videoSource == nil)
        #expect(jpegInfo(save.thumbnail)?.type == "public.jpeg", "the thumbnail was grabbed before the copy went")
        #expect(importer.discarded == [first])
        #expect(!FileManager.default.fileExists(atPath: first.path))
    }

    // MARK: Re-pick ordering

    @Test func aRepickWhileTheFirstSaveIsPendingUpdatesThatEntryAfterIt() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.history.gateSaves()
        let (s, pickable) = try chosen(file)
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.analyzer.complete(s)
        let ok = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok2 = await waitForPhase(rig.vm, "re-picked results") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok2)
        #expect(rig.history.updates.isEmpty, "no update before the save has returned its id")
        rig.history.openSaves()
        await rig.vm.waitForInFlightWork()
        let save = try #require(rig.history.saves.first)
        #expect(rig.history.saves.count == 1)
        #expect(save.session.choice == .automatic)
        let update = try #require(rig.history.updates.first)
        #expect(rig.history.updates.count == 1)
        #expect(update.id == save.id)
        #expect(update.session.choice == .track(pickable[1]))
    }

    @Test func aRepickAfterAFailedSaveSavesANewEntry() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        rig.history.failSaves()
        let (s, pickable) = try chosen(file)
        try await run(rig, s)
        rig.history.failSaves(false)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked results") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.saves.count == 2, "the failed save left no entry to update")
        #expect(rig.history.saves.last?.session.choice == .track(pickable[1]))
        #expect(rig.history.updates.isEmpty)
    }

    // MARK: Thumbnail

    @Test func thumbnailTimeIsTheFirstRepBottomInPlayerTime() {
        var s = PersonScenes.session(PersonScenes.chosenCandidates, url: picked)
        s.candidates.originalStartTime = 10
        s.report = PersonScenes.sentinelReport(2)  // one rep, bottomTime 2.5
        #expect(HistoryThumbnail.playerTime(for: s) == 12.5)
    }

    @Test func thumbnailTimeWithoutRepsIsMidClip() throws {
        var s = PersonScenes.session(PersonScenes.chosenCandidates, url: picked)
        s.candidates.originalStartTime = 10
        s.report.analysis = AnalysisResult(reps: [], warnings: [], sideUsed: .left)
        let first = try #require(s.candidates.times.first), last = try #require(s.candidates.times.last)
        #expect(abs(HistoryThumbnail.playerTime(for: s) - (10 + (first + last) / 2)) < 1e-9)
    }

    @Test func thumbnailIsAJPEGWithLongestSide320() async throws {
        let s = PersonScenes.session(PersonScenes.chosenCandidates, url: picked)
        let data = try await HistoryThumbnail.jpegData(for: s, frames: FakeFrameImageProvider(width: 1280, height: 720))
        let info = try #require(jpegInfo(data))
        #expect(info.type == "public.jpeg")
        #expect(info.width == 320 && info.height == 180)
        let portrait = try await HistoryThumbnail.jpegData(for: s, frames: FakeFrameImageProvider(width: 720, height: 1280))
        let p = try #require(jpegInfo(portrait))
        #expect(p.width == 180 && p.height == 320)
    }

    @Test func thumbnailThrowsWhenTheFrameCannotBeRead() async {
        let s = PersonScenes.session(PersonScenes.chosenCandidates, url: picked)
        let frames = FakeFrameImageProvider(error: FrameImageError.unreadable)
        await #expect(throws: (any Error).self) { _ = try await HistoryThumbnail.jpegData(for: s, frames: frames) }
    }
}

// MARK: T4a: the trimmed video in history

// CONTRACT (T4a)
//  * With keepVideos on and `session.report.diagnostics.analysisWindows` non-empty, `save` gets
//    `.trimmed(session.videoURL, segments:)` where segments are
//    `PlaybackTimeMap.make(windows:times: candidates.times, timeOffset: candidates.originalStartTime).segments`
//    mapped to `sourceRange` (source player time, so the offset and the midpoint boundaries are applied).
//  * Empty windows -> `.full(session.videoURL)`; keepVideos off -> nil (nothing is exported).
//  * A re-pick passes the same kind of source, built from the NEW session's windows, to `updateChoice`.
//  * The working copy outlives the export: reset / a new import right after the first save waits for it.
extension AnalysisViewModelHistoryTests {
    private static let windows: [ClosedRange<TimeInterval>] = [1.0...2.0, 4.0...5.0]
    private static let originalStart: TimeInterval = 0.5

    /// One deep squatter and one shallow bobber (`.chosen`, both pickable), with `windows` set on the report.
    private func windowed(_ url: URL, windows: [ClosedRange<TimeInterval>]) throws -> (AnalysisSession, [TrackID]) {
        let set = SyntheticScene.candidates([
            SyntheticLifter(depths: [0.4], cx: 0.3), SyntheticLifter(depths: [-0.3], cx: 0.75),
        ], originalStart: Self.originalStart)
        var s = SyntheticScene.session(set)
        s.videoURL = url
        s.report.diagnostics.analysisWindows = windows
        try #require(s.selection.status == .chosen)
        return (s, s.selection.pickableTracks())
    }

    private func expectedSegments(_ session: AnalysisSession) -> [Range<TimeInterval>] {
        PlaybackTimeMap.make(
            windows: session.report.diagnostics.analysisWindows, times: session.candidates.times,
            timeOffset: session.candidates.originalStartTime).segments.map(\.sourceRange)
    }

    @Test func keepVideoWithWindowsSavesATrimmedSourceInSourcePlayerTime() async throws {
        let rig = make(keepVideos: true)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try windowed(file, windows: Self.windows)
        let expected = expectedSegments(s)
        try #require(expected.count == 2)
        try #require(expected[0].lowerBound > 1.4, "the 0.5 s original start is part of the segments")
        try await run(rig, s)
        #expect(rig.history.saves.count == 1)
        #expect(rig.history.saves.first?.video == .trimmed(file, segments: expected))
    }

    @Test func keepVideoWithoutWindowsSavesAFullSource() async throws {
        let rig = make(keepVideos: true)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, _) = try windowed(file, windows: [])
        try await run(rig, s)
        #expect(rig.history.saves.first?.video == .full(file))
    }

    @Test func keepVideosOffSavesNoSourceEvenWithWindows() async throws {
        let rig = make(keepVideos: false)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, pickable) = try windowed(file, windows: Self.windows)
        try await run(rig, s)
        #expect(rig.history.saves.count == 1)
        #expect(rig.history.saves.first?.video == nil)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.updates.first?.video == nil, "nothing is re-exported either")
    }

    // MARK: Re-pick

    private func makeRepick(keepVideos: Bool, newReport: PipelineReport?) -> (Rig, ReanalyzeProbe) {
        let recorder = OrderRecorder()
        let analyzer = FakeAnalyzer()
        let importer = OrderRecordingImporter(recorder: recorder)
        let player = FakePlayer(recorder: recorder)
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let playback = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(timeline)).closure)
        let history = FakeHistory()
        let frames = FakeFrameImageProvider(width: 1280, height: 720)
        let probe = ReanalyzeProbe(results: newReport.map { [0: $0] } ?? [:])
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: probe.closure,
            history: history, historySettings: FakeSettings(keepVideos: keepVideos), thumbnails: frames)
        return (Rig(vm: vm, analyzer: analyzer, player: player, importer: importer, history: history, frames: frames, playback: playback), probe)
    }

    @Test func aRepickPassesTheNewPersonsSegmentsToUpdateChoice() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, pickable) = try windowed(file, windows: Self.windows)
        var newReport = referenceReanalysis(s, .track(pickable[1]))
        newReport.diagnostics.analysisWindows = [2.5...3.5]
        var repicked = s
        repicked.choice = .track(pickable[1])
        repicked.report = newReport
        let newExpected = expectedSegments(repicked)
        try #require(newExpected.count == 1)

        let (rig, _) = makeRepick(keepVideos: true, newReport: newReport)
        try await run(rig, s)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()

        #expect(rig.history.saves.count == 1)
        #expect(rig.history.saves.first?.video == .trimmed(file, segments: expectedSegments(s)))
        let update = try #require(rig.history.updates.first)
        #expect(update.video == .trimmed(file, segments: newExpected))
        #expect(update.video != rig.history.saves.first?.video)
    }

    @Test func aRepickWithNoWindowsPassesAFullSourceToUpdateChoice() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (s, pickable) = try windowed(file, windows: Self.windows)
        var newReport = referenceReanalysis(s, .track(pickable[1]))
        newReport.diagnostics.analysisWindows = []
        let (rig, _) = makeRepick(keepVideos: true, newReport: newReport)
        try await run(rig, s)
        rig.vm.changePerson()
        rig.vm.choosePerson(pickable[1])
        let ok = await waitForPhase(rig.vm, "re-picked") { $0.resultsSession?.choice == .track(pickable[1]) }
        try #require(ok)
        await rig.vm.waitForInFlightWork()
        #expect(rig.history.updates.first?.video == .full(file))
    }

    // MARK: Whole stack: view model -> HistoryStoreRecorder -> HistoryStore -> exporter

    private func makeStack(copies: [URL], exporter: FakeTrimmedVideoExporter) throws
        -> (vm: AnalysisViewModel, analyzer: FakeAnalyzer, importer: DeletingImporter, store: HistoryStore, root: URL)
    {
        let analyzer = FakeAnalyzer()
        let importer = DeletingImporter(copies: copies)
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let playback = PlaybackModel(player: FakePlayer(recorder: OrderRecorder()), buildTimeline: BuildProbe(.ready(timeline)).closure)
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, exporter: exporter)
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: ReanalyzeProbe().closure,
            history: HistoryStoreRecorder(store: store), historySettings: FakeSettings(keepVideos: true),
            thumbnails: FakeFrameImageProvider(width: 1280, height: 720))
        return (vm, analyzer, importer, store, root)
    }

    @Test func aResetDuringTheExportKeepsTheWorkingCopyUntilTheExportIsDone() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let exporter = FakeTrimmedVideoExporter()
        exporter.hold()
        let (vm, analyzer, importer, store, _) = try makeStack(copies: [file], exporter: exporter)
        let (s, _) = try windowed(file, windows: Self.windows)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s)
        let ok = await waitForPhase(vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        await exporter.waitForCalls(1)  // the export is running (held)

        vm.reset()
        try? await Task.sleep(for: .milliseconds(150))  // a wrong implementation would delete the copy meanwhile
        #expect(importer.discarded.isEmpty, "the copy is not discarded while the export is still running")
        #expect(FileManager.default.fileExists(atPath: file.path))

        exporter.release()
        await vm.waitForInFlightWork()
        #expect(exporter.calls.count == 1)
        #expect(exporter.calls.first?.segments == expectedSegments(s))
        #expect(exporter.sourceExistedAfterHold == [true], "the export still read a live working copy")
        #expect(importer.discarded == [file], "discarded only afterwards")
        let entries = try await store.list()
        let entry = try #require(entries.compactMap { listing -> HistoryEntry? in
            if case let .entry(e) = listing { return e } else { return nil }
        }.first)
        #expect(entry.hasVideo)
        #expect(entry.trimmedVideo == StoredTrimmedVideo(ranges: expectedSegments(s)))
        #expect(vm.phase == .idle)
    }

    @Test func aNewImportDuringTheExportAlsoWaitsForIt() async throws {
        let first = try makeVideoFile("first.mov")
        let second = try makeVideoFile("second.mov")
        defer { removeVideoFile(first); removeVideoFile(second) }
        let exporter = FakeTrimmedVideoExporter()
        exporter.hold()
        let (vm, analyzer, importer, _, _) = try makeStack(copies: [first, second], exporter: exporter)
        let (s1, _) = try windowed(first, windows: Self.windows)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s1)
        let ok = await waitForPhase(vm, "first results") { $0.resultsSession != nil }
        try #require(ok)
        await exporter.waitForCalls(1)
        vm.importVideo(from: picked)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(importer.discarded.isEmpty)
        #expect(FileManager.default.fileExists(atPath: first.path))
        exporter.release()
        await analyzer.waitForCalls(2)
        let (s2, _) = try windowed(second, windows: [])
        analyzer.complete(s2, call: 1)
        let ok2 = await waitForPhase(vm, "second results") { $0.resultsSession?.videoURL == second }
        try #require(ok2)
        await vm.waitForInFlightWork()
        #expect(exporter.sourceExistedAfterHold == [true])
        #expect(importer.discarded == [first])
    }

    @Test func aFailingExportStillSavesTheResultAndNothingIsLeftInStaging() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let exporter = FakeTrimmedVideoExporter()
        exporter.fail(with: TrimmedVideoError.exportFailed, leavePartialFile: true)
        let (vm, analyzer, _, store, root) = try makeStack(copies: [file], exporter: exporter)
        let (s, _) = try windowed(file, windows: Self.windows)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s)
        let ok = await waitForPhase(vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        await vm.waitForInFlightWork()
        let listing = try await store.list()
        try #require(listing.count == 1)
        guard case let .entry(entry) = listing[0] else { Issue.record("expected a readable entry"); return }
        #expect(!entry.hasVideo && entry.trimmedVideo == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(entry.id.uuidString + "/video.mov").path))
        let staging = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".staging").path)) ?? []
        #expect(staging.isEmpty)
        #expect(vm.phase.resultsSession != nil, "results are shown regardless")
    }

    @Test func keepVideosOffExportsNothingThroughTheWholeStack() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let exporter = FakeTrimmedVideoExporter()
        let analyzer = FakeAnalyzer()
        let importer = DeletingImporter(copies: [file])
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let playback = PlaybackModel(player: FakePlayer(recorder: OrderRecorder()), buildTimeline: BuildProbe(.ready(timeline)).closure)
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, exporter: exporter)
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: ReanalyzeProbe().closure,
            history: HistoryStoreRecorder(store: store), historySettings: FakeSettings(keepVideos: false),
            thumbnails: FakeFrameImageProvider(width: 1280, height: 720))
        let (s, _) = try windowed(file, windows: Self.windows)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(s)
        let ok = await waitForPhase(vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        await vm.waitForInFlightWork()
        #expect(exporter.calls.isEmpty)
        let listing = try await store.list()
        guard case let .entry(entry)? = listing.first else { Issue.record("expected an entry"); return }
        #expect(!entry.hasVideo && entry.trimmedVideo == nil)
    }
}
