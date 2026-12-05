import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 4 (T9): PlaybackModel + PlayerControlling (D2, D4, D9, D10) and AnalysisViewModel's ownership of
// it. No sleeps: Observation / continuations; watchdogs fire only on the failure path.

// MARK: - Fixtures

/// Player time of frame k in `timeline()`: k / 30 + 0.25.
private let offset = 0.25
private let frameCount = 10
private func playerTime(_ k: Int) -> TimeInterval { Double(k) / 30 + offset }

/// Rep 1's bottom is chosen so that microsecond NEAREST rounding (1_234_567) and CEIL (1_234_568) differ.
private let rep1Bottom = 1.2345671
private let rep2Bottom = 2.5

/// 10 analysed frames at 30 fps, offset 0.25, two markers (player-timeline bottoms).
private func timeline(offset: TimeInterval = offset, detection: Bool = true) -> OverlayTimeline {
    OverlayTimeline(
        frames: (0..<frameCount).map { OverlayFrame(time: Double($0) / 30, hasDetection: detection) },
        markers: [
            RepMarker(repNumber: 1, bottomTime: rep1Bottom, startTime: nil, endTime: nil, kind: .depthMet),
            RepMarker(repNumber: 2, bottomTime: rep2Bottom, startTime: nil, endTime: nil, kind: .aboveParallel),
        ],
        timeOffset: offset)
}

private func micros(_ t: TimeInterval) -> CMTime { CMTime(value: Int64((t * 1_000_000).rounded(.up)), timescale: 1_000_000) }

private func lifter(_ configure: (inout SyntheticLifter) -> Void = { _ in }) -> SyntheticLifter {
    var l = SyntheticLifter()
    configure(&l)
    return l
}

// MARK: - PlaybackModel

@MainActor
@Suite("PlaybackModel", .timeLimit(.minutes(1)))
struct PlaybackModelTests {
    func make(_ build: OverlayBuildResult = .ready(timeline())) -> (PlaybackModel, FakePlayer, BuildProbe) {
        let player = FakePlayer()
        let probe = BuildProbe(build)
        return (PlaybackModel(player: player, buildTimeline: probe.closure), player, probe)
    }

    /// A model in `.ready` for a real file; the caller removes the file.
    func makeReady(
        _ build: OverlayBuildResult = .ready(timeline()), sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (PlaybackModel, FakePlayer, URL) {
        let (model, player, _) = make(build)
        let file = try makeVideoFile()
        model.load(session: Fixtures.session(url: file))
        let ok = await waitForPlayback(model, "ready", sourceLocation: sourceLocation) { $0.isReady }
        if !ok { removeVideoFile(file) }
        try #require(ok, "setup: model never became ready", sourceLocation: sourceLocation)
        return (model, player, file)
    }

    // MARK: Loading

    @Test func startsIdle() {
        let (model, player, probe) = make()
        #expect(model.state == .idle)
        #expect(!model.isPlaying)
        #expect(!model.isOverlayEnabled)
        #expect(player.calls.isEmpty)
        #expect(probe.callCount == 0)
    }

    @Test func loadGoesLoadingThenReadyWithTheTimelineBuiltOffTheMainThread() async throws {
        let (model, player, probe) = make(.ready(timeline()))
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let session = Fixtures.session(url: file)

        model.load(session: session)
        #expect(model.state == .loading, "load is synchronous up to .loading")
        #expect(player.loads == [file], "the player item is the working copy, loaded synchronously")

        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(model.state == .ready(timeline()))
        #expect(model.isOverlayEnabled, "a timeline with detections enables the overlay")
        #expect(!model.isPlaying, "loading never autoplays")
        #expect(probe.sessions == [session])
        #expect(probe.onMainThread == [false], "the timeline must be built off the main actor")
    }

    @Test func theDefaultBuilderIsOverlayTimelineBuilder() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        var session = SyntheticScene.session(SyntheticScene.candidates([lifter()]))
        session.videoURL = file
        guard case .ready(let expected) = OverlayTimelineBuilder.build(session: session) else {
            Issue.record("setup: the synthetic session must build"); return
        }
        let player = FakePlayer()
        let model = PlaybackModel(player: player)
        model.load(session: session)
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(model.state == .ready(expected))
        #expect(model.isOverlayEnabled)
    }

    @Test func aMismatchIsPlainVideoWithTheOverlayDisabled() async throws {
        let (model, player, file) = try await makeReady(.mismatch)
        defer { removeVideoFile(file) }
        #expect(model.state == .ready(nil))
        #expect(!model.isOverlayEnabled)
        #expect(player.loads == [file], "the plain video still loads")
        model.toggleOverlay()
        #expect(!model.isOverlayEnabled, "toggleOverlay is a no-op without a timeline")
        model.play()
        #expect(model.isPlaying, "plain video still plays")
        #expect(player.calls.last == .play)
    }

    @Test func aTimelineWithoutAnyDetectionIsPlainVideo() async throws {
        let (model, _, file) = try await makeReady(.ready(timeline(detection: false)))
        defer { removeVideoFile(file) }
        #expect(model.state == .ready(nil))
        #expect(!model.isOverlayEnabled)
        model.toggleOverlay()
        #expect(!model.isOverlayEnabled)
    }

