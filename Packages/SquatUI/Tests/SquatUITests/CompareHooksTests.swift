import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import SquatUI

// Compare, task E3 (C05, C14): the additive player and `PlaybackModel` hooks.

/// What a `PlaybackModel`'s callbacks reported, in order.
@MainActor
private final class HookLog {
    var ticks: [TimeInterval] = []
    var ends = 0
    var system: [Bool] = []
    var states: [PlaybackModel.State] = []

    func attach(to model: PlaybackModel) {
        model.onTimeUpdate = { [unowned model, unowned self] in ticks.append(model.currentTime) }
        model.onPlayedToEnd = { [unowned self] in ends += 1 }
        model.onSystemPlaybackChange = { [unowned self] in system.append($0) }
        model.onStateChange = { [unowned model, unowned self] in states.append(model.state) }
    }
}

/// A model in `.ready(timeline)` on a `FakePlayer`, with the callbacks attached after loading.
@MainActor
private struct HookRig {
    let model: PlaybackModel
    let player = FakePlayer()
    let log = HookLog()
    let file: URL

    init(echo: Bool = true) async throws {
        player.echoesSynchronously = echo
        model = PlaybackModel(player: player, buildTimeline: { _ in .ready(PlaybackScenarios.timeline()) })
        file = try makeVideoFile()
        model.load(session: Fixtures.session(url: file))
        try #require(await waitForPlayback(model, "ready") { $0.isReady })
        log.attach(to: model)
    }
}

/// A `PlayerControlling` that relies on every default.
@MainActor
private final class MinimalPlayer: PlayerControlling {
    var plays = 0
    var pauses = 0
    func load(url: URL) {}
    func tearDown() {}
    func play() { plays += 1 }
    func pause() { pauses += 1 }
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {}
    func currentTime() -> CMTime { .zero }
}

private let hostTime = CMTime(value: 123_456, timescale: 1000)
private let hostCall = FakePlayer.Call.playAtHostTime(value: 123_456, timescale: 1000)

