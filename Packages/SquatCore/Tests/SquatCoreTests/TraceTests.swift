import Foundation
import Testing
@testable import SquatCore

// MARK: - Helpers

private func squat(depths: [Double] = [0.4], _ configure: (inout SyntheticSquat) -> Void = { _ in }) -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = depths
    configure(&s)
    return s
}

private func traced(_ s: SyntheticSquat, _ a: SquatAnalyzer = SquatAnalyzer()) -> (result: AnalysisResult, trace: AnalysisTrace) {
    a.analyzeWithTrace(frames: s.frames(), imageAspectRatio: s.aspectRatio)
}

private func nearestIndex(_ trace: AnalysisTrace, time: TimeInterval) -> Int? {
    trace.frames.indices.min { abs(trace.frames[$0].time - time) < abs(trace.frames[$1].time - time) }
}

/// Collapses consecutive duplicates.
private func runs<T: Equatable>(_ xs: [T]) -> [T] {
    var out: [T] = []
    for x in xs where out.last != x { out.append(x) }
    return out
}

private let fixtures: [(String, SyntheticSquat)] = [
    ("perfect", squat(depths: [0.4])),
    ("shallow", squat(depths: [-0.2])),
    ("noisy", squat(depths: [0.4]) { $0.noiseSigma = 0.004; $0.seed = 7 }),
    ("occluded short", squat(depths: [0.4]) { $0.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 1.6...1.67)] }),
    ("occluded long", squat(depths: [0.4]) { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 2.25...2.75)] }),
    ("multi-rep", squat(depths: [0.4, -0.2, 0.3])),
    ("no reps", squat(depths: [])),
]

// MARK: - Trace contract

@Suite("Trace: does not change results")
struct TraceResultTests {
    @Test(arguments: fixtures.map(\.0))
    func resultEqualsAnalyze(name: String) throws {
        let s = try #require(fixtures.first { $0.0 == name }).1
        let a = SquatAnalyzer()
        let plain = a.analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
        #expect(a.analyzeWithTrace(frames: s.frames(), imageAspectRatio: s.aspectRatio).result == plain)
    }
}

@Suite("Trace: alignment and content")
struct TraceContentTests {
    @Test func framesAlignWithSortedDedupedInput() {
        let s = squat()
        let base = s.frames()
        // Reverse and duplicate a few timestamps.
        let messy = Array((base + base[10..<14]).reversed())
        let t = SquatAnalyzer().analyzeWithTrace(frames: messy, imageAspectRatio: s.aspectRatio).trace
        #expect(t.frames.count == base.count)
        #expect(t.frames.map(\.time) == base.map(\.time))
    }

    @Test func perfectSquatMetadata() throws {
        let s = squat(depths: [0.4])
        let (result, trace) = traced(s)
        #expect(trace.frames.count == s.frames().count)
        #expect(trace.sideUsed == result.sideUsed)
        #expect(trace.sideUsed != nil)
        // Standing hip y: the first frame is standing.
        let standingHip = try #require(s.frames().first?.keypoints[.leftHip]).y
        #expect(abs(trace.baselineY - standingHip) < 0.01)
        #expect(abs(trace.thighLength - SyntheticSquat.thigh) < 0.005)
        // minExcursion is the configured threshold (thigh lengths) in y units.
        #expect(abs(trace.minExcursion - SquatAnalyzer().configuration.minExcursion * trace.thighLength) < 1e-6)
    }

    @Test func perfectSquatPhasesAndDepth() throws {
        let s = squat(depths: [0.4])
        let (result, trace) = traced(s)
        let rep = try #require(result.reps.first)
        let b = try #require(nearestIndex(trace, time: rep.bottomTime))
        #expect(trace.frames[b].phase == .bottom)
        let d = try #require(trace.frames[b].depthD)
        #expect(abs(d - 0.4) <= 0.05)
        #expect(runs(trace.frames.map(\.phase)) == [.standing, .descent, .bottom, .ascent, .standing])
        // Raw joints are echoed; smoothed values exist for a clean squat.
        #expect(trace.frames[b].hip != nil && trace.frames[b].knee != nil && trace.frames[b].ankle != nil)
        #expect(trace.frames[b].smoothedHipY != nil && trace.frames[b].smoothedKneeY != nil && trace.frames[b].smoothedAnkleY != nil)
        #expect(trace.frames.allSatisfy { !$0.isHole })
    }

