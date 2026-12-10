import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// P2b engineer tests: `ScoutBridge` (full-rate bridges where the scout's stride splits a track) and the focus
/// stage's reuse of the scout's plain detections.
///
/// The split case (IMG_7327 at 6.7-8.9 s in miniature): the lifter stands, is seen only on scattered frames for
/// ~2.7 s while moving sideways (full rate: hops of 0.9 s, under `maxGapSeconds`, so one track; every 3rd frame:
/// none of the scattered frames, a 2.8 s gap, and the move is too far to stitch), then squats.

private let fps = 30.0
private let frames = 1800   // 60 s, scouted by default

/// The lifter: visible on frames 0...269, then only on 296 and 323 (not multiples of 3: never scout frames), then
/// from 350 on; walks 0.7 widths to the right over 9.0...11.6 s; squats at ~24 s.
private func splitLifter() -> SyntheticCrowd {
    var lifter = SyntheticCrowd.Person.squatter(
        cx: 0.12, depths: [0.4, 0.4], repDuration: 2.5, holdBefore: 24, rest: 0.6, hipKneeConfidence: nil)
    lifter.dropouts = [270...295, 297...322, 324...349]
    lifter.walkout = (start: 9.0, duration: 2.6, dx: 0.7)
    return SyntheticCrowd(people: [lifter], frameCount: frames, fps: fps, aspect: 320.0 / 180.0)
}

/// Every `stride`-th frame of `set` (index 0, stride, 2*stride, ...), as the scout decodes it.
private func thinned(_ set: CandidateSet, stride: Int = ScoutPlan.scoutStride) -> CandidateSet {
    let kept = Array(Swift.stride(from: 0, to: set.times.count, by: stride))
    return CandidateSet(
        times: kept.map { set.times[$0] }, candidates: kept.map { set.candidates[$0] },
        imageAspectRatio: set.imageAspectRatio, originalStartTime: set.originalStartTime)
}

/// `scout` with the full-rate frames of `full` inside `ranges` (what the pipeline builds before planning).
private func bridged(_ scout: CandidateSet, full: CandidateSet, ranges: [ClosedRange<TimeInterval>]) -> CandidateSet {
    ScoutMerge.merge(scout: scout, ranges: ranges, focusPlain: full, focusMirrored: nil).set
}

/// Tracks with at least 3 detections (strays aside), as (first time, last time).
private func spans(_ set: CandidateSet) -> [(TimeInterval, TimeInterval)] {
    SubjectTracking.link(set).filter { $0.detections.count >= 3 }.map { track in
        let f = track.frameIndices
        return (set.times[f.first!], set.times[f.last!])
    }
}

@Suite("Scout bridges (P2b)")
struct ScoutBridgeTests {
    @Test func theStrideSplitsTheLifterAndTheBridgeJoinsHimAgain() {
        let full = splitLifter().candidateSet()
        let scout = thinned(full)
        #expect(spans(full).count == 1, "full rate links one lifter: \(spans(full))")
        #expect(spans(scout).count == 2, "premise: the scout splits him: \(spans(scout))")

        let ranges = ScoutBridge.ranges(scout: scout)
        let gap = (267.0 / fps)...(351.0 / fps)   // last scout frame before, first after
        #expect(ranges.contains { $0.lowerBound <= gap.lowerBound && $0.upperBound >= gap.upperBound }, "\(ranges)")
        let joined = spans(bridged(scout, full: full, ranges: ranges))
        #expect(joined.count == 1, "bridged scout links one lifter: \(joined)")
        #expect(joined.first.map { $0.0 < 0.1 && $0.1 > 59.8 } == true, "\(joined)")
        // Cheap: the bridges cover a few seconds, not the clip.
        let covered = ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        #expect(covered < 6, "bridged \(covered) s: \(ranges)")
    }

