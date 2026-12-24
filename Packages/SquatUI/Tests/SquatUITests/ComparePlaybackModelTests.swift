import CoreMedia
import Foundation
import Testing
@testable import SquatUI

// Compare, task E4 (C13): `ComparePlaybackModel`.

@MainActor
private final class HostClock {
    var now: Double = 100
}

private func marker(_ rep: Int, _ bottom: TimeInterval, _ kind: RepMarker.Kind = .depthMet) -> RepMarker {
    RepMarker(repNumber: rep, bottomTime: bottom, startTime: bottom - 0.5, endTime: bottom + 0.5, kind: kind)
}

private func overlay(_ markers: [RepMarker], duration: TimeInterval) -> OverlayBuildResult {
    .ready(OverlayTimeline(
        frames: (0..<Int(duration * 30)).map { PlaybackScenarios.normalFrame(time: Double($0) / 30) },
        markers: markers, timeOffset: 0, viewCaveat: false))
}

private let repsA = [marker(1, 3), marker(2, 6, .aboveParallel)]
private let repsB = [marker(1, 1, .couldntTell), marker(2, 4)]

/// A is 10 s, B is 6 s. With the standard alignment (rep 1 bottoms: 3 and 1) B starts at shared 2 and ends at 8.
@MainActor
private struct Rig {
    let a: PlaybackModel
    let b: PlaybackModel
    let playerA = FakePlayer()
    let playerB = FakePlayer()
    let probeA: BuildProbe
    let probeB: BuildProbe
    let clock = HostClock()
    let compare: ComparePlaybackModel
    let fileA: URL
    let fileB: URL

    init(
        markersA: [RepMarker] = repsA, markersB: [RepMarker] = repsB,
        rebuiltA: [RepMarker]? = nil, activate: Bool = true
    ) async throws {
        probeA = BuildProbe(overlay(markersA, duration: 10), results: rebuiltA.map { [1: overlay($0, duration: 10)] } ?? [:])
        probeB = BuildProbe(overlay(markersB, duration: 6))
        playerA.durationFallback = 10
        playerB.durationFallback = 6
        playerA.echoesSynchronously = true
        playerB.echoesSynchronously = true
        a = PlaybackModel(player: playerA, buildTimeline: probeA.closure)
        b = PlaybackModel(player: playerB, buildTimeline: probeB.closure)
        fileA = try makeVideoFile("a.mov")
        fileB = try makeVideoFile("b.mov")
        a.load(session: Fixtures.session(url: fileA))
        b.load(session: Fixtures.session(url: fileB))
        for (model, duration) in [(a, 10.0), (b, 6.0)] {
            try #require(await waitForPlayback(model, "ready") { $0.isReady })
            try #require(await waitForPlaybackValue(model, "duration", read: { $0.duration }, until: { $0 == duration }))
        }
        let clock = clock
        compare = ComparePlaybackModel(a: a, b: b, hostClock: { CMTime(seconds: clock.now, preferredTimescale: 1_000_000_000) })
        if activate { compare.activate() }
    }

    func clean() {
        compare.deactivate()
        removeVideoFile(fileA)
        removeVideoFile(fileB)
    }

    /// Moves the host clock and delivers a tick from A.
    func advance(to host: Double, from player: FakePlayer? = nil) {
        clock.now = host
        (player ?? playerA).firePeriodic((player ?? playerA).now)
    }
}

private func close(_ x: Double?, _ y: Double) -> Bool { x.map { abs($0 - y) < 1e-4 } ?? false }

extension FakePlayer {
    /// Host times of every synchronized start.
    fileprivate var hostStarts: [Double] {
        calls.compactMap { if case let .playAtHostTime(v, s) = $0 { Double(v) / Double(s) } else { nil } }
    }
    fileprivate var lastSeek: Double? {
        calls.compactMap { if case let .seek(v, s, _, _) = $0 { Double(v) / Double(s) } else { nil } }.last
    }
    fileprivate var plainPlays: Int { calls.filter { $0 == .play }.count }
    fileprivate var pauses: Int { calls.filter { $0 == .pause }.count }
}

