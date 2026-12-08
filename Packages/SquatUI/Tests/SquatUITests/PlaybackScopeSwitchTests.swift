import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// T3: `PlaybackModel.scope` / `setScope(_:)` / `canShowFullVideo` (docs/trimmed-playback-plan.md design item 6).
//
// CONTRACT
//  * Default `.trimmed` on every load; not persisted. `canShowFullVideo` = the clip was trimmed (non-identity map)
//    and it is not a saved video.
//  * `setScope` while `.ready` and `canShowFullVideo`, to a different scope: reloads the player item (trimmed: the
//    composition; full: the plain URL, either `load(url:segments: [], startingAt:)` or `load(url:)` + seek),
//    starting at the same MOMENT (display -> source -> display of the other map; a gap snaps forward via
//    `nearestDisplayTime`), and plays again if it was playing (a `play()` after the reload; paused stays paused).
//    The state stays `.ready` (no `.loading`), the timeline and the overlay toggle are kept, no new overlay
//    build is started.
//  * Same scope, `!canShowFullVideo`, and any state but `.ready` (idle, loading, rebuilding, unavailable): no
//    player call, no state change.
//  * In the full scope the overlay time, markers, jumps and steps are in source time (identity), and trimmed
//    frames can be stepped onto.

@MainActor
@Suite("Trimmed playback: scope switch", .timeLimit(.minutes(1)))
struct PlaybackScopeSwitchTests {
    @Test func switchingToFullWhilePlayingReloadsThePlainFileAtTheMappedMomentAndResumes() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, probe) = scene.makeModel()
        try await scene.loadReady(model)
        let d = scene.map.segments[1].displayStart + 2.5
        player.now = CMTime(seconds: d, preferredTimescale: 600_000)
        model.play()
        let source = try #require(scene.map.sourceTime(forDisplay: d))
        let before = player.calls.count

        model.setScope(.full)

        #expect(model.state.isReady, "no .loading flicker; got \(model.state)")
        #expect(model.scope == .full)
        let start = try #require(player.plainReload(after: before, url: scene.url), "plain reload; got \(player.calls.dropFirst(before))")
        #expect(abs(start - source) < 1e-3, "starts at the source time \(source); got \(start)")
        let added = Array(player.calls.dropFirst(before))
        let reloadIndex = try #require(added.firstIndex {
            if case .loadSegments = $0 { true } else if case .load = $0 { true } else { false }
        })
        let playIndex = try #require(added.lastIndex(of: .play), "resumes playing; got \(added)")
        #expect(playIndex > reloadIndex, "play comes after the reload; got \(added)")
        #expect(model.isPlaying)
        #expect(model.canShowFullVideo, "the way back stays available")
        #expect(probe.callCount == 1, "no new overlay build")
        #expect(model.state.timeline != nil && model.isOverlayEnabled, "the overlay survives")
    }

    @Test func inTheFullScopeTheOverlayTimeIsTheSourceTime() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        model.seek(toPlayerTime: 7.0)
        #expect(model.overlayTime() == 7.0)
        #expect(model.displayMarkers == model.state.timeline?.markers, "markers are source times in the full scope")
        let bottom = try #require(model.state.timeline).markers[1].bottomTime
        #expect(model.canJump(toRep: 2))
        model.jump(toRep: 2)
        #expect(abs(model.currentTime - bottom) < 1e-5)
    }

    @Test func switchingBackMapsTheSameMomentToDisplayTime() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        let source = scene.source(scene.firstFrame(ofWindow: 1)) + 4
        model.seek(toPlayerTime: source)
        let before = player.calls.count

        model.setScope(.trimmed)

        #expect(model.scope == .trimmed)
        #expect(model.state.isReady)
        let reload = try #require(player.trimmedReload(after: before), "composition again; got \(player.calls.dropFirst(before))")
        #expect(reload.segments == scene.map.segments.map(\.sourceRange))
        let want = try #require(scene.map.displayTime(forSource: source))
        #expect(abs(reload.start - want) < 1e-3, "start \(reload.start) vs \(want)")
        #expect(!player.didPlay(after: before), "was paused: stays paused")
        #expect(!model.isPlaying)
        #expect(player.loads.isEmpty, "never the plain load(url:) for the composition")
    }

    @Test func aSourceTimeInATrimmedGapSnapsForwardToTheNextSegment() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        let gap = scene.source(scene.lastFrame(ofWindow: 0)) + 0.5
        try #require(scene.map.displayTime(forSource: gap) == nil, "setup: in the gap")
        model.seek(toPlayerTime: gap)
        let before = player.calls.count
        model.setScope(.trimmed)
        let reload = try #require(player.trimmedReload(after: before))
        #expect(abs(reload.start - scene.map.nearestDisplayTime(forSource: gap)) < 1e-6)
        #expect(abs(reload.start - scene.map.segments[1].displayStart) < 1e-3, "the start of window 2; got \(reload.start)")
    }

    @Test func aSourceTimeBeforeTheFirstSegmentSnapsToItsStart() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        model.seek(toPlayerTime: 0.1)  // inside the trimmed lead-in
        let before = player.calls.count
        model.setScope(.trimmed)
        let reload = try #require(player.trimmedReload(after: before))
        #expect(abs(reload.start) < 1e-6, "start of the first segment; got \(reload.start)")
    }

    @Test func switchingWhilePlayingBackKeepsPlaying() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        model.seek(toPlayerTime: scene.source(scene.firstFrame(ofWindow: 0)) + 1)
        model.play()
        let before = player.calls.count
        model.setScope(.trimmed)
        #expect(player.didPlay(after: before))
        #expect(model.isPlaying)
        #expect(model.state.isReady)
    }

    @Test func settingTheCurrentScopeDoesNothing() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        let before = player.calls.count
        model.setScope(.trimmed)
        #expect(player.calls.count == before, "got \(player.calls.dropFirst(before))")
        #expect(model.scope == .trimmed)
    }

    @Test func aNewLoadAlwaysStartsTrimmed() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        try #require(model.scope == .full)
        try await scene.loadReady(model)
        #expect(model.scope == .trimmed, "not persisted")
    }

    @Test func theScopeSurvivesChangePersonWhenStillPossible() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        var lifter = SyntheticLifter()
        lifter.depths = [0.4]; lifter.holdBefore = 5; lifter.holdAfter = 5
        var other = SyntheticScene.session(SyntheticScene.candidates([lifter], originalStart: TrimPlaybackScene.originalStart))
        other.videoURL = scene.url
        try #require(!other.playbackTimeMap.isIdentity, "setup: the new person is trimmed too")
        let before = player.calls.count
        model.replaceSession(other)
        await model.waitForPendingBuild()
        #expect(model.scope == .full)
        #expect(model.canShowFullVideo)
        #expect(player.trimmedReload(after: before) == nil, "the full video stays the full video")
    }

    // MARK: Not possible

    @Test func aClipWithoutTrimmingCannotSwitch() async throws {
        let player = FakePlayer()
        let t = OverlayTimeline(frames: [OverlayFrame(time: 0, hasDetection: true)], timeOffset: 0.25)
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(t)).closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(!model.canShowFullVideo)
        let before = player.calls.count
        model.setScope(.full)
        #expect(player.calls.count == before)
        #expect(model.scope == .trimmed)
        #expect(!model.canShowFullVideo)
    }

    @Test func notReadyStatesIgnoreTheSwitch() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        // idle
        let (idle, idlePlayer, _) = scene.makeModel()
        idle.setScope(.full)
        #expect(idlePlayer.calls.isEmpty)
        #expect(idle.scope == .trimmed)
        // loading (build gated)
        let player = FakePlayer()
        let probe = BuildProbe(.ready(scene.timeline))
        probe.gate(call: 0)
        let loading = PlaybackModel(player: player, buildTimeline: probe.closure)
        loading.load(session: scene.session)
        #expect(loading.state == .loading)
        let before = player.calls.count
        loading.setScope(.full)
        #expect(player.calls.count == before, "ignored while loading; got \(player.calls.dropFirst(before))")
        #expect(loading.scope == .trimmed)
        probe.open(call: 0)
        await loading.waitForPendingBuild()
        // unavailable (no file)
        let gone = PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure)
        var missing = scene.session
        missing.videoURL = URL(fileURLWithPath: "/nonexistent/clip.mov")
        gone.load(session: missing)
        #expect(gone.state == .unavailable)
        gone.setScope(.full)
        #expect(gone.state == .unavailable)
        #expect(gone.scope == .trimmed)
    }

    @Test func theSwitchIsIgnoredWhileTheOverlayIsRebuilding() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let player = FakePlayer()
        let probe = BuildProbe(.ready(scene.timeline))
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        try await scene.loadReady(model)
        probe.gate(call: 1)
        model.replaceSession(scene.session)
        try #require(model.state == .rebuilding)
        let before = player.calls.count
        model.setScope(.full)
        #expect(player.calls.count == before, "canSeek is false: no switch; got \(player.calls.dropFirst(before))")
        #expect(model.scope == .trimmed)
        probe.open(call: 1)
        await model.waitForPendingBuild()
    }

    // MARK: Step in the full scope

    @Test func inTheFullScopeStepGoesThroughTrimmedFrames() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.setScope(.full)
        let times = scene.session.candidates.times
        let last = try #require(times.firstIndex { $0 >= scene.lastFrame(ofWindow: 0) - 1e-9 })
        let here = scene.source(times[last])
        model.seek(toPlayerTime: here)
        let before = player.calls.count
        model.step(.next)
        let next = scene.source(times[last + 1])
        try #require(scene.map.displayTime(forSource: next) == nil, "setup: that frame is trimmed")
        let added = Array(player.calls.dropFirst(before))
        #expect(added == [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: next))],
                "the full scope lands on the trimmed frame; got \(added)")
    }

    // MARK: Teardown and failure after a switch

    @Test func tearDownAfterASwitchWhilePlayingStopsEverything() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        model.setScope(.full)
        model.tearDown()
        #expect(!model.isPlaying)
        #expect(model.state == .idle)
        #expect(player.calls.suffix(2) == [.pause, .tearDown])
        #expect(model.duration == nil)
        #expect(!model.canShowFullVideo)
    }

    @Test func anItemFailureAfterASwitchIsUnavailableAndNotPlaying() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        model.setScope(.full)
        player.reportItemFailed()
        #expect(model.state == .unavailable)
        #expect(!model.isPlaying)
        let before = player.calls.count
        model.setScope(.trimmed)
        #expect(player.calls.count == before, "no switching an unavailable video")
    }

    @Test func aStaleDurationLookupFromBeforeTheSwitchIsDiscarded() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let player = FakePlayer()
        player.gateDuration(call: 0)
        player.durations = [0: 999]
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(scene.timeline)).closure)
        try await scene.loadReady(model)
        await player.waitForDurationCalls(1)
        model.setScope(.full)
        player.openDuration(call: 0)
        await player.waitForDurationReturn(call: 0)
        await Task.yield()
        #expect(model.duration != 999, "the composition's duration must not leak into the full video; got \(String(describing: model.duration))")
    }
}