private func seconds(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

@MainActor
@Suite("Compare playback hooks", .timeLimit(.minutes(1)))
struct CompareHooksTests {
    // MARK: Forwarding

    @Test func thePlayerDefaultForPlayAtHostTimeIsPlay() {
        let player = MinimalPlayer()
        let controlling: any PlayerControlling = player
        controlling.play(atHostTime: hostTime)
        #expect(player.plays == 1)
        controlling.setMuted(true)  // default: ignored
        #expect(player.plays == 1 && player.pauses == 0)
    }

    @Test func setMutedForwardsInEveryState() async throws {
        let idlePlayer = FakePlayer()
        let idle = PlaybackModel(player: idlePlayer, buildTimeline: { _ in .mismatch })
        idle.setMuted(true)
        #expect(idlePlayer.calls == [.setMuted(true)], "muting before a load must reach the player")

        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        let before = rig.player.calls.count
        rig.model.setMuted(true)
        rig.model.setMuted(false)
        #expect(Array(rig.player.calls.dropFirst(before)) == [.setMuted(true), .setMuted(false)])
        #expect(!rig.model.isPlaying)
    }

    @Test func playAtHostTimeForwardsAndIsPlayingWhenReady() async throws {
        for echo in [true, false] {
            let rig = try await HookRig(echo: echo)
            defer { removeVideoFile(rig.file) }
            let before = rig.player.calls.count
            rig.model.play(atHostTime: hostTime)
            #expect(Array(rig.player.calls.dropFirst(before)) == [hostCall], "one synchronized play, no plain play")
            #expect(rig.model.isPlaying, "echo \(echo)")
        }
    }

    @Test func playAtHostTimeDoesNothingUnlessReady() async throws {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(PlaybackScenarios.timeline()))
        probe.gate(call: 0)
        probe.gate(call: 1)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }

        func expectNoOp(_ state: String) {
            let before = player.calls
            model.play(atHostTime: hostTime)
            #expect(player.calls == before, "\(state): no player call")
            #expect(!model.isPlaying, "\(state)")
        }

        expectNoOp("idle")
        model.load(session: Fixtures.session(url: file))
        expectNoOp("loading")
        probe.open(call: 0)
        await model.waitForPendingBuild()
        model.replaceSession(Fixtures.session(url: file))
        try #require(model.state == .rebuilding)
        expectNoOp("rebuilding")
        probe.open(call: 1)
        await model.waitForPendingBuild()
        model.play(atHostTime: hostTime)
        #expect(player.calls.last == hostCall, "ready again")
        model.tearDown()
        model.load(session: Fixtures.session(url: URL(fileURLWithPath: "/fake/gone.mov")))
        try #require(model.state == .unavailable)
        expectNoOp("unavailable")
    }

    // MARK: onTimeUpdate

    @Test func everyPeriodicTickReportsAfterCurrentTimeIsUpdated() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        rig.player.firePeriodic(seconds(1.5))
        rig.player.firePeriodic(seconds(2.5))
        #expect(rig.log.ticks == [1.5, 2.5])
    }

    @Test func onlyPeriodicTicksReportATimeUpdate() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        rig.model.play()
        rig.model.pause()
        rig.model.seek(toPlayerTime: 2)
        rig.model.step(.next)
        rig.model.jump(toRep: 2)
        rig.player.finishPlaying()
        rig.player.reportPlaybackState(isPlaying: true)
        rig.player.reportPlaybackState(isPlaying: false)
        #expect(rig.log.ticks.isEmpty)
        rig.player.firePeriodic(seconds(3))
        #expect(rig.log.ticks == [3])
    }

    // MARK: onPlayedToEnd

    @Test func playingToTheEndReportsOnceAfterTheModelHasStopped() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        var atCallback: (playing: Bool, time: TimeInterval)?
        var ends = 0
        rig.model.onPlayedToEnd = { [unowned model = rig.model] in
            ends += 1
            atCallback = (model.isPlaying, model.currentTime)
        }
        rig.model.play()
        rig.model.pause()
        #expect(ends == 0, "a pause is not the end")
        rig.model.play()
        rig.player.now = seconds(10)
        rig.player.finishPlaying()
        #expect(ends == 1)
        #expect(atCallback?.playing == false)
        #expect(atCallback?.time == 10)
    }

    // MARK: onSystemPlaybackChange

    @Test func aPauseOrPlayTheModelDidNotAskForIsReported() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        rig.model.play()
        rig.player.reportPlaybackState(isPlaying: false)
        #expect(rig.log.system == [false])
        #expect(!rig.model.isPlaying)
        rig.player.reportPlaybackState(isPlaying: false)
        #expect(rig.log.system == [false], "no change, no report")
        rig.player.reportPlaybackState(isPlaying: true)
        #expect(rig.log.system == [false, true])
        #expect(rig.model.isPlaying)
    }

    @Test func theModelsOwnCallsAreNeverReportedAsSystemChanges() async throws {
        let rig = try await HookRig(echo: true)
        defer { removeVideoFile(rig.file) }
        let model = rig.model
        model.play()
        model.pause()
        model.play(atHostTime: hostTime)
        model.pause()
        model.play()
        model.jump(toRep: 2)  // pauses
        model.play()
        model.step(.next)  // pauses
        model.play()
        model.beginScrubbing()  // pauses
        model.seek(toPlayerTime: 1)
        model.endScrubbing()  // plays
        model.replaceSession(Fixtures.session(url: rig.file))  // pauses
        await model.waitForPendingBuild()
        model.play()
        model.tearDown()  // pauses
        #expect(rig.log.system.isEmpty, "got \(rig.log.system)")

        // The guard is not sticky: a real system change afterwards is still reported.
        model.load(session: Fixtures.session(url: rig.file))
        try #require(await waitForPlayback(model, "ready") { $0.isReady })
        model.play()
        rig.player.reportPlaybackState(isPlaying: false)
        #expect(rig.log.system == [false])
    }

    @Test func theModelsPauseOnItemFailureIsNotASystemChange() async throws {
        let rig = try await HookRig(echo: true)
        defer { removeVideoFile(rig.file) }
        rig.model.play()
        rig.player.reportItemFailed(reportingPause: false)  // only the model's own pause() echoes
        try #require(rig.model.state == .unavailable)
        #expect(rig.log.system.isEmpty, "got \(rig.log.system)")
    }

    @Test func anIgnoredPlayingReportIsNotReported() async throws {
        let player = FakePlayer()
        let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
        let log = HookLog()
        log.attach(to: model)
        player.reportPlaybackState(isPlaying: true)  // idle: the model ignores it
        #expect(log.system.isEmpty)
        #expect(!model.isPlaying)
    }

    // MARK: onStateChange

    @Test func everyStateChangeIsReportedAfterItHappens() async throws {
        let player = FakePlayer()
        let model = PlaybackModel(player: player, buildTimeline: { _ in .mismatch })
        let log = HookLog()
        log.attach(to: model)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }

        model.load(session: Fixtures.session(url: file))
        #expect(log.states == [.loading])
        await model.waitForPendingBuild()
        #expect(log.states == [.loading, .ready(nil)])
        model.replaceSession(Fixtures.session(url: file))
        await model.waitForPendingBuild()
        #expect(log.states == [.loading, .ready(nil), .rebuilding, .ready(nil)])
        player.reportItemFailed()
        #expect(log.states.last == .unavailable)
        #expect(log.states.count == 5)
        model.tearDown()
        #expect(log.states.last == .idle)
        #expect(log.states.count == 6)
        model.tearDown()
        #expect(log.states.count == 6, "idle to idle is not a change")
        model.load(session: Fixtures.session(url: URL(fileURLWithPath: "/fake/gone.mov")))
        #expect(log.states.count == 7 && log.states.last == .unavailable, "a missing file")
    }

    @Test func playingAndSeekingAreNotStateChanges() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        rig.model.play()
        rig.model.seek(toPlayerTime: 2)
        rig.model.toggleOverlay()
        rig.model.pause()
        rig.player.firePeriodic(seconds(1))
        #expect(rig.log.states.isEmpty)
        rig.model.tearDown()
        #expect(rig.log.states == [.idle], "the callback is live")
    }

    // MARK: tearDown keeps the callbacks

    @Test func callbacksSurviveTearDown() async throws {
        let rig = try await HookRig()
        defer { removeVideoFile(rig.file) }
        rig.model.tearDown()
        rig.model.load(session: Fixtures.session(url: rig.file))
        try #require(await waitForPlayback(rig.model, "ready") { $0.isReady })
        rig.player.firePeriodic(seconds(1))
        rig.model.play()
        rig.player.reportPlaybackState(isPlaying: false)
        rig.player.finishPlaying()
        #expect(rig.log.ticks == [1])
        #expect(rig.log.system == [false])
        #expect(rig.log.ends == 1)
        #expect(rig.log.states.count == 3, "idle, loading, ready; got \(rig.log.states)")
    }
}

