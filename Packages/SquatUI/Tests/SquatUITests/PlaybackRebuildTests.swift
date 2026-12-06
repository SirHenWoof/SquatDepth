import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P9: playback while `replaceSession` rebuilds the overlay (same clip, another person).
//
// CONTRACT
//  * After `replaceSession` from `.ready`, until the new build lands: `isRebuildingOverlay == true`, the state is
//    not `.ready` (no timeline, no `canJumpToReps`), overlay off, `canSeek == false`. `seek`, `beginScrubbing`,
//    `jump` and `step` make no player call and leave `currentTime` alone.
//  * PlaybackSection meanwhile: `content == .video(showsOverlay: false)` (the video stays visible, NOT the
//    "Loading video" spinner), no overlay presentation, no legend, controls shown, `canSeek == false` (scrubber
//    disabled through `PlaybackControls(canSeek:)`).
//  * When the build lands (any result) or the rebuild is ended (`tearDown`, item failure):
//    `isRebuildingOverlay == false`; in `.ready` `canSeek == true`.
//  * A first `load` is NOT a rebuild: `isRebuildingOverlay == false`, the section shows `.loading`.
//  * `canSeek` is true only in `.ready` (with or without a timeline); false in idle / loading / unavailable.
//  * `PlaybackControls.isScrubberEnabled == canSeek && duration usable (> 0, finite)`.
//  * Implementation is free: a new `State.rebuilding` (recommended) or a flag; tests only read these properties.
// FAILING FIRST: `isRebuildingOverlay` / `canSeek` / `isScrubberEnabled` are stubs.

private func rebuildTimeline(offset: TimeInterval, markers: Int = 1) -> OverlayTimeline {
    OverlayTimeline(
        frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) },
        markers: (0..<markers).map {
            RepMarker(repNumber: $0 + 1, bottomTime: 0.1 + Double($0) * 0.05, startTime: nil, endTime: nil, kind: .depthMet)
        },
        timeOffset: offset)
}

@MainActor
@Suite("Playback rebuild after a person change", .timeLimit(.minutes(1)))
struct PlaybackRebuildTests {
    let first = rebuildTimeline(offset: 0.25)
    let second = rebuildTimeline(offset: 0.5, markers: 2)