    @Test func anAmbiguousSessionIsPlainVideoWithTheOverlayDisabled() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        var session = SyntheticScene.session(SyntheticScene.candidates([lifter { $0.cx = 0.3 }, lifter { $0.cx = 0.75 }]))
        try #require(session.selection.status == .ambiguous, "setup: two equal squatters are ambiguous")
        session.videoURL = file
        let player = FakePlayer()
        let model = PlaybackModel(player: player)  // real builder
        model.load(session: session)
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(model.state == .ready(nil))
        #expect(!model.isOverlayEnabled)
        model.toggleOverlay()
        #expect(!model.isOverlayEnabled)
        #expect(player.loads == [file])
    }

    @Test func aNoSubjectSessionIsPlainVideo() async throws {
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        var session = SyntheticScene.session(SyntheticScene.candidates([lifter { $0.absent = [0...100] }]))
        try #require(session.selection.status == .none)
        session.videoURL = file
        let model = PlaybackModel(player: FakePlayer())
        model.load(session: session)
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(model.state == .ready(nil))
        #expect(!model.isOverlayEnabled)
    }

    @Test func aMissingVideoFileIsUnavailableWithoutBuildingOrLoading() async throws {
        let (model, player, probe) = make()
        let gone = try Fixtures.tempDirectory().appendingPathComponent("deleted.mov")
        defer { removeVideoFile(gone) }
        model.load(session: Fixtures.session(url: gone))
        await waitForPlayback(model, "unavailable") { $0 == .unavailable }
        await model.waitForPendingBuild()
        #expect(model.state == .unavailable)
        #expect(!model.isOverlayEnabled)
        #expect(player.loads.isEmpty, "no player item for a file that is gone")
        #expect(probe.callCount == 0, "no overlay build for a file that is gone")
        model.play()
        #expect(!model.isPlaying, "nothing to play")
    }

    @Test func aSecondLoadSupersedesTheFirstAndItsLateResultIsDiscarded() async throws {
        let first = timeline(offset: 1), second = timeline(offset: 2)
        let player = FakePlayer()
        let probe = BuildProbe(.ready(second), results: [0: .ready(first)])
        probe.gate(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let a = try makeVideoFile("a.mov"), b = try makeVideoFile("b.mov")
        defer { removeVideoFile(a); removeVideoFile(b) }

        model.load(session: Fixtures.session(url: a))
        await probe.waitForBuilds(1)
        model.load(session: Fixtures.session(url: b))
        #expect(model.state == .loading)
        await waitForPlayback(model, "ready with the second timeline") { $0 == .ready(second) }

        probe.open(call: 0)  // the first build returns late
        await model.waitForPendingBuild()
        #expect(model.state == .ready(second), "the superseded build's late result must be discarded")
        #expect(player.loads == [a, b])
        #expect(probe.onMainThread.allSatisfy { !$0 })
    }

    @Test func tearDownDuringABuildDiscardsTheLateResult() async throws {
        let (model, player, probe) = make()
        probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await probe.waitForBuilds(1)
        #expect(model.state == .loading)
        model.tearDown()
        #expect(model.state == .idle)
        probe.open(call: 0)
        await model.waitForPendingBuild()
        #expect(model.state == .idle, "a build finishing after tearDown must not resurrect the player")
        #expect(!model.isOverlayEnabled)
        #expect(player.calls.last == .tearDown)
    }

    // MARK: Overlay toggle, play/pause

    @Test func toggleOverlayFlips() async throws {
        let (model, _, file) = try await makeReady()
        defer { removeVideoFile(file) }
        #expect(model.isOverlayEnabled)
        model.toggleOverlay()
        #expect(!model.isOverlayEnabled)
        model.toggleOverlay()
        #expect(model.isOverlayEnabled)
    }

    @Test func playAndPauseUpdateIsPlayingAndCallThePlayer() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        #expect(model.isPlaying)
        model.pause()
        #expect(!model.isPlaying)
        #expect(player.calls == [.load(file), .play, .pause])
    }

    @Test func playWhileIdleIsANoOp() {
        let (model, player, _) = make()
        model.play()
        #expect(!model.isPlaying)
        #expect(!player.calls.contains(.play))
    }

    // MARK: Seeking

    @Test func seekToPlayerTimeUsesMicrosecondCeilAndZeroTolerance() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: 1.0000001)
        #expect(player.seeks == [.seek(value: 1_000_001, timescale: 1_000_000, beforeValue: 0, afterValue: 0)])
    }

    @Test func jumpToRepPausesThenSeeksToTheMarkerBottomWithZeroTolerance() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.jump(toRep: 1)
        #expect(!model.isPlaying)
        #expect(Array(player.calls.suffix(2)) == [
            .pause, .seek(value: 1_234_568, timescale: 1_000_000, beforeValue: 0, afterValue: 0),
        ], "pause first, then seek to ceil(bottom * 1e6) / 1e6 with zero tolerance; got \(player.calls)")
        #expect(OverlayTimeline.seekTime(forPlayerTime: rep1Bottom).value == 1_234_568, "fixture sanity")

        model.jump(toRep: 2)
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: rep2Bottom)))
        #expect(player.seeks.count == 2)
    }

    @Test(arguments: [0, 3, -1, 99])
    func jumpToAnUnknownRepDoesNotSeek(rep: Int) async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.jump(toRep: rep)
        #expect(player.seeks.isEmpty)
    }

    @Test func jumpWithoutATimelineDoesNotSeek() async throws {
        let (model, player, file) = try await makeReady(.mismatch)
        defer { removeVideoFile(file) }
        model.jump(toRep: 1)
        #expect(player.seeks.isEmpty)
    }

    // MARK: Frame stepping

    @Test func stepMovesBetweenAnalysedFramesFromTheCurrentTime() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        player.now = try #require(t.seekTime(forFrameAt: 3))
        model.play()

        model.step(.next)
        #expect(!model.isPlaying, "stepping pauses")
        #expect(Array(player.calls.suffix(2)) == [.pause, FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 4)))])

        model.step(.previous)
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 3))))
        model.step(.previous)
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 2))))
        #expect(player.seeks.count == 3)
        #expect(player.now.seconds >= playerTime(2) && player.now.seconds < playerTime(2) + 1e-5)
    }

    @Test func stepFromBetweenTwoFramesGoesToTheirTimes() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        let between = micros(playerTime(3) + 0.01)
        player.now = between
        model.step(.next)
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 4))))
        player.now = between
        model.step(.previous)
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 3))))
    }

    @Test func stepAtTheEndsDoesNotSeek() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        player.now = try #require(t.seekTime(forFrameAt: frameCount - 1))
        model.step(.next)
        #expect(player.seeks.isEmpty, "no frame after the last")
        player.now = try #require(t.seekTime(forFrameAt: 0))
        model.step(.previous)
        #expect(player.seeks.isEmpty, "no frame before the first")
        player.now = .zero  // before the offset
        model.step(.previous)
        #expect(player.seeks.isEmpty)
        model.step(.next)
        #expect(player.seeks == [FakePlayer.zeroToleranceSeek(try #require(t.seekTime(forFrameAt: 0)))], "next from before the first frame is frame 0")
    }

    @Test func stepWithoutATimelineDoesNotSeek() async throws {
        let (model, player, file) = try await makeReady(.mismatch)
        defer { removeVideoFile(file) }
        player.now = micros(playerTime(3))
        model.step(.next)
        model.step(.previous)
        #expect(player.seeks.isEmpty)
    }

    // MARK: Teardown

    @Test func tearDownPausesThenReleasesTheItemAndIsIdempotent() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.tearDown()
        #expect(Array(player.calls.suffix(2)) == [.pause, .tearDown], "pause, then release the item; got \(player.calls)")
        #expect(model.state == .idle)
        #expect(!model.isPlaying)
        #expect(!model.isOverlayEnabled)

        model.tearDown()
        #expect(model.state == .idle)
        #expect(!model.isPlaying)
        #expect(player.calls.last == .tearDown, "tearDown always reaches the player (cheap, idempotent there)")
        model.play()
        #expect(!model.isPlaying, "nothing to play after tearDown")
    }
}

