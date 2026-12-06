import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P5: `PlaybackModel.replaceSession(_:)` (same clip, another person).
//
// CONTRACT
//  * Keeps the player item: NO `player.load`, NO `player.tearDown`, NO `player.play`.
//  * Rebuilds the overlay timeline for the new session with the injected builder, OFF the main actor, and ends in
//    `.ready(t)` with the overlay on when `t` has a detection, else `.ready(nil)` with the overlay off (the same
//    rule as `load`).
//  * Supersedes any build still in flight (from `load` or an earlier `replaceSession`); its late result is
//    discarded. A build finishing after `tearDown()` is discarded too.
//  * Replacing while playing pauses exactly once; never plays. A no-op (no player call, no build) in `.idle` and
//    `.unavailable`.
//  * The asset duration belongs to the player item: a known one survives; a lookup still running is still applied.
// FAILING FIRST: the stub does nothing.

private func replaceTimeline(offset: TimeInterval, detection: Bool = true, markers: Int = 1) -> OverlayTimeline {
    OverlayTimeline(
        frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: detection) },
        markers: (0..<markers).map {
            RepMarker(repNumber: $0 + 1, bottomTime: 1 + Double($0), startTime: nil, endTime: nil, kind: .depthMet)
        },
        timeOffset: offset)
}

@MainActor
@Suite("PlaybackModel.replaceSession", .timeLimit(.minutes(1)))
struct PlaybackReplaceSessionTests {
    let first = replaceTimeline(offset: 0.25)
    let second = replaceTimeline(offset: 0.5, markers: 2)