@MainActor
@Suite("Compare transport", .timeLimit(.minutes(1)))
struct ComparePlaybackModelTests {
    // MARK: Activation

    @Test func activateMutesBothAppliesTheStandardAlignmentAndSeeksToZero() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        #expect(rig.playerA.calls.contains(.setMuted(true)) && rig.playerB.calls.contains(.setMuted(true)))
        #expect(rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(rig.compare.nudgeFrames == 0)
        #expect(rig.compare.time == 0 && !rig.compare.isPlaying)
        #expect(rig.compare.canControl)
        #expect(rig.compare.isOverlayEnabled)
        #expect(close(rig.playerA.lastSeek, 0) && close(rig.playerB.lastSeek, 0))
        #expect(rig.a.onTimeUpdate != nil && rig.b.onSystemPlaybackChange != nil && rig.b.onStateChange != nil)
        #expect(rig.compare.timeline == CompareTimeline(durationA: 10, durationB: 6, anchorA: 3, anchorB: 1))
    }

    @Test func withoutACommonFirstRepTheStartsLineUp() async throws {
        let rig = try await Rig(markersB: [])
        defer { rig.clean() }
        #expect(rig.compare.alignment == .starts)
        #expect(rig.compare.timeline == CompareTimeline(durationA: 10, durationB: 6, anchorA: 0, anchorB: 0))
    }

    @Test func deactivatePausesAndDropsTheCallbacks() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        try #require(rig.compare.isPlaying)
        rig.compare.deactivate()
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        for model in [rig.a, rig.b] {
            #expect(model.onTimeUpdate == nil && model.onPlayedToEnd == nil)
            #expect(model.onSystemPlaybackChange == nil && model.onStateChange == nil)
        }
    }

    @Test func theCallbacksDoNotKeepTheTransportAlive() async throws {
        let rig = try await Rig(activate: false)
        defer { rig.clean() }
        weak var weakCompare: ComparePlaybackModel?
        do {
            let other = ComparePlaybackModel(a: rig.a, b: rig.b)
            other.activate()
            weakCompare = other
        }
        #expect(weakCompare == nil)
    }

    // MARK: Markers and holds

    @Test func markersAreOnTheSharedClock() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        #expect(rig.compare.repNumbers(.a) == [1, 2] && rig.compare.repNumbers(.b) == [1, 2])
        let a = rig.compare.sharedMarkers(.a)
        let b = rig.compare.sharedMarkers(.b)
        #expect(a.map(\.bottomTime) == [3, 6])
        #expect(b.map(\.bottomTime) == [3, 6])
        #expect(b.map(\.startTime) == [2.5, 5.5] && b.map(\.endTime) == [3.5, 6.5])
        #expect(b.map(\.kind) == [.couldntTell, .depthMet])
    }

    @Test func holdsFollowTheSharedTime() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        #expect(rig.compare.hold(.a) == nil && rig.compare.hold(.b) == .first)
        rig.compare.seek(to: 5)
        #expect(rig.compare.hold(.a) == nil && rig.compare.hold(.b) == nil)
        rig.compare.seek(to: 9)
        #expect(rig.compare.hold(.a) == nil && rig.compare.hold(.b) == .last)
    }

    // MARK: Seek and step

    @Test func seekMovesEachSideToItsOwnTimeAndClamps() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        for (shared, time, a, b) in [(5.0, 5.0, 5.0, 3.0), (1, 1, 1, 0), (9, 9, 9, 6), (100, 10, 10, 6), (-3, 0, 0, 0)] {
            rig.compare.seek(to: shared)
            #expect(rig.compare.time == time, "seek \(shared)")
            #expect(close(rig.playerA.lastSeek, a), "seek \(shared): A at \(String(describing: rig.playerA.lastSeek))")
            #expect(close(rig.playerB.lastSeek, b), "seek \(shared): B at \(String(describing: rig.playerB.lastSeek))")
        }
    }

    @Test func stepPausesAndMovesOneFrameOfSharedTime() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.play()
        rig.compare.step(.next)
        let frame = ComparePlaybackModel.frameDuration
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        #expect(close(rig.compare.time, 5 + frame))
        #expect(close(rig.playerA.lastSeek, 5 + frame) && close(rig.playerB.lastSeek, 3 + frame))
        rig.compare.step(.previous)
        rig.compare.step(.previous)
        #expect(close(rig.compare.time, 5 - frame))
        rig.compare.seek(to: 0)
        rig.compare.step(.previous)
        #expect(rig.compare.time == 0)
    }

    @Test func scrubbingPausesAndResumesInSync() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.compare.beginScrubbing()
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        rig.compare.seek(to: 4)
        rig.clock.now = 200
        rig.compare.endScrubbing()
        #expect(rig.compare.isPlaying)
        #expect(close(rig.playerA.hostStarts.last, 200.1) && close(rig.playerB.hostStarts.last, 200.1))

        rig.compare.pause()
        rig.compare.beginScrubbing()
        rig.compare.endScrubbing()
        #expect(!rig.compare.isPlaying, "paused before the drag stays paused")
    }

    /// As in the single-video player: only the Play button starts over from the end.
    @Test func releasingTheScrubberAtTheEndStaysThere() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        let starts = (a: rig.playerA.hostStarts.count, b: rig.playerB.hostStarts.count)
        rig.compare.beginScrubbing()
        rig.compare.seek(to: 10)
        rig.clock.now = 200
        rig.compare.endScrubbing()
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        #expect(rig.compare.time == 10)
        #expect(close(rig.playerA.lastSeek, 10) && close(rig.playerB.lastSeek, 6))
        #expect(rig.playerA.hostStarts.count == starts.a && rig.playerB.hostStarts.count == starts.b)
        #expect(rig.playerA.plainPlays == 0 && rig.playerB.plainPlays == 0)

        rig.compare.play()
        #expect(rig.compare.isPlaying && rig.compare.time == 0, "the Play button starts over")
        #expect(close(rig.playerA.hostStarts.last, 200.1) && close(rig.playerB.hostStarts.last, 202.1))
    }

    @Test func aSeekWhilePlayingIsNotUndoneByTheNextTick() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.advance(to: 101.1)
        try #require(close(rig.compare.time, 1))
        rig.compare.seek(to: 7)
        rig.advance(to: 101.1)
        #expect(close(rig.compare.time, 7), "time \(rig.compare.time)")
    }

    // MARK: Play

    @Test func playStartsBothOnOneHostTimeWithTheLateSideDelayed() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        #expect(rig.compare.isPlaying)
        #expect(rig.playerA.hostStarts.count == 1 && close(rig.playerA.hostStarts.first, 100.1))
        #expect(rig.playerB.hostStarts.count == 1 && close(rig.playerB.hostStarts.first, 102.1))
        #expect(rig.playerA.plainPlays == 0 && rig.playerB.plainPlays == 0)
    }

    @Test func playMidClipStartsBothAtOnce() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.clock.now = 300
        rig.compare.play()
        #expect(close(rig.playerA.hostStarts.last, 300.1) && close(rig.playerB.hostStarts.last, 300.1))
    }

    @Test func aSideThatHasEndedIsNeverPlayed() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 9)
        rig.compare.play()
        #expect(rig.compare.isPlaying)
        #expect(rig.playerA.hostStarts.count == 1)
        #expect(rig.playerB.hostStarts.isEmpty && rig.playerB.plainPlays == 0)
    }

    @Test func timeFollowsTheHostClockAndPauseKeepsIt() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.play()
        rig.advance(to: 100.05)
        #expect(close(rig.compare.time, 5), "nothing moves before the start")
        rig.advance(to: 102.1)
        #expect(close(rig.compare.time, 7))
        rig.advance(to: 102.6, from: rig.playerB)
        #expect(close(rig.compare.time, 7.5), "a tick from either side updates the time")
        rig.clock.now = 103.1
        rig.compare.pause()
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        #expect(close(rig.compare.time, 8))
        rig.advance(to: 200)
        #expect(close(rig.compare.time, 8))
    }

    @Test func theShortSideEndingHoldsWhileTheOtherPlaysOn() async throws {
        for pauseReportedFirst in [true, false] {
            let rig = try await Rig()
            defer { rig.clean() }
            rig.compare.play()
            rig.advance(to: 108.1)
            let pausesA = rig.playerA.pauses
            let startsB = rig.playerB.hostStarts.count
            rig.playerB.now = CMTime(seconds: pauseReportedFirst ? 5.95 : 6, preferredTimescale: 600)
            if pauseReportedFirst {
                rig.playerB.reportPlaybackState(isPlaying: false)
                rig.playerB.finishPlaying()
            } else {
                rig.playerB.finishPlaying()
                rig.playerB.reportPlaybackState(isPlaying: false)
            }
            #expect(rig.compare.isPlaying, "pause reported first: \(pauseReportedFirst)")
            #expect(rig.playerA.pauses == pausesA && rig.a.isPlaying)
            rig.advance(to: 109.1)
            #expect(close(rig.compare.time, 9) && rig.compare.hold(.b) == .last)
            #expect(rig.playerB.hostStarts.count == startsB && rig.playerB.plainPlays == 0, "never restarted")
        }
    }

    @Test func reachingTheEndStopsBothAndPlayStartsOver() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.advance(to: 111)
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        #expect(rig.compare.time == 10)

        let seeksA = rig.playerA.seeks.count
        rig.clock.now = 200
        rig.compare.play()
        #expect(rig.compare.isPlaying && rig.compare.time == 0)
        #expect(rig.playerA.seeks.count > seeksA)
        #expect(close(rig.playerA.lastSeek, 0) && close(rig.playerB.lastSeek, 0))
        #expect(close(rig.playerA.hostStarts.last, 200.1) && close(rig.playerB.hostStarts.last, 202.1))
    }

    /// The periodic observer can stop before the last tick: the longer side's end notification is enough.
    @Test func theLongerSideEndingStopsTheTransport() async throws {
        for pauseReportedFirst in [true, false] {
            let rig = try await Rig()
            defer { rig.clean() }
            rig.compare.play()
            rig.clock.now = 110.08
            rig.playerA.now = CMTime(seconds: 10, preferredTimescale: 600)
            if pauseReportedFirst { rig.playerA.reportPlaybackState(isPlaying: false) }
            rig.playerA.finishPlaying()
            if !pauseReportedFirst { rig.playerA.reportPlaybackState(isPlaying: false) }
            #expect(!rig.compare.isPlaying, "pause reported first: \(pauseReportedFirst)")
            #expect(close(rig.compare.time, 10), "time \(rig.compare.time)")
        }
    }

    @Test func aSystemPauseMidClipPausesBoth() async throws {
        for side in CompareSide.allCases {
            let rig = try await Rig()
            defer { rig.clean() }
            rig.compare.play()
            rig.advance(to: 103.1)
            let player = side == .a ? rig.playerA : rig.playerB
            player.now = CMTime(seconds: side == .a ? 3 : 1, preferredTimescale: 600)
            player.reportPlaybackState(isPlaying: false)
            #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying, "\(side)")
            #expect(close(rig.compare.time, 3))
        }
    }

    // MARK: Alignment, nudge, jump

    @Test func setAlignmentMovesTheSidesAndResetsTheNudge() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.nudge(frames: 3)
        rig.compare.setAlignment(.starts)
        #expect(rig.compare.alignment == .starts && rig.compare.nudgeFrames == 0)
        #expect(close(rig.playerA.lastSeek, 5) && close(rig.playerB.lastSeek, 5))
        rig.compare.setAlignment(.reps(a: 2, b: 1))
        #expect(rig.compare.timeline == CompareTimeline(durationA: 10, durationB: 6, anchorA: 6, anchorB: 1))
        #expect(close(rig.playerA.lastSeek, 5) && close(rig.playerB.lastSeek, 0))
    }

    @Test func nudgeShiftsOnlyBByFrames() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.nudge(frames: 3)
        rig.compare.nudge(frames: -1)
        let shift = 2 * ComparePlaybackModel.frameDuration
        #expect(rig.compare.nudgeFrames == 2)
        #expect(rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(close(rig.compare.timeline.startTime(.a), 0))
        #expect(close(rig.compare.timeline.startTime(.b), 2 - shift))
        #expect(close(rig.playerA.lastSeek, 5) && close(rig.playerB.lastSeek, 3 + shift))
        #expect(close(rig.compare.sharedMarkers(.b).first?.bottomTime, 3 - shift))
    }

    @Test func jumpToAPairLinesItUpAndShowsBothBottoms() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.nudge(frames: 4)
        rig.compare.play()
        rig.compare.jump(a: 2, b: 1)
        #expect(!rig.compare.isPlaying && !rig.a.isPlaying && !rig.b.isPlaying)
        #expect(rig.compare.alignment == .reps(a: 2, b: 1) && rig.compare.nudgeFrames == 0)
        #expect(close(rig.compare.time, 6))
        #expect(close(rig.playerA.lastSeek, 6) && close(rig.playerB.lastSeek, 1))
    }

    @Test func jumpToAnUnpairedRepSeeksToItOnly() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.jump(a: 2, b: nil)
        #expect(rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(close(rig.compare.time, 6) && close(rig.playerB.lastSeek, 4))
        rig.compare.jump(a: nil, b: 1)
        #expect(close(rig.compare.time, 3) && close(rig.playerA.lastSeek, 3) && close(rig.playerB.lastSeek, 1))
    }

    @Test func overlayToggleDrivesBothSides() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.toggleOverlay()
        #expect(!rig.compare.isOverlayEnabled && !rig.a.isOverlayEnabled && !rig.b.isOverlayEnabled)
        rig.compare.toggleOverlay()
        #expect(rig.compare.isOverlayEnabled && rig.a.isOverlayEnabled && rig.b.isOverlayEnabled)
    }

    // MARK: Side states

    @Test func aRebuildingSidePausesBothAndKeepsAValidAlignment() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.setAlignment(.reps(a: 2, b: 2))
        rig.compare.play()
        rig.probeA.gate(call: 1)
        rig.a.replaceSession(Fixtures.session(url: rig.fileA))
        try #require(rig.a.state == .rebuilding)
        #expect(!rig.compare.canControl)
        #expect(!rig.compare.isPlaying && !rig.b.isPlaying)
        let startsB = rig.playerB.hostStarts.count
        rig.compare.play()
        #expect(!rig.compare.isPlaying && rig.playerB.hostStarts.count == startsB)
        rig.probeA.open(call: 1)
        await rig.a.waitForPendingBuild()
        #expect(rig.compare.canControl)
        #expect(rig.compare.alignment == .reps(a: 2, b: 2))
    }

    @Test func aRepickThatInvalidatesTheAlignmentGoesBackToTheStandardOne() async throws {
        let rig = try await Rig(rebuiltA: [marker(1, 4)])
        defer { rig.clean() }
        rig.compare.setAlignment(.reps(a: 2, b: 2))
        rig.a.replaceSession(Fixtures.session(url: rig.fileA))
        await rig.a.waitForPendingBuild()
        #expect(rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(rig.compare.repNumbers(.a) == [1])
    }

    @Test func aLoadingSideCannotBeControlled() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.probeB.gate(call: 1)
        rig.b.load(session: Fixtures.session(url: rig.fileB))
        try #require(rig.b.state == .loading)
        #expect(!rig.compare.canControl && !rig.compare.isPlaying && !rig.a.isPlaying)
        rig.probeB.open(call: 1)
        await rig.b.waitForPendingBuild()
        #expect(rig.compare.canControl)
    }

    @Test func withOneSideUnavailableTheOtherStillPlays() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.playerB.reportItemFailed()
        try #require(rig.b.state == .unavailable)
        #expect(rig.compare.canControl)
        rig.compare.play()
        #expect(rig.compare.isPlaying && rig.a.isPlaying)
        #expect(rig.playerA.hostStarts.count == 1 && rig.playerB.hostStarts.isEmpty)
        rig.advance(to: 102.1)
        #expect(close(rig.compare.time, 2))
    }

    @Test func theTimelineFollowsADurationThatArrivesLate() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.playerB.durations[rig.playerB.durationCallCount] = 12
        rig.playerB.gateDuration(call: rig.playerB.durationCallCount)
        let call = rig.playerB.durationCallCount
        rig.b.load(session: Fixtures.session(url: rig.fileB))
        await rig.b.waitForPendingBuild()
        await rig.playerB.waitForDurationCalls(call + 1)
        rig.playerB.openDuration(call: call)
        await rig.playerB.waitForDurationReturn(call: call)
        try #require(await waitForPlaybackValue(rig.b, "new duration", read: { $0.duration }, until: { $0 == 12 }))
        #expect(rig.compare.timeline.duration == 14)
    }

    // MARK: Cases found while implementing

    /// The screen activates on `.results`, when the overlays are still being built.
    @Test func activatingWhileASideLoadsAppliesTheStandardAlignmentOnceItIsReady() async throws {
        let rig = try await Rig(activate: false)
        defer { rig.clean() }
        rig.probeB.gate(call: 1)
        rig.b.load(session: Fixtures.session(url: rig.fileB))
        rig.compare.activate()
        #expect(!rig.compare.canControl)
        rig.probeB.open(call: 1)
        await rig.b.waitForPendingBuild()
        #expect(rig.compare.canControl)
        #expect(rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(close(rig.playerA.lastSeek, 0) && close(rig.playerB.lastSeek, 0))
    }

    @Test func activatingAgainKeepsTheAlignmentAndTheMoment() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.setAlignment(.reps(a: 2, b: 2))
        rig.compare.seek(to: 5)
        rig.compare.activate()
        #expect(rig.compare.alignment == .reps(a: 2, b: 2) && rig.compare.time == 5)
    }

    @Test func aSideWithANewVideoStartsAfresh() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.setAlignment(.reps(a: 2, b: 2))
        rig.compare.nudge(frames: 2)
        rig.compare.seek(to: 5)
        rig.b.tearDown()
        #expect(!rig.compare.canControl)
        rig.b.load(session: Fixtures.session(url: rig.fileB))
        await rig.b.waitForPendingBuild()
        #expect(rig.compare.alignment == .reps(a: 1, b: 1) && rig.compare.nudgeFrames == 0)
        #expect(rig.compare.time == 0 && close(rig.playerA.lastSeek, 0))
    }

    /// With B leading, a nudge moves A's start on the shared clock: A must still stay on its frame.
    @Test func nudgeKeepsAOnItsFrameWhenBLeads() async throws {
        let rig = try await Rig(markersA: [marker(1, 1)], markersB: [marker(1, 3)])
        defer { rig.clean() }
        rig.compare.seek(to: 4)
        try #require(close(rig.playerA.lastSeek, 2) && close(rig.playerB.lastSeek, 4))
        rig.compare.nudge(frames: 3)
        #expect(close(rig.playerA.lastSeek, 2))
        #expect(close(rig.playerB.lastSeek, 4 + 3 * ComparePlaybackModel.frameDuration))
        rig.compare.nudge(frames: -3)
        #expect(close(rig.compare.time, 4) && close(rig.playerB.lastSeek, 4))
    }

    @Test func aNudgeWhilePlayingPlaysOnInSync() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.play()
        rig.advance(to: 101.1)
        rig.compare.nudge(frames: 3)
        #expect(rig.compare.isPlaying && close(rig.compare.time, 6))
        #expect(close(rig.playerA.lastSeek, 6) && close(rig.playerB.lastSeek, 4.1))
        #expect(close(rig.playerA.hostStarts.last, 101.2) && close(rig.playerB.hostStarts.last, 101.2))
    }

    @Test func pausingBringsASideThatDriftedBack() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.play()
        let (seeksA, seeksB) = (rig.playerA.seeks.count, rig.playerB.seeks.count)
        rig.clock.now = 101.1
        rig.playerA.now = CMTime(seconds: 6.005, preferredTimescale: 1000)
        rig.playerB.now = CMTime(seconds: 4.2, preferredTimescale: 1000)
        rig.compare.pause()
        #expect(rig.playerA.seeks.count == seeksA, "A is on the right frame: no visible jump")
        #expect(rig.playerB.seeks.count == seeksB + 1 && close(rig.playerB.lastSeek, 4))
    }

    @Test func seekingToTheEndWhilePlayingStopsThere() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.compare.seek(to: 10)
        #expect(!rig.compare.isPlaying && rig.compare.time == 10)
        #expect(close(rig.playerA.lastSeek, 10) && close(rig.playerB.lastSeek, 6))
    }

    /// Nothing plays the longer side's part, so no tick would ever end it.
    @Test func withTheLongerSideUnavailableTheShorterOneStillEnds() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.playerA.reportItemFailed()
        #expect(rig.compare.timeline.duration == 6)
        #expect(rig.compare.hold(.a) == nil)
        rig.compare.play()
        rig.clock.now = 106.05
        rig.playerB.now = CMTime(seconds: 6, preferredTimescale: 600)
        rig.playerB.finishPlaying()
        #expect(!rig.compare.isPlaying && rig.compare.time == 6)
    }

    /// The app was suspended: the host clock ran on, the players did not.
    @Test func aLateSystemPauseUsesThePlayersMoment() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.play()
        rig.clock.now = 900
        rig.playerA.now = CMTime(seconds: 3, preferredTimescale: 600)
        rig.playerA.reportPlaybackState(isPlaying: false)
        #expect(!rig.compare.isPlaying && !rig.b.isPlaying)
        #expect(close(rig.compare.time, 3) && close(rig.playerB.lastSeek, 1))
    }

    @Test func aSideNeverStartsAlone() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.playerB.reportPlaybackState(isPlaying: true)
        #expect(!rig.compare.isPlaying && !rig.b.isPlaying)
    }

    @Test func missingRepsAreIgnored() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.seek(to: 5)
        rig.compare.play()
        rig.compare.setAlignment(.reps(a: 9, b: 1))
        rig.compare.jump(a: nil, b: nil)
        rig.compare.jump(a: 9, b: nil)
        #expect(rig.compare.isPlaying && rig.compare.alignment == .reps(a: 1, b: 1))
        #expect(rig.playerA.hostStarts.count == 1)
    }

    /// The screen can drop the old transport after the new one has taken the sides over.
    @Test func deactivatingAnOldTransportAgainLeavesTheNewOneConnected() async throws {
        let rig = try await Rig()
        defer { rig.clean() }
        rig.compare.deactivate()
        let next = ComparePlaybackModel(a: rig.b, b: rig.a)
        next.activate()
        rig.compare.deactivate()
        #expect(rig.a.onTimeUpdate != nil && rig.b.onStateChange != nil)
        next.deactivate()
    }
}