// MARK: - T11 gap tests (lead's T10 decisions)

extension PlaybackModelTests {
    /// (a) Plain video can still be scrubbed: microsecond ceil, zero tolerance, in `.ready(nil)`.
    @Test(arguments: [OverlayBuildResult.mismatch, .ready(timeline(detection: false))])
    func seekWorksInPlainVideoWithZeroToleranceAndMicrosecondCeil(build: OverlayBuildResult) async throws {
        let (model, player, file) = try await makeReady(build)
        defer { removeVideoFile(file) }
        try #require(model.state == .ready(nil), "setup: plain video")
        model.seek(toPlayerTime: 1.0000001)
        model.seek(toPlayerTime: rep1Bottom)
        #expect(player.seeks == [
            .seek(value: 1_000_001, timescale: 1_000_000, beforeValue: 0, afterValue: 0),
            .seek(value: 1_234_568, timescale: 1_000_000, beforeValue: 0, afterValue: 0),
        ], "got \(player.calls)")
        #expect(!player.calls.contains(.pause), "seeking does not pause")
    }

    /// (b) Plain video: jump and step do NOTHING (no pause, no seek), even while playing.
    @Test func jumpAndStepDoNothingInPlainVideo() async throws {
        let (model, player, file) = try await makeReady(.mismatch)
        defer { removeVideoFile(file) }
        model.play()
        let before = player.calls
        player.now = micros(playerTime(3))
        for rep in [1, 2, 0, 99] { model.jump(toRep: rep) }
        model.step(.next)
        model.step(.previous)
        #expect(player.calls == before, "no pause and no seek; got \(player.calls)")
        #expect(model.isPlaying, "still playing: nothing paused it")
    }

    /// (b) Unknown rep with a timeline: no pause, no seek.
    @Test(arguments: [0, 3, -1, 99])
    func jumpToAnUnknownRepDoesNotPause(rep: Int) async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        let before = player.calls
        model.jump(toRep: rep)
        #expect(player.calls == before, "got \(player.calls)")
        #expect(model.isPlaying)
    }

    /// (b) Step at either end with a timeline: no pause, no seek.
    @Test func stepAtEitherEndDoesNotPause() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        model.play()
        let before = player.calls
        player.now = try #require(t.seekTime(forFrameAt: frameCount - 1))
        model.step(.next)
        player.now = try #require(t.seekTime(forFrameAt: 0))
        model.step(.previous)
        player.now = .zero
        model.step(.previous)
        #expect(player.calls == before, "got \(player.calls)")
        #expect(model.isPlaying)
    }

    /// (c) canJumpToReps is true only in `.ready(non-nil)`.
    @Test func canJumpToRepsOnlyWithATimeline() async throws {
        // idle
        let (idle, _, probe) = make()
        #expect(!idle.canJumpToReps, "idle")
        // loading
        probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        idle.load(session: Fixtures.session(url: file))
        try #require(idle.state == .loading)
        #expect(!idle.canJumpToReps, "loading")
        probe.open(call: 0)
        await waitForPlayback(idle, "ready") { $0.isReady }
        #expect(idle.state == .ready(timeline()))
        #expect(idle.canJumpToReps, "ready(timeline)")
        idle.toggleOverlay()
        #expect(!idle.isOverlayEnabled)
        #expect(idle.canJumpToReps, "hiding the overlay does not hide the rep jumps")
        idle.tearDown()
        #expect(!idle.canJumpToReps, "after tearDown")

        // ready(nil): mismatch and no-detection timeline
        for build in [OverlayBuildResult.mismatch, .ready(timeline(detection: false))] {
            let (plain, _, f) = try await makeReady(build)
            defer { removeVideoFile(f) }
            #expect(plain.state == .ready(nil))
            #expect(!plain.canJumpToReps, "ready(nil) for \(build)")
        }

        // unavailable
        let (gone, _, _) = make()
        let missing = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
        defer { removeVideoFile(missing) }
        gone.load(session: Fixtures.session(url: missing))
        await waitForPlayback(gone, "unavailable") { $0 == .unavailable }
        #expect(!gone.canJumpToReps, "unavailable")
    }

    /// (d) The end-of-playback handler stops `isPlaying` (no looping: no play/seek issued).
    @Test func playingToTheEndSetsIsPlayingFalse() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        #expect(player.endHandler != nil, "the model registers an end handler with its player")
        model.play()
        #expect(model.isPlaying)
        let before = player.calls
        player.finishPlaying()
        #expect(!model.isPlaying)
        #expect(player.calls == before, "no looping: the model issues no play/seek at the end; got \(player.calls)")
        model.play()
        #expect(model.isPlaying, "play works again after the end")
    }

    @Test func theEndHandlerIsRegisteredAtInitAndDoesNotRetainTheModel() {
        let player = FakePlayer()
        weak var weakModel: PlaybackModel?
        do {
            let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
            weakModel = model
            #expect(player.endHandler != nil)
        }
        #expect(weakModel == nil, "the handler must not keep the model alive")
        player.finishPlaying()  // must not crash after the model is gone
    }
}

// MARK: - Review gaps: duration, currentTime, overlayTime (existing behaviour)

/// `Fixtures.candidates()` times are [0, 1/30, 2/30] with originalStartTime 0.25.
private let fixtureFallback = 2.0 / 30 + 0.25

