import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// T3 (docs/trimmed-playback-plan.md): PlaybackModel's display<->source seam for trimmed playback.
//
// CONTRACT (the engineer implements; header comment of PlaybackModel to be updated)
//  * `AnalysisSession.playbackTimeMap` = `PlaybackTimeMap.make(windows: report.diagnostics.analysisWindows,
//    times: candidates.times, timeOffset: candidates.originalStartTime)`.
//  * `load(session:)` with a non-identity map: `player.load(url:segments: map.segments.map(\.sourceRange),
//    startingAt: .zero)` (never the plain `load(url:)`); scope == .trimmed; `canShowFullVideo` true.
//    Identity map: `player.load(url:)` exactly as before, `canShowFullVideo` false.
//  * `duration` = display duration: the asset's (the composition's) when known, else `map.displayDuration`.
//  * `overlayTime()` converts the display playhead to source time with `overlaySourceTime(forDisplay:)`.
//  * `displayMarkers` = markers through `displayTime(forSource:)` (bottom, start, end), dropped when the bottom
//    is outside every segment. `canJump(toRep:)` = the marker survives. `jump(toRep:)` seeks to the display
//    time (zero tolerance, after a pause); a dropped or unknown rep makes no player call at all.
//  * `step`: works on source frames inside the map; trimmed frames are skipped in the trimmed scope and
//    stepped through in the full scope. Seek targets are display times in the trimmed scope.
//  * `load(session:savedSegments:)`: plays the saved file with the plain `load(url:)`; the map is built from the
//    stored segments (`PlaybackTimeMap(segments:frameTimes:)` over the candidate times in player time); the
//    scope is fixed to trimmed (`canShowFullVideo` false, `setScope` does nothing).
//  * `replaceSession` reloads the item only when the new session's map differs from the current one.

@MainActor
@Suite("Trimmed playback: map and seam", .timeLimit(.minutes(1)))
struct PlaybackTrimTests {
    // MARK: AnalysisSession helper