    @Test func repIndexSetExactlyInsideReps() {
        let (_, trace) = traced(squat(depths: [0.4]))
        for f in trace.frames {
            #expect((f.repIndex != nil) == (f.phase != .standing))
            if f.repIndex != nil { #expect(f.repIndex == 0) }
        }
    }

    @Test func multiRepIndicesInOrder() {
        let (result, trace) = traced(squat(depths: [0.4, -0.2, 0.3]))
        #expect(result.reps.count == 3)
        let seq = runs(trace.frames.compactMap(\.repIndex))
        #expect(seq == [0, 1, 2])
    }

    @Test func holeFramesHaveNoSmoothedValues() {
        let s = squat { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 1.2...1.9)] }
        let (_, trace) = traced(s)
        // Interior of the 0.7 s gap (more than the 0.2 s interpolation bound from either edge) must be a hole.
        let interior = trace.frames.filter { $0.time > 1.35 && $0.time < 1.75 }
        #expect(!interior.isEmpty)
        for f in interior {
            #expect(f.isHole)
            #expect(f.hip == nil && f.knee == nil && f.ankle == nil)
            #expect(f.smoothedHipY == nil && f.smoothedKneeY == nil && f.smoothedAnkleY == nil)
            #expect(f.depthD == nil)
        }
        // Frames well away from the gap are not holes.
        #expect(trace.frames.filter { $0.time < 1.0 || $0.time > 2.3 }.allSatisfy { !$0.isHole })
    }

    /// Depth-ever-below rule with a sustained dip: pass iff some run of consecutive qualifying frames
    /// (non-hole, raw hip and knee confidence >= validConfidence) all at d >= band holds for
    /// minDepthHoldFrames frames (at 30 fps that also meets minDepthHoldSeconds); fail iff the LARGEST
    /// qualifying depthD is <= -band. Not the bottom frame's depthD any more. (Rewritten from the
    /// bottom-frame version; on these clean fixtures both give the same verdict.)
    @Test(arguments: [0.4, -0.3, 0.0, 0.02, 0.8])
    func verdictAgreesWithTraceDepth(depth: Double) throws {
        let s = squat(depths: [depth])
        let (result, trace) = traced(s)
        let rep = try #require(result.reps.first)
        let c = SquatAnalyzer().configuration
        func qualifies(_ f: FrameTrace) -> Bool {
            f.repIndex == 0 && !f.isHole
                && (f.hip?.confidence ?? 0) >= c.validConfidence && (f.knee?.confidence ?? 0) >= c.validConfidence
        }
        let d = try #require(trace.frames.filter(qualifies).compactMap(\.depthD).max())
        var run = 0, longest = 0
        for f in trace.frames {
            run = qualifies(f) && (f.depthD ?? -1) >= c.depthBand ? run + 1 : 0
            longest = max(longest, run)
        }
        let expected: DepthVerdict = longest >= c.minDepthHoldFrames ? .pass : (d <= -c.depthBand ? .fail : .uncertain)
        #expect(rep.verdict == expected)
    }

    @Test func degenerateInputs() {
        let a = SquatAnalyzer()
        let empty = a.analyzeWithTrace(frames: [], imageAspectRatio: 0.5625)
        #expect(empty.trace.frames.isEmpty)
        #expect(empty.result.reps.isEmpty)
        let one = Array(squat().frames().prefix(1))
        let r = a.analyzeWithTrace(frames: one, imageAspectRatio: 0.5625)
        #expect(r.result == a.analyze(frames: one, imageAspectRatio: 0.5625))
        #expect(r.result.reps.isEmpty)
        // Aligned 1:1 even when analysis bails out as insufficient data.
        #expect(r.trace.frames.count == 1)
        #expect(r.trace.frames.allSatisfy { $0.repIndex == nil && $0.phase == .standing })
    }

    @Test func deterministic() {
        let s = squat(depths: [0.4, 0.1]) { $0.noiseSigma = 0.003 }
        #expect(traced(s).trace == traced(s).trace)
        #expect(traced(s).result == traced(s).result)
    }
}

// MARK: - keyFrames()

private func hand(_ spec: [(FrameTrace.Phase, Int?, Bool)]) -> AnalysisTrace {
    AnalysisTrace(sideUsed: .left, thighLength: 0.24, baselineY: 0.5, minExcursion: 0.06,
        frames: spec.enumerated().map { i, s in
            FrameTrace(time: Double(i) * 0.1, isHole: s.2, phase: s.0, repIndex: s.1)
        })
}