extension PlaybackModelTests {
    func makeReady(player: FakePlayer, _ build: OverlayBuildResult = .ready(timeline()), session: (URL) -> AnalysisSession = { Fixtures.session(url: $0) },
                   sourceLocation: SourceLocation = #_sourceLocation) async throws -> (PlaybackModel, URL) {
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(build).closure)
        let file = try makeVideoFile()
        model.load(session: session(file))
        let ok = await waitForPlayback(model, "ready", sourceLocation: sourceLocation) { $0.isReady }
        if !ok { removeVideoFile(file) }
        try #require(ok, "setup: model never became ready", sourceLocation: sourceLocation)
        return (model, file)
    }

    // MARK: duration

    @Test func durationIsNilBeforeAnyLoad() {
        let (model, _, _) = make()
        #expect(model.duration == nil)
    }

    @Test func theAssetDurationWinsOverTheFallback() async throws {
        let player = FakePlayer()
        player.durationFallback = 7.5
        player.gateDuration(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(timeline())).closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        #expect(model.duration.map { abs($0 - fixtureFallback) < 1e-9 } == true,
                "before the asset answers: the last analysed frame's player time; got \(String(describing: model.duration))")
        await player.waitForDurationCalls(1)
        player.openDuration(call: 0)
        await waitForPlaybackValue(model, "asset duration", read: \.duration) { $0 == 7.5 }
        #expect(model.duration == 7.5)
        #expect(player.durationCallCount == 1, "one itemDuration() per load")
    }

    @Test func theFallbackIsTheLastAnalysedTimePlusTheOriginalStart() async throws {
        let player = FakePlayer()  // itemDuration() -> nil
        let candidates = Fixtures.candidates(frames: 90, originalStart: 1.5)
        let (model, file) = try await makeReady(player: player, session: { Fixtures.session(url: $0, candidates: candidates) })
        defer { removeVideoFile(file) }
        await player.waitForDurationCalls(1)
        await player.waitForDurationReturn(call: 0)
        let expected = 89.0 / 30 + 1.5
        #expect(model.duration.map { abs($0 - expected) < 1e-9 } == true, "got \(String(describing: model.duration))")
    }

    @Test func durationIsNilWithNoAnalysedTimesAndNoAssetDuration() async throws {
        let player = FakePlayer()
        let empty = Fixtures.candidates(frames: 0)
        try #require(empty.times.isEmpty, "setup")
        let (model, file) = try await makeReady(player: player, .mismatch, session: { Fixtures.session(url: $0, candidates: empty) })
        defer { removeVideoFile(file) }
        await player.waitForDurationReturn(call: 0)
        #expect(model.duration == nil)
    }

    @Test func durationIsResetByTearDownAndByTheNextLoad() async throws {
        let player = FakePlayer()
        player.durations = [0: 7.5, 1: nil]
        let (model, file) = try await makeReady(player: player)
        defer { removeVideoFile(file) }
        await waitForPlaybackValue(model, "asset duration", read: \.duration) { $0 == 7.5 }

        model.tearDown()
        #expect(model.duration == nil, "tearDown resets the duration")

        let second = try makeVideoFile("b.mov")
        defer { removeVideoFile(second) }
        model.load(session: Fixtures.session(url: second, candidates: Fixtures.candidates(frames: 0)))
        #expect(model.duration == nil, "the next load must not show the previous asset's duration")
        await player.waitForDurationReturn(call: 1)
        #expect(model.duration == nil)

        model.load(session: Fixtures.session(url: second))
        #expect(model.duration.map { abs($0 - fixtureFallback) < 1e-9 } == true, "a load starts from its own fallback")
    }

    @Test func aLateAssetDurationFromASupersededLoadIsDiscarded() async throws {
        let player = FakePlayer()
        player.durations = [0: 9.0, 1: 3.0]
        player.gateDuration(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(timeline())).closure)
        let a = try makeVideoFile("a.mov"), b = try makeVideoFile("b.mov")
        defer { removeVideoFile(a); removeVideoFile(b) }

        model.load(session: Fixtures.session(url: a))
        await player.waitForDurationCalls(1)
        model.load(session: Fixtures.session(url: b))
        await waitForPlaybackValue(model, "second asset duration", read: \.duration) { $0 == 3.0 }

        player.openDuration(call: 0)  // the first load's asset answers late
        await player.waitForDurationReturn(call: 0)
        await Task.yield()
        #expect(model.duration == 3.0, "the superseded load's duration must be discarded")
    }

    @Test func aLateAssetDurationAfterTearDownIsDiscarded() async throws {
        let player = FakePlayer()
        player.durations = [0: 9.0]
        player.gateDuration(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(timeline())).closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await player.waitForDurationCalls(1)
        model.tearDown()
        player.openDuration(call: 0)
        await player.waitForDurationReturn(call: 0)
        await Task.yield()
        #expect(model.duration == nil, "a duration arriving after tearDown must be discarded")
    }

    // MARK: currentTime

    @Test func theModelRegistersAPeriodicHandlerAtAbout10Hz() {
        let player = FakePlayer()
        _ = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
        #expect(player.periodicHandler != nil)
        #expect(player.periodicInterval == PlaybackModel.timeReadoutInterval)
        #expect(PlaybackModel.timeReadoutInterval == 0.1)
    }

    @Test func thePeriodicHandlerDoesNotRetainTheModel() {
        let player = FakePlayer()
        weak var weakModel: PlaybackModel?
        do {
            let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
            weakModel = model
        }
        #expect(weakModel == nil)
        player.firePeriodic(CMTime(seconds: 1, preferredTimescale: 600))  // must not crash
    }

    @Test func seekSetsCurrentTimeToTheSeekTarget() async throws {
        let (model, _, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: rep1Bottom)
        #expect(model.currentTime == OverlayTimeline.seekTime(forPlayerTime: rep1Bottom).seconds)
        #expect(model.currentTime == 1.234568)
    }

    @Test func seekInPlainVideoSetsCurrentTime() async throws {
        let (model, _, file) = try await makeReady(.mismatch)
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: 2.0)
        #expect(model.currentTime == 2.0)
    }

    @Test func jumpSetsCurrentTimeToTheMarkerSeekTarget() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.now = CMTime(seconds: 0.5, preferredTimescale: 600)  // where the pause lands
        model.jump(toRep: 2)
        #expect(model.currentTime == OverlayTimeline.seekTime(forPlayerTime: rep2Bottom).seconds,
                "the seek target, not the pause time; got \(model.currentTime)")
    }

    @Test func stepSetsCurrentTimeToTheAdjacentFrameTarget() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        player.now = try #require(t.seekTime(forFrameAt: 3))
        model.step(.next)
        #expect(model.currentTime == (try #require(t.seekTime(forFrameAt: 4))).seconds)
        model.step(.previous)
        #expect(model.currentTime == (try #require(t.seekTime(forFrameAt: 3))).seconds)
    }

    @Test func pauseSetsCurrentTimeFromThePlayer() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.now = CMTime(value: 2_100, timescale: 1_000)
        model.pause()
        #expect(model.currentTime == 2.1)
    }

    @Test func theEndHandlerSetsCurrentTimeFromThePlayer() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.now = CMTime(value: 3_300, timescale: 1_000)
        player.finishPlaying()
        #expect(model.currentTime == 3.3)
    }

    @Test func thePeriodicHandlerDrivesCurrentTime() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.firePeriodic(CMTime(value: 1_700, timescale: 1_000))
        #expect(model.currentTime == 1.7)
        player.firePeriodic(CMTime(value: 1_800, timescale: 1_000))
        #expect(model.currentTime == 1.8)
    }

    @Test func currentTimeIsClampedAtZeroAndIgnoresNonFiniteTimes() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        player.firePeriodic(CMTime(value: 1_000, timescale: 1_000))
        player.firePeriodic(CMTime(value: -500, timescale: 1_000))
        #expect(model.currentTime == 0, "negative player times clamp to 0")
        player.firePeriodic(CMTime(value: 1_000, timescale: 1_000))
        player.firePeriodic(.invalid)
        player.firePeriodic(.indefinite)
        #expect(model.currentTime == 1, "non-finite times are ignored")
    }

    @Test func currentTimeIsResetByLoadAndTearDown() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: 2)
        try #require(model.currentTime == 2)
        model.load(session: Fixtures.session(url: file))
        #expect(model.currentTime == 0, "load resets the playhead")
        await waitForPlayback(model, "ready") { $0.isReady }
        player.firePeriodic(CMTime(value: 1_500, timescale: 1_000))
        try #require(model.currentTime == 1.5)
        model.tearDown()
        #expect(model.currentTime == 0, "tearDown resets the playhead")
    }

    // MARK: overlayTime

    @Test func overlayTimeIsThePlayersLiveTimeWhilePlaying() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.now = CMTime(value: 1_234, timescale: 1_000)  // no periodic tick: currentTime is stale
        #expect(model.overlayTime() == 1.234)
        #expect(model.currentTime != 1.234, "fixture: the scrubber time has not caught up")
        player.now = .invalid
        #expect(model.overlayTime() == nil, "a non-finite live time is not usable")
    }

    @Test func overlayTimeIsTheModelsCurrentTimeWhilePaused() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: 2.0)
        player.now = CMTime(value: 1_900, timescale: 1_000)  // the player has not finished seeking yet
        #expect(model.overlayTime() == 2.0, "paused: the seek target, not the player's in-flight time")
        model.play()
        model.pause()
        #expect(model.overlayTime() == 1.9, "after pause: the pause time")
    }
}