    /// A model that loaded `Fixtures.session(url: file)` and is `.ready(first)`. Build call 1 returns `second`.
    func makeReady(
        secondBuild: OverlayBuildResult? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (PlaybackModel, FakePlayer, BuildProbe, URL) {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first), results: [1: secondBuild ?? .ready(second)])
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        model.load(session: Fixtures.session(url: file))
        let ok = await waitForPlayback(model, "ready", sourceLocation: sourceLocation) { $0.isReady }
        if !ok { removeVideoFile(file) }
        try #require(ok, "setup: model never became ready", sourceLocation: sourceLocation)
        try #require(model.state == .ready(first), sourceLocation: sourceLocation)
        return (model, player, probe, file)
    }

    /// The same clip, analysed for another person.
    func otherPerson(_ file: URL) -> AnalysisSession {
        Fixtures.session(
            url: file, analysis: AnalysisResult(reps: [Fixtures.rep(.fail), Fixtures.rep(bottom: 3)]), choice: .track(1))
    }

    @Test func keepsThePlayerItemAndRebuildsTheTimelineOffTheMainActor() async throws {
        let (model, player, probe, file) = try await makeReady()
        defer { removeVideoFile(file) }
        let before = player.calls
        let session = otherPerson(file)

        model.replaceSession(session)
        let ok = await waitForPlayback(model, "ready with the new timeline") { $0 == .ready(second) }
        #expect(ok, "got \(model.state)")
        let added = Array(player.calls.dropFirst(before.count))
        #expect(!added.contains { if case .load = $0 { true } else { false } }, "no player.load; got \(added)")
        #expect(!added.contains(.tearDown), "the item is kept; got \(added)")
        #expect(!added.contains(.play), "replacing never autoplays; got \(added)")
        #expect(player.loads == [file], "exactly one item for the clip")
        #expect(probe.callCount == 2)
        #expect(probe.sessions.last == session, "the timeline is rebuilt for the NEW session")
        #expect(probe.onMainThread == [false, false], "the rebuild runs off the main actor")
        #expect(model.isOverlayEnabled)
        #expect(model.canJumpToReps)
        #expect(!model.isPlaying)
    }

    @Test func aNewTimelineWithoutDetectionsIsPlainVideo() async throws {
        let (model, player, _, file) = try await makeReady(secondBuild: .ready(replaceTimeline(offset: 0.25, detection: false)))
        defer { removeVideoFile(file) }
        model.replaceSession(otherPerson(file))
        let ok = await waitForPlayback(model, "plain video") { $0 == .ready(nil) }
        #expect(ok, "got \(model.state)")
        #expect(!model.isOverlayEnabled)
        #expect(!model.canJumpToReps)
        #expect(player.loads == [file])
    }

    @Test func aMismatchedRebuildIsPlainVideo() async throws {
        let (model, _, _, file) = try await makeReady(secondBuild: .mismatch)
        defer { removeVideoFile(file) }
        model.replaceSession(otherPerson(file))
        let ok = await waitForPlayback(model, "plain video") { $0 == .ready(nil) }
        #expect(ok, "got \(model.state)")
        #expect(!model.isOverlayEnabled)
    }

    @Test func replacingWhilePlayingPausesOnceAndStaysPaused() async throws {
        let (model, player, probe, file) = try await makeReady()
        defer { removeVideoFile(file) }
        model.play()
        try #require(model.isPlaying)
        let before = player.calls
        model.replaceSession(otherPerson(file))
        #expect(!model.isPlaying, "replacing while playing pauses at once")
        #expect(Array(player.calls.dropFirst(before.count)) == [.pause],
                "exactly one pause, nothing else; got \(player.calls.dropFirst(before.count))")
        await probe.waitForBuilds(2)
        let ok = await waitForPlayback(model, "ready with the new timeline") { $0 == .ready(second) }
        #expect(ok, "got \(model.state)")
        await model.waitForPendingBuild()
        let added = Array(player.calls.dropFirst(before.count))
        #expect(!model.isPlaying, "still paused after the rebuild")
        #expect(added == [.pause], "one pause, no play, after the rebuild too; got \(added)")
    }

    // MARK: Duration (same item: the asset duration belongs to the load, not to the session)

    @Test func aKnownAssetDurationSurvivesReplaceSession() async throws {
        let player = FakePlayer()
        player.durations = [0: 7.5]
        let probe = BuildProbe(.ready(first), results: [1: .ready(second)])
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0.isReady }
        let known = await waitForPlaybackValue(model, "asset duration", read: \.duration) { $0 == 7.5 }
        try #require(known, "setup: the asset duration is known")

        model.replaceSession(otherPerson(file))
        #expect(model.duration == 7.5, "same item: the asset duration stays; got \(String(describing: model.duration))")
        await waitForPlayback(model, "ready with the new timeline") { $0 == .ready(second) }
        #expect(model.duration == 7.5, "got \(String(describing: model.duration))")
        #expect(player.durationCallCount == 1, "no new itemDuration() lookup for the same item")
    }

    @Test func anAssetDurationArrivingAfterReplaceSessionIsStillApplied() async throws {
        let player = FakePlayer()
        player.durations = [0: 7.5]
        player.gateDuration(call: 0)
        let probe = BuildProbe(.ready(first), results: [1: .ready(second)])
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0.isReady }
        await player.waitForDurationCalls(1)

        model.replaceSession(otherPerson(file))
        player.openDuration(call: 0)
        await player.waitForDurationReturn(call: 0)
        let ok = await waitForPlaybackValue(model, "asset duration after replace", read: \.duration) { $0 == 7.5 }
        #expect(ok, "the item's duration lookup is not superseded by replaceSession; got \(String(describing: model.duration))")
        await model.waitForPendingBuild()
        #expect(model.duration == 7.5)
    }

    // MARK: No-ops

    @Test func replaceSessionWhileIdleIsANoOp() async {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first))
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        model.replaceSession(Fixtures.session())
        #expect(model.state == .idle)
        await model.waitForPendingBuild()
        #expect(model.state == .idle)
        #expect(player.calls.isEmpty, "got \(player.calls)")
        #expect(probe.callCount == 0)
    }

    @Test func replaceSessionWhileUnavailableIsANoOp() async throws {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first))
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let gone = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
        defer { removeVideoFile(gone) }
        model.load(session: Fixtures.session(url: gone))
        try #require(model.state == .unavailable, "setup: missing file")
        let before = player.calls
        model.replaceSession(Fixtures.session(url: gone, choice: .track(1)))
        await model.waitForPendingBuild()
        #expect(model.state == .unavailable)
        #expect(player.calls == before, "got \(player.calls.dropFirst(before.count))")
        #expect(probe.callCount == 0)
        #expect(!model.isOverlayEnabled)
    }

    @Test func supersedesTheLoadBuildStillInFlight() async throws {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first), results: [1: .ready(second)])
        probe.gate(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await probe.waitForBuilds(1)

        model.replaceSession(otherPerson(file))
        let ok = await waitForPlayback(model, "ready with the new timeline") { $0 == .ready(second) }
        #expect(ok, "got \(model.state)")
        probe.open(call: 0)
        await model.waitForPendingBuild()
        #expect(model.state == .ready(second), "the superseded load build must be discarded; got \(model.state)")
        #expect(player.loads == [file])
    }

    @Test func aSecondReplaceSupersedesTheFirst() async throws {
        let third = replaceTimeline(offset: 0.75, markers: 3)
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first), results: [1: .ready(second), 2: .ready(third)])
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0 == .ready(first) }

        probe.gate(call: 1)
        model.replaceSession(otherPerson(file))
        await probe.waitForBuilds(2)
        model.replaceSession(Fixtures.session(url: file, choice: .track(2)))
        let ok = await waitForPlayback(model, "ready with the third timeline") { $0 == .ready(third) }
        #expect(ok, "got \(model.state)")
        probe.open(call: 1)
        await model.waitForPendingBuild()
        #expect(model.state == .ready(third), "the first replace's late build must be discarded; got \(model.state)")
    }

    @Test func aRebuildFinishingAfterTearDownIsDiscarded() async throws {
        let (model, _, probe, file) = try await makeReady()
        defer { removeVideoFile(file) }
        probe.gate(call: 1)
        model.replaceSession(otherPerson(file))
        await probe.waitForBuilds(2)
        model.tearDown()
        probe.open(call: 1)
        await model.waitForPendingBuild()
        #expect(model.state == .idle, "got \(model.state)")
        #expect(!model.isOverlayEnabled)
    }
}