@Suite("keyFrames")
struct KeyFrameTests {
    @Test func perfectSingleRepGivesFourFrames() throws {
        let (result, trace) = traced(squat(depths: [0.4]))
        let kf = trace.keyFrames()
        #expect(kf.map(\.reason) == [.standing, .descentStart, .bottom, .ascentEnd])
        #expect(kf.map(\.frameIndex) == kf.map(\.frameIndex).sorted())
        #expect(Set(kf.map(\.frameIndex)).count == 4)
        for k in kf { #expect(trace.frames[k.frameIndex].time == k.time) }
        let rep = try #require(result.reps.first)
        try #require(kf.count == 4, "expected exactly 4 key frames")
        #expect(abs(kf[2].time - rep.bottomTime) <= 0.1)
        #expect(trace.frames[kf[2].frameIndex].phase == .bottom)
        #expect(trace.frames[kf[0].frameIndex].phase == .standing && trace.frames[kf[0].frameIndex].repIndex == nil)
        #expect(kf[0].frameIndex < kf[1].frameIndex)
        #expect(trace.frames[kf[1].frameIndex].repIndex == 0 && trace.frames[kf[3].frameIndex].repIndex == 0)
        // descentStart is the first frame of the rep, ascentEnd the last.
        #expect(trace.frames.firstIndex { $0.repIndex == 0 } == kf[1].frameIndex)
        #expect(trace.frames.lastIndex { $0.repIndex == 0 } == kf[3].frameIndex)
    }

    @Test func fiveRepsGiveFifteenPlusOne() {
        let (result, trace) = traced(squat(depths: [0.4, 0.3, 0.35, 0.4, 0.3]))
        #expect(result.reps.count == 5)
        let kf = trace.keyFrames()
        #expect(kf.count == 16)
        #expect(kf.filter { $0.reason == .standing }.count == 1)
        for reason in [KeyFrameReason.descentStart, .bottom, .ascentEnd] {
            #expect(kf.filter { $0.reason == reason }.count == 5)
        }
        #expect(kf.map(\.frameIndex) == kf.map(\.frameIndex).sorted())
        #expect(kf.map(\.time) == kf.map(\.time).sorted())
    }

    @Test func noRepsOrStandingStillGivesEmpty() {
        #expect(traced(squat(depths: [])).trace.keyFrames().isEmpty)
        #expect(AnalysisTrace(sideUsed: nil, thighLength: 0, baselineY: 0, minExcursion: 0, frames: []).keyFrames().isEmpty)
        #expect(hand([(.standing, nil, false), (.standing, nil, false)]).keyFrames().isEmpty)
    }

    @Test func occlusionAtBottomIncludesHoleFrame() {
        let s = squat(depths: [0.4]) { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 2.25...2.75)] }
        let (result, trace) = traced(s)
        #expect(result.reps.count == 1)
        let kf = trace.keyFrames()
        let holes = kf.filter { $0.reason == .hole }
        #expect(!holes.isEmpty)
        for h in holes { #expect(trace.frames[h.frameIndex].isHole) }
        // Hole key frame is the FIRST frame of its contiguous run.
        for h in holes { #expect(h.frameIndex == 0 || !trace.frames[h.frameIndex - 1].isHole) }
    }

    @Test func deterministic() {
        let (_, t) = traced(squat(depths: [0.4, 0.3]))
        #expect(t.keyFrames() == t.keyFrames())
    }

    // Hand-built traces pin the exact rules.

    @Test func holeRunsFirstFrameOnlyAndBound() {
        // 0 standing, 1-2 descent(rep0), 3-4 hole in bottom, 5 ascent, 6 standing
        let t = hand([(.standing, nil, false), (.descent, 0, false), (.descent, 0, false),
                      (.bottom, 0, true), (.bottom, 0, true), (.ascent, 0, false), (.standing, nil, false)])
        let kf = t.keyFrames()
        #expect(kf.map(\.frameIndex) == [0, 1, 3, 5])
        #expect(kf.map(\.reason) == [.standing, .descentStart, .hole, .ascentEnd])
        #expect(kf.count <= 3 * 1 + 1 + 1)
    }

    @Test func holeNotNearAnyRepIsIgnored() {
        let t = hand([(.standing, nil, false), (.standing, nil, true), (.standing, nil, false), (.standing, nil, false)])
        #expect(t.keyFrames().isEmpty)
    }

    @Test func collisionKeepsSingleFrameByPriority() {
        // Rep of a single frame: descentStart == bottom == ascentEnd. Priority bottom > descentStart > ascentEnd > hole > standing.
        let t = hand([(.standing, nil, false), (.standing, nil, false), (.bottom, 0, false), (.standing, nil, false)])
        #expect(t.keyFrames() == [KeyFrame(frameIndex: 1, time: 0.1, reason: .standing),
                                  KeyFrame(frameIndex: 2, time: 0.2, reason: .bottom)])
        // A hole on the first rep frame collides with descentStart; descentStart wins.
        let u = hand([(.standing, nil, false), (.descent, 0, true), (.bottom, 0, false), (.ascent, 0, false), (.standing, nil, false)])
        let kf = u.keyFrames()
        #expect(kf.map(\.frameIndex) == [0, 1, 2, 3])
        #expect(kf.map(\.reason) == [.standing, .descentStart, .bottom, .ascentEnd])
    }
}