// MARK: - NEW (review FAIL): superseded overlay builds are really cancelled

extension PlaybackModelTests {
    @Test func aSupersedingLoadCancelsTheRunningBuildTask() async throws {
        let first = timeline(offset: 1), second = timeline(offset: 2)
        let probe = CancellationProbe(.ready(second), results: [0: .ready(first)])
        probe.gate(call: 0)
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure)
        let a = try makeVideoFile("a.mov"), b = try makeVideoFile("b.mov")
        defer { removeVideoFile(a); removeVideoFile(b) }

        model.load(session: Fixtures.session(url: a))
        await probe.waitForBuilds(1)
        model.load(session: Fixtures.session(url: b))
        let observed = await probe.waitForCancellation(call: 0)
        #expect(observed, "the superseded build must see Task.isCancelled (propagate cancellation into the detached build)")
        if !observed { probe.open(call: 0) }

        await waitForPlayback(model, "ready with the second timeline") { $0 == .ready(second) }
        await model.waitForPendingBuild()
        #expect(model.state == .ready(second), "the cancelled build changes nothing")
        #expect(model.isOverlayEnabled)
    }

    @Test func tearDownCancelsTheRunningBuildTask() async throws {
        let probe = CancellationProbe(.ready(timeline()))
        probe.gate(call: 0)
        let player = FakePlayer()
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }

        model.load(session: Fixtures.session(url: file))
        await probe.waitForBuilds(1)
        model.tearDown()
        let observed = await probe.waitForCancellation(call: 0)
        #expect(observed, "tearDown must cancel the in-flight build task")
        if !observed { probe.open(call: 0) }

        await model.waitForPendingBuild()
        #expect(model.state == .idle)
        #expect(!model.isOverlayEnabled)
        #expect(!model.isPlaying)
        #expect(player.calls.last == .tearDown)
    }

    @Test func aCancelledResultNeverChangesState() async throws {
        // A current (not superseded) build returning .cancelled: the model stays where it was.
        let (model, _, probe) = make(.cancelled)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await probe.waitForBuilds(1)
        await model.waitForPendingBuild()
        #expect(model.state == .loading, ".cancelled must not become .ready(nil); got \(model.state)")
        #expect(!model.isOverlayEnabled)
        #expect(!model.canJumpToReps)
    }
}

// MARK: - NEW (review FAIL): the player's own play/pause status (interruptions, rate drift)

extension PlaybackModelTests {
    @Test func theModelRegistersAPlaybackStateHandlerAtInit() {
        let player = FakePlayer()
        _ = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
        #expect(player.playbackStateHandler != nil, "PlaybackModel must call setPlaybackStateHandler(_:) in init")
    }