    /// Ready on `first`; build call 1 (the replace) is gated and returns `secondBuild`.
    func rebuilding(
        secondBuild: OverlayBuildResult? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (PlaybackModel, FakePlayer, BuildProbe, URL) {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first), results: [1: secondBuild ?? .ready(second)])
        probe.gate(call: 1)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        model.load(session: Fixtures.session(url: file))
        let ok = await waitForPlayback(model, "ready", sourceLocation: sourceLocation) { $0 == .ready(first) }
        if !ok { removeVideoFile(file) }
        try #require(ok, "setup: ready on the first timeline", sourceLocation: sourceLocation)
        model.replaceSession(Fixtures.session(url: file, choice: .track(1)))
        await probe.waitForBuilds(2)
        return (model, player, probe, file)
    }

    func section(_ model: PlaybackModel) -> PlaybackSection {
        PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0)
    }

    @Test func duringTheRebuildTheVideoStaysVisibleWithoutOverlayAndSeekingIsOff() async throws {
        let (model, _, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        #expect(model.isRebuildingOverlay)
        #expect(!model.state.isReady, "no timeline while rebuilding; got \(model.state)")
        #expect(model.state != .unavailable && model.state != .idle)
        #expect(!model.isOverlayEnabled)
        #expect(!model.canJumpToReps)
        #expect(!model.canSeek)

        let s = section(model)
        #expect(s.content == .video(showsOverlay: false), "the video stays visible (no spinner); got \(s.content)")
        #expect(s.overlayPresentation == nil)
        #expect(s.legend == nil)
        #expect(!s.canSeek, "the scrubber is disabled until ready")

        probe.open(call: 1)
        await model.waitForPendingBuild()
    }

    @Test func seekingAndScrubbingDoNothingWhileRebuilding() async throws {
        let (model, player, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        let before = player.calls
        let time = model.currentTime
        model.seek(toPlayerTime: 0.2)
        model.beginScrubbing()
        model.endScrubbing()
        model.jump(toRep: 1)
        model.step(.next)
        #expect(player.calls == before, "no player call while rebuilding; got \(player.calls.dropFirst(before.count))")
        #expect(model.currentTime == time)
        probe.open(call: 1)
        await model.waitForPendingBuild()
    }

    @Test func whenTheBuildLandsSeekingAndTheOverlayReturn() async throws {
        let (model, _, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        probe.open(call: 1)
        let ok = await waitForPlayback(model, "ready on the new timeline") { $0 == .ready(second) }
        #expect(ok, "got \(model.state)")
        #expect(!model.isRebuildingOverlay)
        #expect(model.canSeek)
        #expect(section(model).canSeek)
        #expect(section(model).content == .video(showsOverlay: true))
    }

    @Test func aPlainVideoRebuildEndsTheRebuildToo() async throws {
        let (model, _, probe, file) = try await rebuilding(secondBuild: .mismatch)
        defer { removeVideoFile(file) }
        probe.open(call: 1)
        let ok = await waitForPlayback(model, "plain video") { $0 == .ready(nil) }
        #expect(ok, "got \(model.state)")
        #expect(!model.isRebuildingOverlay)
        #expect(model.canSeek, "plain video can still be scrubbed")
        #expect(section(model).content == .video(showsOverlay: false))
    }

    @Test func tearDownEndsTheRebuild() async throws {
        let (model, _, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        model.tearDown()
        #expect(!model.isRebuildingOverlay)
        #expect(!model.canSeek)
        probe.open(call: 1)
        await model.waitForPendingBuild()
        #expect(model.state == .idle)
        #expect(!model.isRebuildingOverlay)
    }

    @Test func anItemFailureEndsTheRebuild() async throws {
        let (model, player, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        player.reportItemFailed()
        #expect(model.state == .unavailable)
        #expect(!model.isRebuildingOverlay)
        #expect(!model.canSeek)
        probe.open(call: 1)
        await model.waitForPendingBuild()
        #expect(model.state == .unavailable, "the superseded rebuild is discarded")
    }

    @Test func aFirstLoadIsNotARebuild() async throws {
        let probe = BuildProbe(.ready(first))
        probe.gate(call: 0)
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure)
        #expect(!model.isRebuildingOverlay)
        #expect(!model.canSeek, "idle")
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        #expect(!model.isRebuildingOverlay)
        #expect(!model.canSeek, "loading")
        #expect(section(model).content == .loading, "a first load still shows the spinner")
        probe.open(call: 0)
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(model.canSeek)
    }

    @Test func unavailableCannotSeek() async throws {
        let model = try await PlaybackRig.model(.unavailable)
        #expect(!model.canSeek)
        #expect(!model.isRebuildingOverlay)
        #expect(!section(model).canSeek)
    }

    @Test func scrubberEnabledFollowsCanSeekAndDuration() {
        func controls(canSeek: Bool, duration: TimeInterval) -> PlaybackControls {
            PlaybackControls(isPlaying: false, currentTime: 0, duration: duration, canStepFrames: false,
                             isOverlayAvailable: false, isOverlayEnabled: false, canSeek: canSeek)
        }
        #expect(controls(canSeek: true, duration: 10).isScrubberEnabled)
        #expect(!controls(canSeek: false, duration: 10).isScrubberEnabled, "rebuilding: scrubber disabled")
        #expect(!controls(canSeek: true, duration: 0).isScrubberEnabled, "no usable duration")
        #expect(!controls(canSeek: true, duration: .nan).isScrubberEnabled)
        #expect(controls(canSeek: true, duration: 10).visibleControls.contains(.scrubber), "controls stay visible")
        #expect(controls(canSeek: false, duration: 10).visibleControls.contains(.scrubber), "controls stay visible")
    }

    // MARK: Coordinator follow-ups (post-review gaps)

    /// `replaceSession` while the first load's build is still running: the video was never shown, so the state stays
    /// `.loading` (spinner, not a rebuild) and lands on the NEW session's timeline; the first build's late result is
    /// discarded. Covers the `.loading stays .loading` branch of `replaceSession`.
    @Test func replaceWhileTheFirstLoadIsBuildingStaysLoadingAndLandsOnTheNewTimeline() async throws {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(first), results: [1: .ready(second)])
        probe.gate(call: 0)
        probe.gate(call: 1)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await probe.waitForBuilds(1)
        try #require(model.state == .loading, "setup: first build in flight")

        let replacement = Fixtures.session(url: file, choice: .track(1))
        model.replaceSession(replacement)
        await probe.waitForBuilds(2)
        #expect(model.state == .loading, "still loading, not rebuilding; got \(model.state)")
        #expect(!model.isRebuildingOverlay)
        #expect(!model.canSeek)
        #expect(section(model).content == .loading, "the spinner stays: the video was not showing yet")
        #expect(probe.sessions.last == replacement, "the rebuild is for the new session")

        probe.open(call: 0)  // the superseded first build finishes late
        probe.open(call: 1)
        await model.waitForPendingBuild()
        #expect(model.state == .ready(second), "lands on the new session's timeline, not the old; got \(model.state)")
        #expect(!model.isRebuildingOverlay)
        #expect(model.canSeek)
        #expect(player.loads == [file], "same item")
    }

    /// Play/pause is disabled while the overlay rebuilds and enabled again once ready; `play()` meanwhile makes no
    /// player call.
    @Test func playPauseIsDisabledWhileRebuildingAndEnabledWhenReady() async throws {
        func controls(_ model: PlaybackModel) -> PlaybackControls {
            // Same wiring as PlaybackSection's ControlsHost (`canSeek: playback.canSeek`).
            PlaybackControls(isPlaying: model.isPlaying, currentTime: model.currentTime, duration: model.duration ?? 0,
                             canStepFrames: model.canJumpToReps, isOverlayAvailable: model.canJumpToReps,
                             isOverlayEnabled: model.isOverlayEnabled, canSeek: model.canSeek)
        }
        #expect(PlaybackControls(isPlaying: false, currentTime: 0, duration: 10, canStepFrames: false,
                                 isOverlayAvailable: false, isOverlayEnabled: false, canSeek: true).isPlayPauseEnabled)
        #expect(!PlaybackControls(isPlaying: false, currentTime: 0, duration: 10, canStepFrames: false,
                                  isOverlayAvailable: false, isOverlayEnabled: false, canSeek: false).isPlayPauseEnabled)

        let (model, player, probe, file) = try await rebuilding()
        defer { removeVideoFile(file) }
        #expect(!controls(model).isPlayPauseEnabled, "disabled while rebuilding")
        #expect(controls(model).visibleControls.contains(.playPause), "but still visible")
        let before = player.calls
        model.play()
        #expect(!model.isPlaying)
        #expect(!player.calls.dropFirst(before.count).contains(.play), "no play while rebuilding")

        probe.open(call: 1)
        await waitForPlayback(model, "ready on the new timeline") { $0 == .ready(second) }
        #expect(controls(model).isPlayPauseEnabled, "enabled when ready")
    }

    /// Source check: the play/pause button's `.disabled` reads the pinned seam.
    @Test func playPauseButtonUsesTheSeam() throws {
        let text = try String(
            contentsOf: CopyLintTests.sources.appendingPathComponent("Views/PlaybackControls.swift"), encoding: .utf8)
        #expect(text.contains(".disabled(!isPlayPauseEnabled)"))
    }
}

// MARK: - Smoke

extension ViewSmokeTests {
    @Test func playbackSectionRendersWhileRebuilding() async throws {
        let player = FakePlayer()
        let probe = BuildProbe(.ready(rebuildTimeline(offset: 0.25)), results: [1: .ready(rebuildTimeline(offset: 0.5))])
        probe.gate(call: 1)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0.isReady }
        model.replaceSession(Fixtures.session(url: file, choice: .track(1)))
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "rebuilding")
        probe.open(call: 1)
        await model.waitForPendingBuild()
    }
}
