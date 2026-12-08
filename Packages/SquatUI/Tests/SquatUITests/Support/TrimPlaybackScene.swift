import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// T3 test scene: one lifter doing two sets with a long rest, so the analyser trims the clip into two windows
/// (about 0.53...12.47 s and 13.53...25.47 s analysed time, a 1 s trimmed gap between them, 0.5 s of trimmed
/// lead-in). The player timeline is the analysed time + `originalStart`.
@MainActor
struct TrimPlaybackScene {
    static let originalStart = 0.5

    let url: URL
    let session: AnalysisSession
    /// The reference map, built straight from `PlaybackTimeMap.make` (NOT through the helper under test).
    let map: PlaybackTimeMap
    /// The real overlay timeline for the session (trimmed frames included).
    let timeline: OverlayTimeline
    let windows: [ClosedRange<TimeInterval>]

    init(url: URL, depths: [Double] = [0.4, 0.4], rest: Double = 10, holdBefore: Double = 5, holdAfter: Double = 5) throws {
        var lifter = SyntheticLifter()
        lifter.depths = depths; lifter.rest = rest; lifter.holdBefore = holdBefore; lifter.holdAfter = holdAfter
        var session = SyntheticScene.session(SyntheticScene.candidates([lifter], originalStart: Self.originalStart))
        session.videoURL = url
        self.url = url
        self.session = session
        self.windows = session.report.diagnostics.analysisWindows
        self.map = PlaybackTimeMap.make(
            windows: windows, times: session.candidates.times, timeOffset: session.candidates.originalStartTime)
        guard case .ready(let t) = OverlayTimelineBuilder.build(session: session) else {
            throw SceneError.buildNotReady
        }
        self.timeline = t
    }

    enum SceneError: Error { case buildNotReady }

    /// Source (player) time of an analysed time.
    func source(_ analysed: TimeInterval) -> TimeInterval { analysed + Self.originalStart }
    /// Display time of an analysed time that is inside a segment.
    func display(ofAnalysed analysed: TimeInterval) -> TimeInterval { map.displayTime(forSource: source(analysed))! }

    /// The first / last analysed frame time of window `k`.
    func firstFrame(ofWindow k: Int) -> TimeInterval { windows[k].lowerBound }
    func lastFrame(ofWindow k: Int) -> TimeInterval { windows[k].upperBound }

    /// A model over a FakePlayer whose build returns `timeline` (or `override`).
    func makeModel(
        timeline override: OverlayTimeline? = nil, assetDuration: TimeInterval? = nil
    ) -> (PlaybackModel, FakePlayer, BuildProbe) {
        let player = FakePlayer()
        player.durationFallback = assetDuration
        let probe = BuildProbe(.ready(override ?? timeline))
        return (PlaybackModel(player: player, buildTimeline: probe.closure), player, probe)
    }

    /// Loads `session` (or `savedSegments`) and waits for `.ready`.
    func loadReady(
        _ model: PlaybackModel, session other: AnalysisSession? = nil, savedSegments: [Range<TimeInterval>]? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        if let savedSegments {
            model.load(session: other ?? session, savedSegments: savedSegments)
        } else {
            model.load(session: other ?? session)
        }
        let ok = await waitForPlayback(model, "ready", sourceLocation: sourceLocation) { $0.isReady }
        try #require(ok, "setup: model never became ready", sourceLocation: sourceLocation)
    }
}

/// Test file on disk for the scene (`PlaybackModel` only checks that it exists).
@MainActor
func makeTrimScene(
    depths: [Double] = [0.4, 0.4], rest: Double = 10, holdBefore: Double = 5, holdAfter: Double = 5
) throws -> TrimPlaybackScene {
    try TrimPlaybackScene(url: try makeVideoFile(), depths: depths, rest: rest, holdBefore: holdBefore, holdAfter: holdAfter)
}

/// The seconds of a `CMTime` (nil for non-numeric).
func secondsOf(_ t: CMTime) -> Double { t.seconds }

extension FakePlayer {
    /// The plain-file reload that a scope switch performs after `index` recorded calls: either
    /// `load(url:segments: [], startingAt:)` or `load(url:)` followed by a seek. Returns its start time.
    func plainReload(after index: Int, url: URL) -> TimeInterval? {
        let added = Array(calls.dropFirst(index))
        for (i, call) in added.enumerated() {
            switch call {
            case let .loadSegments(u, segments, v, s) where u == url && segments.isEmpty:
                return Double(v) / Double(s)
            case .load(let u) where u == url:
                for later in added.dropFirst(i + 1) {
                    if case let .seek(v, s, _, _) = later { return Double(v) / Double(s) }
                }
                return 0
            default: continue
            }
        }
        return nil
    }

    /// The trimmed reload after `index` recorded calls: (segments, start).
    func trimmedReload(after index: Int) -> (segments: [Range<TimeInterval>], start: TimeInterval)? {
        for call in calls.dropFirst(index) {
            if case let .loadSegments(_, segments, v, s) = call, !segments.isEmpty {
                return (segments, Double(v) / Double(s))
            }
        }
        return nil
    }

    func didPlay(after index: Int) -> Bool { calls.dropFirst(index).contains(.play) }
}