    @Test func sessionMapIsBuiltFromTheDiagnosticsWindows() throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        try #require(scene.windows.count == 2, "setup: two windows")
        try #require(!scene.map.isIdentity)
        #expect(scene.session.playbackTimeMap == scene.map)
    }

    @Test func sessionWithoutWindowsHasTheIdentityMap() {
        let session = Fixtures.session()
        #expect(session.playbackTimeMap.isIdentity)
        #expect(session.playbackTimeMap == .identity)
    }

    // MARK: Trimmed timeline

    @Test func loadsTheComposition() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        #expect(player.loads.isEmpty, "the plain load(url:) is not called; got \(player.calls)")
        let loads = player.segmentLoads
        try #require(loads.count == 1, "one composition load; got \(player.calls)")
        #expect(loads[0].url == scene.url)
        #expect(loads[0].segments == scene.map.segments.map(\.sourceRange))
        #expect(loads[0].segments.count == 2)
        #expect(loads[0].start == 0)
        #expect(model.scope == .trimmed)
        #expect(model.canShowFullVideo)
    }

    @Test func durationIsTheSumOfTheSegments() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()  // asset duration unknown: fallback
        try await scene.loadReady(model)
        let sum = scene.map.segments.reduce(0) { $0 + $1.duration }
        #expect(abs(sum - scene.map.displayDuration) < 1e-9)
        let d = try #require(model.duration)
        #expect(abs(d - sum) < 1e-9, "fallback is the map's display duration, not the clip's; got \(d)")
        #expect(d < scene.source(scene.session.candidates.times.last!) - 1, "clearly shorter than the full clip")
    }

    @Test func aKnownAssetDurationWins() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel(assetDuration: scene.map.displayDuration + 0.0005)
        try await scene.loadReady(model)
        await waitForPlaybackValue(model, "asset duration", read: \.duration) { $0 == scene.map.displayDuration + 0.0005 }
        #expect(model.duration == scene.map.displayDuration + 0.0005)
    }

    // MARK: Overlay in sync at a join

    @Test func overlayIsInSyncJustBeforeAndJustAfterTheJoin() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let t = try #require(model.state.timeline)
        let join = scene.map.segments[1].displayStart
        try #require(abs(join - scene.map.segments[0].displayEnd) < 1e-9, "setup: segments are back to back")

        model.seek(toPlayerTime: join - 1e-3)
        let before = try #require(model.overlayTime())
        let frameBefore = try #require(t.frame(atPlayerTime: before), "no empty overlay just before the join")
        #expect(abs(frameBefore.time - scene.lastFrame(ofWindow: 0)) < 1e-9, "window 1's last frame; got \(frameBefore.time)")
        #expect(!frameBefore.isTrimmed)

        model.seek(toPlayerTime: join)
        let after = try #require(model.overlayTime())
        let frameAfter = try #require(t.frame(atPlayerTime: after), "no empty overlay at the join")
        #expect(abs(frameAfter.time - scene.firstFrame(ofWindow: 1)) < 1e-9, "window 2's first frame; got \(frameAfter.time)")
        #expect(!frameAfter.isTrimmed)
    }

    @Test func overlayTimeIsSourceTimeInsideASegmentPaused() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let d = scene.map.segments[1].displayStart + 3
        model.seek(toPlayerTime: d)
        let o = try #require(model.overlayTime())
        #expect(abs(o - scene.map.segments[1].sourceStart - 3) < 1e-4, "got \(o)")
    }

    @Test func overlayTimeFollowsThePlayerWhilePlayingAcrossTheJoin() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        let join = scene.map.segments[1].displayStart
        player.now = CMTime(seconds: join - 0.001, preferredTimescale: 600_000)
        let before = try #require(model.overlayTime())
        #expect(before < scene.map.segments[0].sourceEnd + 1e-6, "source time of window 1; got \(before)")
        player.now = CMTime(seconds: join + 0.001, preferredTimescale: 600_000)
        let after = try #require(model.overlayTime())
        #expect(after >= scene.map.segments[1].sourceStart - 1e-6, "source time of window 2; got \(after)")
        #expect(after > before + 0.5, "the trimmed gap is skipped in source time")
    }

    // MARK: Markers

    @Test func displayMarkersAreTheSourceMarkersThroughTheMap() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let source = try #require(model.state.timeline).markers
        try #require(source.count == 2, "setup: two reps")
        let shown = model.displayMarkers
        try #require(shown.count == 2)
        for (s, d) in zip(source, shown) {
            #expect(d.repNumber == s.repNumber)
            #expect(d.kind == s.kind)
            let want = try #require(scene.map.displayTime(forSource: s.bottomTime))
            #expect(abs(d.bottomTime - want) < 1e-9, "rep \(s.repNumber) bottom \(d.bottomTime) vs \(want)")
            #expect(d.startTime == s.startTime.flatMap { scene.map.displayTime(forSource: $0) })
            #expect(d.endTime == s.endTime.flatMap { scene.map.displayTime(forSource: $0) })
        }
        // Rep 2 is in the second set: it sits after set 1's whole display length on the strip.
        #expect(shown[1].bottomTime > scene.map.segments[0].displayEnd)
        #expect(shown[1].bottomTime < scene.map.displayDuration)
    }

    @Test func aMarkerOutsideEverySegmentIsDropped() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        var t = scene.timeline
        let gap = scene.source(scene.lastFrame(ofWindow: 0)) + 0.5  // inside the trimmed gap between the sets
        try #require(scene.map.displayTime(forSource: gap) == nil, "setup: the time is in a gap")
        t.markers.append(RepMarker(repNumber: 3, bottomTime: gap, startTime: nil, endTime: nil, kind: .depthMet))
        let (model, player, _) = scene.makeModel(timeline: t)
        try await scene.loadReady(model)
        #expect(model.displayMarkers.map(\.repNumber) == [1, 2])
        #expect(model.canJump(toRep: 1))
        #expect(model.canJump(toRep: 2))
        #expect(!model.canJump(toRep: 3))
        let before = player.calls.count
        model.jump(toRep: 3)
        #expect(player.calls.count == before, "no player call at all for a dropped marker; got \(player.calls.dropFirst(before))")
    }

    @Test func canJumpIsFalseForAnUnknownRepAndWithoutATimeline() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel(timeline: scene.timeline)
        #expect(!model.canJump(toRep: 1), "idle")
        try await scene.loadReady(model)
        #expect(!model.canJump(toRep: 9))
        #expect(!model.canJump(toRep: 0))
    }

    // MARK: jump(toRep:)

    @Test func jumpSeeksToTheMappedDisplayTimeWithZeroTolerance() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        let bottom = try #require(model.state.timeline).markers[1].bottomTime
        let display = try #require(scene.map.displayTime(forSource: bottom))
        let before = player.calls.count
        model.jump(toRep: 2)
        let added = Array(player.calls.dropFirst(before))
        #expect(added == [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: display))],
                "pause, then a zero-tolerance seek to the DISPLAY time, not the source time; got \(added)")
        #expect(!model.isPlaying)
        #expect(abs(model.currentTime - display) < 1e-5)
    }

    // MARK: step

    @Test func steppingForwardFromTheLastFrameOfWindowOneGoesToTheFirstFrameOfWindowTwo() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.seek(toPlayerTime: scene.display(ofAnalysed: scene.lastFrame(ofWindow: 0)))
        let before = player.calls.count
        model.step(.next)
        let target = scene.display(ofAnalysed: scene.firstFrame(ofWindow: 1))
        let added = Array(player.calls.dropFirst(before))
        #expect(added == [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: target))],
                "next lands on window 2's first frame, not a trimmed frame; got \(added)")
    }

    @Test func steppingBackFromTheFirstFrameOfWindowTwoGoesToTheLastFrameOfWindowOne() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.seek(toPlayerTime: scene.display(ofAnalysed: scene.firstFrame(ofWindow: 1)))
        let before = player.calls.count
        model.step(.previous)
        let target = scene.display(ofAnalysed: scene.lastFrame(ofWindow: 0))
        let added = Array(player.calls.dropFirst(before))
        #expect(added == [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: target))],
                "got \(added)")
    }

    @Test func steppingInsideAWindowMovesOneFrame() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        let times = scene.session.candidates.times
        let i = try #require(times.firstIndex { $0 >= scene.firstFrame(ofWindow: 0) + 1 })
        model.seek(toPlayerTime: scene.display(ofAnalysed: times[i]))
        let before = player.calls.count
        model.step(.next)
        let target = scene.display(ofAnalysed: times[i + 1])
        #expect(Array(player.calls.dropFirst(before)) ==
                [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: target))])
    }

    @Test func steppingPastEitherEndDoesNothing() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.seek(toPlayerTime: scene.display(ofAnalysed: scene.lastFrame(ofWindow: 1)))
        var before = player.calls.count
        model.step(.next)
        #expect(player.calls.count == before, "no frame after the last window's last frame; got \(player.calls.dropFirst(before))")
        model.seek(toPlayerTime: scene.display(ofAnalysed: scene.firstFrame(ofWindow: 0)))
        before = player.calls.count
        model.step(.previous)
        #expect(player.calls.count == before, "no frame before window 1's first frame; got \(player.calls.dropFirst(before))")
    }

    // MARK: No-trim clips are unchanged

    @Test func aClipWithoutWindowsLoadsThePlainFileAndKeepsEverythingAsToday() async throws {
        let player = FakePlayer()
        let t = OverlayTimeline(
            frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) },
            markers: [RepMarker(repNumber: 1, bottomTime: 1.2, startTime: nil, endTime: nil, kind: .depthMet)],
            timeOffset: 0.25)
        let model = PlaybackModel(player: player, buildTimeline: BuildProbe(.ready(t)).closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(player.loads == [file], "exactly as before")
        #expect(player.segmentLoads.isEmpty)
        #expect(!model.canShowFullVideo)
        #expect(model.scope == .trimmed)
        #expect(model.displayMarkers == t.markers)
        #expect(model.canJump(toRep: 1))
        #expect(!model.canJump(toRep: 2))
        await waitForPlaybackValue(model, "fallback", read: \.duration) { $0 != nil }
        #expect(model.duration == Fixtures.candidates().times.last! + 0.25)
        model.seek(toPlayerTime: 0.4)
        #expect(model.overlayTime() == 0.4, "identity: the overlay time is the player time")
        let before = player.calls.count
        model.jump(toRep: 1)
        #expect(Array(player.calls.dropFirst(before)) ==
                [.pause, FakePlayer.zeroToleranceSeek(OverlayTimeline.seekTime(forPlayerTime: 1.2))])
    }

    // MARK: Teardown and failure

    @Test func tearDownAfterATrimmedLoadKeepsTheGuarantees() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        model.tearDown()
        #expect(!model.isPlaying)
        #expect(model.state == .idle)
        #expect(player.calls.suffix(2) == [.pause, .tearDown])
        #expect(model.duration == nil)
        #expect(model.displayMarkers.isEmpty)
        #expect(!model.canShowFullVideo, "nothing loaded: nothing to switch")
    }

    @Test func aLateBuildAfterTearDownIsDiscarded() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let player = FakePlayer()
        let probe = BuildProbe(.ready(scene.timeline))
        probe.gate(call: 0)
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        model.load(session: scene.session)
        await probe.waitForBuilds(1)
        model.tearDown()
        probe.open(call: 0)
        await model.waitForPendingBuild()
        #expect(model.state == .idle)
        #expect(!model.isPlaying)
    }

    @Test func anItemFailureOnACompositionMakesTheVideoUnavailable() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        player.reportItemFailed()
        #expect(model.state == .unavailable)
        #expect(!model.isPlaying)
        #expect(!model.canJump(toRep: 1))
    }

    // MARK: Saved segments (history)

    @Test func savedSegmentsPlayTheFileWithThePlainLoadAndFixTheScope() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model, savedSegments: scene.map.segments.map(\.sourceRange))
        #expect(player.loads == [scene.url], "the saved file is plain: \(player.calls)")
        #expect(player.segmentLoads.isEmpty)
        #expect(!model.canShowFullVideo)
        #expect(model.scope == .trimmed)
        let before = player.calls.count
        model.setScope(.full)
        #expect(model.scope == .trimmed, "the scope of a saved video is fixed")
        #expect(player.calls.count == before, "no reload; got \(player.calls.dropFirst(before))")
    }

    @Test func savedSegmentsEqualToTheWindowsPlayInSyncWithTheLiveView() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (live, _, _) = scene.makeModel()
        try await scene.loadReady(live)
        let (saved, _, _) = scene.makeModel()
        try await scene.loadReady(saved, savedSegments: scene.map.segments.map(\.sourceRange))
        #expect(saved.displayMarkers.map(\.repNumber) == live.displayMarkers.map(\.repNumber))
        for (a, b) in zip(saved.displayMarkers, live.displayMarkers) {
            #expect(abs(a.bottomTime - b.bottomTime) < 1e-6)
        }
        let join = scene.map.segments[1].displayStart
        for d in [1.0, join - 0.01, join, join + 3, scene.map.displayDuration - 0.5] {
            live.seek(toPlayerTime: d)
            saved.seek(toPlayerTime: d)
            let a = try #require(live.overlayTime()), b = try #require(saved.overlayTime())
            #expect(abs(a - b) < 1e-6, "display \(d): live \(a) vs saved \(b)")
        }
        #expect(abs((saved.duration ?? 0) - scene.map.displayDuration) < 1e-6)
    }

    @Test func storedSegmentsThatDifferFromTheMeasuredWindowsWinAndDropMarkersOutsideThem() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        // The saved file only holds window 1 (a different pipeline version measured two windows).
        let stored = [scene.map.segments[0].sourceRange]
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model, savedSegments: stored)
        #expect(model.displayMarkers.map(\.repNumber) == [1], "rep 2 lies outside the stored segments")
        #expect(model.canJump(toRep: 1))
        #expect(!model.canJump(toRep: 2))
        let before = player.calls.count
        model.jump(toRep: 2)
        #expect(player.calls.count == before, "no player call for a rep outside the file")
        let d = try #require(model.duration)
        #expect(abs(d - scene.map.segments[0].duration) < 1e-6, "the file's own length; got \(d)")
        // Seeking and overlay lookups stay inside the file and do not crash.
        model.seek(toPlayerTime: d + 100)
        model.seek(toPlayerTime: -5)
        model.step(.next)
        _ = model.overlayTime()
        #expect(model.state.isReady)
    }

    @Test func savedSegmentsAreNotReloadedAsAComposition() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model, savedSegments: [scene.map.segments[0].sourceRange])
        model.pause()
        model.play()
        model.seek(toPlayerTime: 1)
        #expect(player.segmentLoads.isEmpty)
        #expect(player.loads == [scene.url])
    }

    // MARK: Change person (replaceSession)

    /// Another person on the same clip: one set only, so the windows (and the map) differ.
    private func otherSession(_ scene: TrimPlaybackScene) throws -> (AnalysisSession, PlaybackTimeMap) {
        var lifter = SyntheticLifter()
        lifter.depths = [0.4]; lifter.holdBefore = 5; lifter.holdAfter = 5
        var other = SyntheticScene.session(SyntheticScene.candidates([lifter], originalStart: TrimPlaybackScene.originalStart))
        other.videoURL = scene.url
        let map = PlaybackTimeMap.make(
            windows: other.report.diagnostics.analysisWindows, times: other.candidates.times,
            timeOffset: other.candidates.originalStartTime)
        return (other, map)
    }

    @Test func replacingWithNewWindowsReloadsTheItemAndKeepsThePlayheadViaSourceTime() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (other, newMap) = try otherSession(scene)
        try #require(newMap != scene.map, "setup: the maps differ")
        try #require(!newMap.isIdentity, "setup: the new person is trimmed too")
        let probe = BuildProbe(.ready(scene.timeline), results: [1: .ready(scene.timeline)])
        let player = FakePlayer()
        let model = PlaybackModel(player: player, buildTimeline: probe.closure)
        try await scene.loadReady(model)
        let d = 4.0
        model.seek(toPlayerTime: d)
        let source = try #require(scene.map.sourceTime(forDisplay: d))
        let before = player.calls.count
        model.replaceSession(other)
        let reload = try #require(player.trimmedReload(after: before), "reloads with the new segments; got \(player.calls.dropFirst(before))")
        #expect(reload.segments == newMap.segments.map(\.sourceRange))
        let expected = newMap.displayTime(forSource: source) ?? newMap.nearestDisplayTime(forSource: source)
        #expect(abs(reload.start - expected) < 1e-5, "start \(reload.start) vs \(expected)")
        #expect(!player.calls.dropFirst(before).contains(.tearDown))
        #expect(!model.isPlaying)
        await waitForPlayback(model, "ready") { $0.isReady }
        #expect(player.loads.isEmpty)
    }

    @Test func replacingWhilePlayingPausesAndNeverResumes() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (other, _) = try otherSession(scene)
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        model.play()
        let before = player.calls.count
        model.replaceSession(other)
        #expect(!model.isPlaying)
        await model.waitForPendingBuild()
        #expect(!player.didPlay(after: before), "never plays after a replace; got \(player.calls.dropFirst(before))")
    }

    @Test func replacingWithAnUnchangedMapMakesNoLoadOrTearDown() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        let before = player.calls.count
        model.replaceSession(scene.session)  // same windows: same map
        await model.waitForPendingBuild()
        let added = Array(player.calls.dropFirst(before))
        #expect(added.isEmpty, "exactly as before: the item is kept; got \(added)")
        #expect(model.state.isReady)
    }

    @Test func replacingATrimmedClipByAnUntrimmedOneStillWorks() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, player, _) = scene.makeModel()
        try await scene.loadReady(model)
        var plain = Fixtures.session(url: scene.url)
        plain.candidates = scene.session.candidates
        model.replaceSession(plain)
        await model.waitForPendingBuild()
        #expect(!model.canShowFullVideo, "nothing trimmed for the new person")
        #expect(!player.calls.contains(.tearDown))
    }
}
