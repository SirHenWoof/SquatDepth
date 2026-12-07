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
    struct Save { var session: AnalysisSession; var thumbnail: Data; var videoSource: URL?; var onMain: Bool; var id: UUID }
    struct Update { var id: UUID; var session: AnalysisSession; var onMain: Bool }
    struct Boom: Error {}

    private let lock = NSLock()
    private var _saves: [Save] = []
    private var _updates: [Update] = []
    private var _failSave = false
    private var _failUpdate = false

    var saves: [Save] { lock.withLock { _saves } }
    var updates: [Update] { lock.withLock { _updates } }
    func failSaves(_ on: Bool = true) { lock.withLock { _failSave = on } }
    func failUpdates(_ on: Bool = true) { lock.withLock { _failUpdate = on } }

    func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?) async throws -> UUID {
        let main = pthread_main_np() != 0
        let id = UUID()
        let fail = lock.withLock { () -> Bool in
            _saves.append(Save(session: session, thumbnail: thumbnail, videoSource: videoSource, onMain: main, id: id))
            return _failSave
        }
        if fail { throw Boom() }
        return id
    }

    func updateChoice(id: UUID, session: AnalysisSession) async throws {
        let main = pthread_main_np() != 0
        let fail = lock.withLock { () -> Bool in
            _updates.append(Update(id: id, session: session, onMain: main))
            return _failUpdate
        }
        if fail { throw Boom() }
    }
}

struct FakeSettings: HistorySettings { var keepVideos: Bool }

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