    @Test func thePlayerPausingOnItsOwnStopsIsPlayingAndUpdatesCurrentTime() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        #expect(player.playbackStateHandler != nil)
        model.play()
        let before = player.calls
        player.now = CMTime(value: 2_400, timescale: 1_000)
        player.reportPlaybackState(isPlaying: false)  // e.g. an audio interruption
        #expect(!model.isPlaying, "the model must mirror an external pause")
        #expect(model.currentTime == 2.4, "currentTime from player.currentTime() at the external pause")
        #expect(player.calls == before, "mirroring issues no player calls; got \(player.calls)")
        model.play()
        #expect(model.isPlaying, "play works again after an interruption")
    }

    /// Decision: an external "playing" report is mirrored to `isPlaying = true` ONLY in `.ready`; it never
    /// issues player calls. In idle / loading / unavailable it is ignored.
    @Test func thePlayerReportingPlayingIsMirroredOnlyWhenReady() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        #expect(player.playbackStateHandler != nil)
        try #require(!model.isPlaying)
        let before = player.calls
        player.reportPlaybackState(isPlaying: true)
        #expect(model.isPlaying, "in .ready the model mirrors the player's status")
        #expect(player.calls == before, "mirroring must not call play/pause/seek; got \(player.calls)")
    }

    @Test func thePlayerReportingPlayingIsIgnoredWhenNotReady() async throws {
        // idle
        let (idle, idlePlayer, probe) = make()
        #expect(idlePlayer.playbackStateHandler != nil)
        idlePlayer.reportPlaybackState(isPlaying: true)
        #expect(!idle.isPlaying, "idle")
        // loading
        probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        idle.load(session: Fixtures.session(url: file))
        try #require(idle.state == .loading)
        idlePlayer.reportPlaybackState(isPlaying: true)
        #expect(!idle.isPlaying, "loading")
        probe.open(call: 0)
        await model_waitReady(idle)
        // unavailable
        let (gone, gonePlayer, _) = make()
        let missing = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
        defer { removeVideoFile(missing) }
        gone.load(session: Fixtures.session(url: missing))
        try #require(gone.state == .unavailable)
        gonePlayer.reportPlaybackState(isPlaying: true)
        #expect(!gone.isPlaying, "unavailable")
        #expect(!gonePlayer.calls.contains(.play))
    }

    private func model_waitReady(_ model: PlaybackModel) async {
        await waitForPlayback(model, "ready") { $0.isReady }
    }

    @Test func thePlaybackStateHandlerDoesNotRetainTheModel() {
        let player = FakePlayer()
        weak var weakModel: PlaybackModel?
        do {
            let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
            weakModel = model
            #expect(player.playbackStateHandler != nil, "registered at init")
        }
        #expect(weakModel == nil, "the handler must hold the model weakly")
        player.reportPlaybackState(isPlaying: false)  // must not crash after the model is gone
        player.reportPlaybackState(isPlaying: true)
    }
}

// MARK: - Review FAIL gap 1: scrubbing (beginScrubbing / endScrubbing)

extension PlaybackModelTests {
    @Test func beginScrubbingWhilePlayingPausesAndEndResumes() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        let before = player.calls.count
        model.beginScrubbing()
        #expect(!model.isPlaying, "begin while playing pauses")
        #expect(Array(player.calls.dropFirst(before)) == [.pause], "begin calls player.pause() once; got \(player.calls)")
        let mid = player.calls.count
        model.endScrubbing()
        #expect(model.isPlaying, "end resumes")
        #expect(Array(player.calls.dropFirst(mid)) == [.play], "end calls player.play() once; got \(player.calls)")
    }

    @Test func beginScrubbingWhilePausedThenEndDoesNotPlay() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let before = player.calls
        model.beginScrubbing()
        model.endScrubbing()
        #expect(!model.isPlaying)
        #expect(player.calls == before, "paused drag: no pause and no play; got \(player.calls)")
    }

    @Test func endScrubbingWithoutBeginDoesNothing() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let before = player.calls
        model.endScrubbing()
        #expect(!model.isPlaying)
        #expect(player.calls == before, "end without begin: no calls; got \(player.calls)")
        // Also after a completed drag: a stray second end must not resume.
        model.play()
        model.beginScrubbing()
        model.endScrubbing()
        model.pause()
        let paused = player.calls
        model.endScrubbing()
        #expect(!model.isPlaying, "a second end after a completed drag does nothing")
        #expect(player.calls == paused, "no play from a stray end; got \(player.calls)")
    }

    @Test func beginScrubbingWhenNotReadyDoesNothing() async throws {
        // idle
        let (idle, idlePlayer, probe) = make()
        idle.beginScrubbing()
        idle.endScrubbing()
        #expect(idlePlayer.calls.isEmpty, "idle: no calls; got \(idlePlayer.calls)")
        #expect(!idle.isPlaying)
        // loading
        probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        idle.load(session: Fixtures.session(url: file))
        try #require(idle.state == .loading)
        let loadingCalls = idlePlayer.calls
        idle.beginScrubbing()
        #expect(idlePlayer.calls == loadingCalls, "loading: begin makes no calls; got \(idlePlayer.calls)")
        probe.open(call: 0)
        await waitForPlayback(idle, "ready") { $0.isReady }
        idle.endScrubbing()
        #expect(!idle.isPlaying, "a begin while loading must not cause a resume once ready")
        #expect(!idlePlayer.calls.contains(.play))
        // unavailable
        let (gone, gonePlayer, _) = make()
        let missing = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
        defer { removeVideoFile(missing) }
        gone.load(session: Fixtures.session(url: missing))
        try #require(gone.state == .unavailable)
        let goneCalls = gonePlayer.calls
        gone.beginScrubbing()
        gone.endScrubbing()
        #expect(gonePlayer.calls == goneCalls, "unavailable: no calls; got \(gonePlayer.calls)")
    }

    @Test func aLoadDuringADragForgetsTheResume() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.beginScrubbing()
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready again") { $0.isReady }
        let before = player.calls
        model.endScrubbing()
        #expect(!model.isPlaying, "load forgets the drag: no resume")
        #expect(player.calls == before, "no play after load; got \(player.calls)")
    }

    @Test func aTearDownDuringADragForgetsTheResume() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.beginScrubbing()
        model.tearDown()
        // Become ready again so a wrongly remembered resume could actually reach player.play().
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready again") { $0.isReady }
        let before = player.calls
        model.endScrubbing()
        #expect(!model.isPlaying, "tearDown forgets the drag: no resume")
        #expect(player.calls == before, "no play after tearDown; got \(player.calls)")
    }

    /// NEW (bug): the second begin sees `isPlaying == false` (the first begin paused) and overwrites
    /// `resumeAfterScrub` with false, so the drag never resumes.
    @Test func beginScrubbingTwiceThenEndStillResumes() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.beginScrubbing()
        model.beginScrubbing()  // e.g. a second gesture-began callback
        let before = player.calls.count
        model.endScrubbing()
        #expect(model.isPlaying, "NEW: a repeated begin must keep the first begin's 'was playing'")
        #expect(Array(player.calls.dropFirst(before)) == [.play], "NEW: end must call player.play(); got \(player.calls)")
        let pauses = player.calls.filter { $0 == .pause }.count
        #expect(pauses == 1, "the second begin must not pause again; got \(player.calls)")
    }

    @Test func seeksDuringADragKeepCurrentTimeAtTheSeekTarget() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.beginScrubbing()
        model.seek(toPlayerTime: 0.5)
        #expect(model.currentTime == micros(0.5).seconds)
        model.seek(toPlayerTime: 0.75)
        let target = micros(0.75)
        #expect(model.currentTime == target.seconds, "the latest drag seek wins")
        #expect(player.seeks.last == FakePlayer.zeroToleranceSeek(target))
        #expect(!model.isPlaying, "seeking does not resume during the drag")
        // The player has not caught up yet and echoes the begin's pause: the target must survive.
        player.now = CMTime(value: 100, timescale: 1_000)
        player.reportPlaybackState(isPlaying: false)
        #expect(model.currentTime == target.seconds, "the pause echo must not overwrite the drag's seek target")
        model.endScrubbing()
        #expect(model.isPlaying)
        #expect(model.currentTime == target.seconds, "end resumes from the target; currentTime is not reset")
    }
}