// MARK: - AVPlayerAdapter (real AVPlayer, tiny generated clips)

@MainActor
@Suite("Compare AVPlayerAdapter", .serialized, .timeLimit(.minutes(1)))
struct CompareAdapterTests {
    /// 30 frames at 30 fps: a 1 s clip.
    private func clip() async throws -> URL {
        let palette = TrimTestSupport.palette
        return try await ColorClipWriter.solid(colors: (0..<30).map { palette[$0 % palette.count] }, fps: 30)
    }

    private func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    private func soon(_ delay: Double) -> CMTime { CMTimeAdd(now(), seconds(delay)) }

    private func eventually(_ timeout: Duration = .seconds(8), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A loaded adapter whose item is ready to play.
    private func loaded(_ url: URL) async throws -> AVPlayerAdapter {
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)
        try #require(await eventually { adapter.player.currentItem?.status == .readyToPlay })
        return adapter
    }

    @Test func muteReachesThePlayerAndSurvivesItemReplacement() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        #expect(!adapter.player.isMuted)
        adapter.setMuted(true)
        #expect(adapter.player.isMuted)
        adapter.load(url: url)
        #expect(adapter.player.isMuted)
        adapter.tearDown()
        adapter.load(url: url)
        #expect(adapter.player.isMuted)
        adapter.setMuted(false)
        #expect(!adapter.player.isMuted)
        adapter.tearDown()
    }

    @Test func playAtHostTimeStartsAtThatHostTimeAndNotBefore() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = try await loaded(url)
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "the default for single-video playback")
        adapter.play(atHostTime: soon(3))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling, "setRate(_:time:atHostTime:) requires false")
        #expect(adapter.player.rate == 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(adapter.currentTime().seconds < 0.1, "must not start before the host time")
        #expect(await eventually { adapter.currentTime().seconds > 0.2 }, "must start at the host time")
        adapter.tearDown()
    }

    @Test func pauseAndPlayRestoreTheWaitingFlag() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = try await loaded(url)
        adapter.play(atHostTime: soon(0.05))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.pause()
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "pause()")
        #expect(adapter.player.rate == 0)
        adapter.play(atHostTime: soon(0.05))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.play()
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "play()")
        #expect(adapter.player.rate == 1)
        adapter.tearDown()
    }

    /// (Engineer addition) `AVPlayer.play()` alone does not bring a scheduled start forward: the rate is already 1.
    @Test func aPlainPlayReplacesAStartScheduledForLater() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = try await loaded(url)
        adapter.play(atHostTime: soon(30))
        adapter.play()
        #expect(await eventually { adapter.currentTime().seconds > 0.2 }, "starts now, not at the old host time")
        adapter.tearDown()
    }

    /// (Engineer addition) The compare transport seeks both sides and starts them at once: a seek still in flight
    /// keeps its target, whether or not the item is ready yet.
    @Test(arguments: [true, false])
    func aSynchronizedPlayRightAfterASeekStartsAtTheSeekTarget(waitsForReady: Bool) async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)
        if waitsForReady { try #require(await eventually { adapter.player.currentItem?.status == .readyToPlay }) }
        adapter.seek(to: seconds(0.5), toleranceBefore: .zero, toleranceAfter: .zero)
        adapter.play(atHostTime: soon(2))
        try #require(await eventually(.seconds(1)) { adapter.player.rate == 1 })
        #expect(await eventually(.seconds(1)) { abs(adapter.currentTime().seconds - 0.5) < 0.02 },
                "holds the seek target until the host time; got \(adapter.currentTime().seconds)")
        #expect(await eventually { adapter.currentTime().seconds > 0.6 }, "then plays on from it")
        adapter.tearDown()
    }

    @Test func itemReplacementRestoresTheWaitingFlag() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = try await loaded(url)

        adapter.play(atHostTime: soon(0.05))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.load(url: url)
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "load(url:)")

        adapter.play(atHostTime: soon(0.05))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.load(url: url, segments: [0.1..<0.6], startingAt: .zero)
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "load(url:segments:startingAt:)")

        try #require(await eventually { adapter.player.currentItem?.asset is AVComposition })
        adapter.play(atHostTime: soon(0.05))
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.tearDown()
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling, "tearDown()")
    }

    /// `setRate(_:time:atHostTime:)` raises an (uncatchable) NSException until the AVPlayer is `.readyToPlay`,
    /// so a synchronized play straight after a load must wait for readiness, not call it at once.
    @Test func playAtHostTimeStraightAfterALoadDoesNotCrashAndStillPlays() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)
        adapter.play(atHostTime: soon(0.05))
        #expect(await eventually { adapter.currentTime().seconds > 0.2 }, "rate \(adapter.player.rate)")
        adapter.pause()
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling)
        adapter.tearDown()
    }

    /// A synchronized play still waiting for readiness is cancelled by `pause()` and by `tearDown()`.
    @Test func aSynchronizedPlayBeforeReadinessCanBeCancelled() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let paused = AVPlayerAdapter()
        paused.load(url: url)
        paused.play(atHostTime: soon(0.05))
        paused.pause()
        let torn = AVPlayerAdapter()
        torn.load(url: url)
        torn.play(atHostTime: soon(0.05))
        torn.tearDown()
        try await Task.sleep(for: .seconds(1))
        #expect(paused.player.rate == 0, "paused before it started")
        #expect(paused.currentTime().seconds < 0.1)
        #expect(paused.player.automaticallyWaitsToMinimizeStalling)
        #expect(torn.player.rate == 0 && torn.player.currentItem == nil)
        #expect(torn.player.automaticallyWaitsToMinimizeStalling)
        paused.tearDown()
    }

    @Test func playAtHostTimeWithoutAnItemDoesNotStart() {
        let adapter = AVPlayerAdapter()
        adapter.play(atHostTime: soon(0.05))
        #expect(adapter.player.rate == 0)
        #expect(adapter.player.automaticallyWaitsToMinimizeStalling)
    }

    @Test func playAtHostTimeAfterTheEndStartsAgainFromZero() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = try await loaded(url)
        var ends = 0
        adapter.setPlaybackEndHandler { ends += 1 }
        adapter.play()
        try #require(await eventually { ends == 1 }, "setup: the clip must reach its end")
        adapter.play(atHostTime: soon(0.5))
        #expect(await eventually { adapter.currentTime().seconds < 0.1 }, "seeks to zero first")
        #expect(await eventually { ends == 2 }, "and plays the clip again; ends \(ends)")
        adapter.tearDown()
    }

    @Test func aSynchronizedPlayDuringACompositionBuildIsHonoured() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: [0.1..<0.9], startingAt: .zero)
        adapter.play(atHostTime: soon(4))
        try #require(await eventually { adapter.player.currentItem?.asset is AVComposition })
        #expect(await eventually(.seconds(2)) { adapter.player.rate == 1 },
                "a synchronized play during the build starts the composition item")
        #expect(!adapter.player.automaticallyWaitsToMinimizeStalling)
        try await Task.sleep(for: .milliseconds(300))
        #expect(adapter.currentTime().seconds < 0.1, "the host time is remembered, not dropped")
        #expect(await eventually(.seconds(10)) { adapter.currentTime().seconds > 0.2 })
        adapter.tearDown()
    }

    @Test func aLaterPauseOrPlainPlayDuringTheBuildReplacesTheSynchronizedPlay() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }

        let paused = AVPlayerAdapter()
        paused.load(url: url, segments: [0.1..<0.9], startingAt: .zero)
        paused.play(atHostTime: soon(3))
        paused.pause()
        try #require(await eventually { paused.player.currentItem?.asset is AVComposition })
        #expect(paused.player.rate == 0)
        #expect(paused.player.automaticallyWaitsToMinimizeStalling)
        paused.tearDown()

        let plain = AVPlayerAdapter()
        plain.load(url: url, segments: [0.1..<0.9], startingAt: .zero)
        plain.play(atHostTime: soon(30))
        plain.play()
        try #require(await eventually { plain.player.currentItem?.asset is AVComposition })
        #expect(plain.player.rate == 1)
        #expect(plain.player.automaticallyWaitsToMinimizeStalling)
        #expect(await eventually { plain.currentTime().seconds > 0.2 }, "starts now, not at the old host time")
        plain.tearDown()
    }
}