    @Test func aLifterSeenTheWholeClipNeedsNoBridge() {
        let lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.4, 0.4], repDuration: 2.5, holdBefore: 24, rest: 0.6, hipKneeConfidence: nil)
        let scout = thinned(SyntheticCrowd(people: [lifter], frameCount: frames, fps: fps, aspect: 320.0 / 180.0).candidateSet())
        #expect(ScoutBridge.ranges(scout: scout).isEmpty)
    }

    @Test func aLifterWhoEntersLateGetsAnEdgeBridgeBeforeHisStart() {
        var lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.4, 0.4], repDuration: 2.5, holdBefore: 24, rest: 0.6, hipKneeConfidence: nil)
        lifter.firstFrame = 600   // 20 s; stays to the end
        let scout = thinned(SyntheticCrowd(people: [lifter], frameCount: frames, fps: fps, aspect: 320.0 / 180.0).candidateSet())
        let ranges = ScoutBridge.ranges(scout: scout)
        let reach = SubjectTracking.Config().maxGapSeconds + 2 * (3 / fps)
        try? #require(ranges.count == 1, "\(ranges)")
        #expect(ranges.first.map { abs($0.lowerBound - (20 - reach)) < 1e-6 && abs($0.upperBound - 20) < 1e-6 } == true,
                "\(ranges)")
    }

    @Test func otherPeoplesEndsFarFromTheLifterAreNotBridged() {
        let lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.4, 0.4], repDuration: 2.5, holdBefore: 24, rest: 0.6, hipKneeConfidence: nil)
        var passerby = SyntheticCrowd.Person(behavior: .stationary, cx: 0.15, scale: 0.6)
        passerby.firstFrame = 1350; passerby.lastFrame = 1380   // 45-46 s, not eligible, no squat
        let crowd = SyntheticCrowd(people: [lifter, passerby], frameCount: frames, fps: fps, aspect: 320.0 / 180.0)
        let scout = thinned(crowd.candidateSet())
        #expect(spans(scout).count == 2, "premise: two people")
        #expect(ScoutBridge.ranges(scout: scout).isEmpty, "\(ScoutBridge.ranges(scout: scout))")
    }

    @Test func emptyOrSingleFrameSetsHaveNoBridges() {
        #expect(ScoutBridge.ranges(scout: CandidateSet(times: [], candidates: [], imageAspectRatio: 1)).isEmpty)
        #expect(ScoutBridge.ranges(scout: CandidateSet(times: [0], candidates: [[]], imageAspectRatio: 1)).isEmpty)
    }
}

// MARK: - Pipeline

private final class TimeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    var times: [TimeInterval] { lock.withLock { recorded } }
    func add(_ t: TimeInterval) { lock.withLock { recorded.append(t) } }
}

@Suite("Scout bridges in the pipeline (P2b)", .avExclusive, .serialized, .timeLimit(.minutes(5)))
struct ScoutBridgePipelineTests {
    @Test func scoutedRunKeepsTheSplitLifterAsOneTrackAndRunsPlainOncePerFrame() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frames, width: 320, height: 180)
        let perFrame = splitLifter().frames
        let plainLog = TimeLog(), mirroredLog = TimeLog()
        @Sendable func at(_ f: VideoFrame) -> [[Joint: Keypoint]] {
            let i = Int((f.time * fps).rounded())
            return perFrame.indices.contains(i) ? perFrame[i] : []
        }
        let plain: CandidateSource = { f in plainLog.add(f.time); return at(f) }
        let mirrored: CandidateSource = { f in mirroredLog.add(f.time); return at(f) }

        let outcome = Recorder<ScoutPlan.Outcome>()
        let decision = Recorder<PassDecision>()
        let scouted = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: plain, mirroredSource: mirrored, passDecision: { decision.append($0) },
            scoutOutcome: { outcome.append($0) })
        guard case let .focus(ranges)? = outcome.all.first else {
            Issue.record("expected a focus outcome: \(outcome.all)"); return
        }
        // The pass margin is a fraction of the clip's frames; scored on the focus frames only, it is scaled by
        // clip frames / focus frames (the passes count as equal outside the focus, where only plain ran).
        let focusFrames = (0..<frames).count { i in ranges.contains { $0.contains(Double(i) / fps) } }
        let expectedMargin = PassChooser.margin * Double(frames) / Double(focusFrames)
        #expect(decision.all.count == 1)
        #expect(decision.all.first.map { abs($0.margin - expectedMargin) < 1e-9 } == true,
                "margin \(String(describing: decision.all.first?.margin)) vs \(expectedMargin)")
        // Plain ran at most once per frame: the bridge and focus stages reuse the scout's (and bridges') detections.
        let plainTimes = plainLog.times
        #expect(Set(plainTimes.map { ($0 * fps).rounded() }).count == plainTimes.count, "a frame ran plain twice")
        #expect(!mirroredLog.times.isEmpty)

        let whole = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: { f in at(f) }, mirroredSource: { f in at(f) }, scoutConfig: nil)
        #expect(spans(scouted).count == spans(whole).count, "scouted \(spans(scouted)) vs whole \(spans(whole))")
        let analyzer = SquatAnalyzer()
        let x = PosePipeline.reportWithSelection(from: scouted, choice: .track(0), analyzer: analyzer).report.analysis
        let y = PosePipeline.reportWithSelection(from: whole, choice: .track(0), analyzer: analyzer).report.analysis
        #expect(!y.reps.isEmpty, "baseline sanity")
        #expect(x.reps.map(\.verdict) == y.reps.map(\.verdict))
        #expect(x.reps.count == y.reps.count
                && zip(x.reps, y.reps).allSatisfy { abs($0.bottomTime - $1.bottomTime) <= 0.15 },
                "\(x.reps.map(\.bottomTime)) vs \(y.reps.map(\.bottomTime))")
    }
}