// MARK: - Review FAIL gap 2: echo suppression of the model's own play/pause

extension PlaybackModelTests {
    @Test func thePauseEchoAfterAStepDoesNotOverwriteTheSeekTarget() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let t = timeline()
        player.now = try #require(t.seekTime(forFrameAt: 3))
        model.play()
        model.step(.next)
        let seekTarget = try #require(t.seekTime(forFrameAt: 4))
        try #require(player.seeks.last == FakePlayer.zeroToleranceSeek(seekTarget), "setup: step went to frame 4")
        let target = model.currentTime
        #expect(target == seekTarget.seconds)
        let before = player.calls
        player.now = CMTime(value: 2_000, timescale: 1_000)  // the player has not finished seeking yet
        player.reportPlaybackState(isPlaying: false)  // echo of step's own pause()
        #expect(model.currentTime == target, "the echo must not overwrite the step target; got \(model.currentTime)")
        #expect(!model.isPlaying)
        #expect(player.calls == before, "the echo makes no player calls; got \(player.calls)")
    }

    @Test func thePauseEchoAfterAJumpDoesNotOverwriteTheSeekTarget() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        model.jump(toRep: 1)
        let target = micros(rep1Bottom).seconds
        #expect(model.currentTime == target)
        let before = player.calls
        player.now = CMTime(value: 2_000, timescale: 1_000)
        player.reportPlaybackState(isPlaying: false)  // echo of jump's own pause()
        #expect(model.currentTime == target, "the echo must not overwrite the jump target; got \(model.currentTime)")
        #expect(!model.isPlaying)
        #expect(player.calls == before, "the echo makes no player calls; got \(player.calls)")
    }

    @Test func thePlayEchoChangesNothingAndMakesNoCalls() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.seek(toPlayerTime: 0.5)
        model.play()
        let time = model.currentTime
        let before = player.calls
        player.now = CMTime(value: 2_000, timescale: 1_000)
        player.reportPlaybackState(isPlaying: true)  // echo of the model's own play()
        #expect(model.isPlaying)
        #expect(model.currentTime == time, "a matching report leaves currentTime alone")
        #expect(player.calls == before, "the echo makes no player calls; got \(player.calls)")
    }
}

// MARK: - Review FAIL gap 4 (lead-approved d): an unplayable item must not sit as "playing"

extension PlaybackModelTests {
    @Test func theModelRegistersAnItemFailureHandlerAtInit() {
        let player = FakePlayer()
        _ = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
        #expect(player.itemFailureHandler != nil, "NEW: PlaybackModel must call setItemFailureHandler(_:) in init")
    }

    @Test func anItemFailureWhilePlayingMakesPlaybackUnavailable() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        let beforeFailure = player.calls
        player.reportItemFailed()
        #expect(Array(player.calls.dropFirst(beforeFailure.count)) == [.pause],
                "the failure pauses the player exactly once (an AVPlayer with a failed item stays at rate 1); got \(player.calls.dropFirst(beforeFailure.count))")
        #expect(!model.isPlaying, "a failed item is not playing")
        #expect(model.state == .unavailable, "NEW: a failed item makes playback unavailable; got \(model.state)")
        #expect(!model.isOverlayEnabled, "NEW: the overlay is off once the item failed")
        #expect(!model.canJumpToReps, "NEW: no rep jumps without a playable item")
        // A repeated failure report while already unavailable is ignored: no calls, nothing changes.
        let afterFailure = player.calls
        player.reportItemFailed()
        #expect(player.calls == afterFailure, "a second failure report makes no player calls; got \(player.calls)")
        #expect(model.state == .unavailable, "got \(model.state)")
        #expect(!model.isPlaying)
        #expect(!model.isOverlayEnabled)
        #expect(!model.canJumpToReps)
        let before = player.calls
        model.play()
        model.seek(toPlayerTime: 0.5)
        model.step(.next)
        model.jump(toRep: 1)
        #expect(!model.isPlaying, "NEW: play after the failure does nothing")
        #expect(player.calls == before, "NEW: no player calls after the failure; got \(player.calls)")
    }

    /// The model must not rely on the adapter's preceding "paused" report.
    @Test func anItemFailureAloneStopsPlaying() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        player.reportItemFailed(reportingPause: false)
        #expect(!model.isPlaying, "NEW: the failure itself sets isPlaying = false")
        #expect(model.state == .unavailable, "NEW: got \(model.state)")
    }

    @Test func anItemFailureWhileLoadingIsUnavailableAndTheLateBuildIsDiscarded() async throws {
        let (model, player, probe) = make()
        probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        try #require(model.state == .loading)
        player.reportItemFailed()
        #expect(model.state == .unavailable, "NEW: failure while loading; got \(model.state)")
        probe.open(call: 0)
        await model.waitForPendingBuild()
        #expect(model.state == .unavailable, "NEW: the late build result must not revive a failed item; got \(model.state)")
        #expect(!model.isOverlayEnabled)
    }

    @Test func anItemFailureWhileIdleIsIgnored() {
        let (model, player, _) = make()
        player.reportItemFailed()
        #expect(model.state == .idle, "no item, nothing to fail (a stale report after tearDown)")
        #expect(player.calls.isEmpty, "got \(player.calls)")
    }

    @Test func anItemFailureAfterTearDownIsIgnored() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.tearDown()
        let before = player.calls
        player.reportItemFailed()
        #expect(model.state == .idle)
        #expect(player.calls == before)
    }

    @Test func theNextLoadAfterAnItemFailureWorks() async throws {
        let (model, player, file) = try await makeReady()
        defer { removeVideoFile(file) }
        player.reportItemFailed()
        model.load(session: Fixtures.session(url: file))
        let ok = await waitForPlayback(model, "ready after the failure") { $0.isReady }
        #expect(ok)
        model.play()
        #expect(model.isPlaying)
    }

    @Test func theItemFailureHandlerDoesNotRetainTheModel() {
        let player = FakePlayer()
        weak var weakModel: PlaybackModel?
        do {
            let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
            weakModel = model
        }
        #expect(weakModel == nil, "the failure handler must hold the model weakly")
        player.reportItemFailed()  // must not crash after the model is gone
    }
}

// MARK: - AnalysisViewModel owns the PlaybackModel

@MainActor
@Suite("AnalysisViewModel playback", .timeLimit(.minutes(1)))
struct AnalysisViewModelPlaybackTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")

    struct Rig {
        let vm: AnalysisViewModel
        let analyzer: FakeAnalyzer
        let importer: OrderRecordingImporter
        let player: FakePlayer
        let probe: BuildProbe
        let recorder: OrderRecorder
        let playback: PlaybackModel
    }

    func make(_ build: OverlayBuildResult = .ready(timeline())) -> Rig {
        let recorder = OrderRecorder()
        let analyzer = FakeAnalyzer()
        let importer = OrderRecordingImporter(recorder: recorder)
        let player = FakePlayer(recorder: recorder)
        let probe = BuildProbe(build)
        let playback = PlaybackModel(player: player, buildTimeline: probe.closure)
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer, playback: playback)
        return Rig(vm: vm, analyzer: analyzer, importer: importer, player: player, probe: probe, recorder: recorder, playback: playback)
    }

    /// Import -> results with a session for `file`; waits for results and for playback to settle.
    func reachResults(_ rig: Rig, file: URL, call: Int = 0) async -> AnalysisSession {
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(call + 1)
        let session = Fixtures.session(url: file)
        rig.analyzer.complete(session, call: call)
        await waitForPhase(rig.vm, "results") { $0.session != nil }
        return session
    }

    @Test func theViewModelExposesTheInjectedPlaybackModel() {
        let rig = make()
        #expect(rig.vm.playback === rig.playback)
        #expect(rig.playback.state == .idle)
    }

    @Test func resultsLoadThePlayback() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let session = await reachResults(rig, file: file)
        await waitForPlayback(rig.playback, "ready") { $0.isReady }
        #expect(rig.playback.state == .ready(timeline()))
        #expect(rig.player.loads == [file])
        #expect(rig.probe.sessions == [session])
        #expect(rig.vm.phase == .results(session))
    }

    @Test func aMissingWorkingCopyMakesPlaybackUnavailableAndLeavesTheResults() async throws {
        let rig = make()
        let gone = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
        defer { removeVideoFile(gone) }
        let session = await reachResults(rig, file: gone)
        await waitForPlayback(rig.playback, "unavailable") { $0 == .unavailable }
        #expect(rig.vm.phase == .results(session), "results stay when the video is unavailable")
        #expect(rig.player.loads.isEmpty)
    }

    /// The working copy deleted by the model is FakeImporter's clip N (not the analyzer's session URL).
    func expectTearDownBeforeDiscard(_ rig: Rig, clip n: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        let discard = "importer.discard:clip-\(n).mov"
        let entries = rig.recorder.entries
        guard let d = entries.firstIndex(of: discard) else {
            Issue.record("expected \(discard) in \(entries)", sourceLocation: sourceLocation); return
        }
        guard let td = entries[..<d].lastIndex(of: "player.tearDown") else {
            Issue.record("player.tearDown must come BEFORE \(discard); got \(entries)", sourceLocation: sourceLocation); return
        }
        // The teardown that guards this deletion is the one right before it (no load in between).
        #expect(!entries[td..<d].contains("player.load"), "got \(entries)", sourceLocation: sourceLocation)
    }

    @Test func resetTearsThePlayerDownBeforeDiscardingTheClip() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        _ = await reachResults(rig, file: file)
        await waitForPlayback(rig.playback, "ready") { $0.isReady }
        rig.playback.play()

        rig.vm.reset()
        #expect(rig.vm.phase == .idle)
        expectTearDownBeforeDiscard(rig, clip: 1)
        #expect(rig.playback.state == .idle)
        #expect(!rig.playback.isPlaying)
    }

    @Test func aNewImportTearsThePlayerDownBeforeDiscardingTheClip() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        _ = await reachResults(rig, file: file)
        await waitForPlayback(rig.playback, "ready") { $0.isReady }

        rig.vm.importVideo(from: picked)
        expectTearDownBeforeDiscard(rig, clip: 1)
        #expect(rig.playback.state == .idle)

        await rig.analyzer.waitForCalls(2)
        rig.analyzer.fail(CancellationError(), call: 1)
        await rig.vm.waitForInFlightWork()
    }

    @Test func aFailureTearsThePlayerDownBeforeDiscardingTheClip() async {
        let rig = make()
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        await waitForPhase(rig.vm, "failed") { $0.failure != nil }
        expectTearDownBeforeDiscard(rig, clip: 1)
        #expect(rig.playback.state == .idle)
        #expect(rig.probe.callCount == 0)
    }

    @Test func aBuildFinishingAfterResetIsDiscarded() async throws {
        let rig = make()
        rig.probe.gate(call: 0)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        _ = await reachResults(rig, file: file)
        await rig.probe.waitForBuilds(1)
        #expect(rig.playback.state == .loading)
        rig.vm.reset()
        rig.probe.open(call: 0)
        await rig.playback.waitForPendingBuild()
        #expect(rig.playback.state == .idle)
        expectTearDownBeforeDiscard(rig, clip: 1)
    }

    @Test func thePublicInitializerStillWorksWithADefaultPlayer() {
        let vm = AnalysisViewModel(analyzer: FakeAnalyzer(), importer: FakeImporter())
        #expect(vm.playback.state == .idle)
        #expect(vm.phase == .idle)
    }
}
