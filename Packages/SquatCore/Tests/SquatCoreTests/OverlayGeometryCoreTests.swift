import Foundation
import Testing
@testable import SquatCore

// Milestone 4 (T2): shared pure overlay geometry in SquatCore, used by the debug PNGs and the playback overlay.
// Contract under test:
// - AnalysisTrace.depthLineY(at:configuration:) == smoothedKneeY + topOfKneeOffset * thighLength;
//   nil on a hole, on a missing smoothed knee and on an out-of-range index.
// - AnalysisTrace.repSpans(): one RepSpan per reported rep, keyed 0..<reps.count, spanning the first..last
//   trace frame of that repIndex; bottom = the rep's `.bottom` key frame.
// - SkeletonTopology.chain(side:) = shoulder, hip, knee, ankle of that side.

// MARK: - Helpers

private func squat(depths: [Double] = [0.4], _ configure: (inout SyntheticSquat) -> Void = { _ in }) -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = depths
    configure(&s)
    return s
}

private func config(offset: Double = 0) -> SquatAnalyzer.Configuration {
    var c = SquatAnalyzer.Configuration()
    c.topOfKneeOffset = offset
    return c
}

private func traced(_ s: SyntheticSquat, _ c: SquatAnalyzer.Configuration = config()) -> (result: AnalysisResult, trace: AnalysisTrace) {
    SquatAnalyzer(configuration: c).analyzeWithTrace(frames: s.frames(), imageAspectRatio: s.aspectRatio)
}

/// Largest gap between consecutive trace frames in the closed index range.
private func maxInterval(_ trace: AnalysisTrace, _ lo: Int, _ hi: Int) -> Double {
    let a = max(lo - 1, 0), b = min(hi + 1, trace.frames.count - 1)
    guard b > a else { return 0 }
    return (a..<b).map { trace.frames[$0 + 1].time - trace.frames[$0].time }.max() ?? 0
}

private let offsets: [Double] = [0, 0.1, -0.05]

// MARK: - depthLineY

@Suite("Overlay geometry: depthLineY")
struct DepthLineYTests {
    @Test(arguments: offsets)
    func equalsSmoothedKneePlusOffsetTimesThigh(offset: Double) throws {
        // A long full-body dropout yields hole frames too, so both branches are exercised.
        let s = squat { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 3.2...3.8)] }
        let c = config(offset: offset)
        let (_, trace) = traced(s, c)
        try #require(trace.thighLength > 0)
        var measured = 0, empty = 0
        var bad: [String] = []
        for (i, f) in trace.frames.enumerated() {
            let line = trace.depthLineY(at: i, configuration: c)
            if !f.isHole, let k = f.smoothedKneeY {
                measured += 1
                let want = k + offset * trace.thighLength
                if line == nil || abs(line! - want) >= 1e-12 { bad.append("frame \(i) t=\(f.time): \(String(describing: line)) != \(want)") }
            } else {
                empty += 1
                if line != nil { bad.append("frame \(i) (hole \(f.isHole), knee \(String(describing: f.smoothedKneeY))) must be nil") }
            }
        }
        #expect(measured > 100)
        #expect(empty > 0)
        #expect(bad.isEmpty, "\(bad.count) mismatches; first: \(bad.first ?? "")")
    }

    @Test func nilOnHoleEvenWhenSmoothedKneeIsPresent() throws {
        // Ankles missing for 0.7 s: interior frames are holes (ankle unmeasurable) yet keep a smoothed knee.
        let s = squat { $0.dropouts = [.init(joints: SyntheticSquat.ankleJoints, range: 1.2...1.9)] }
        let c = config(offset: 0.1)
        let (_, trace) = traced(s, c)
        let holesWithKnee = trace.frames.indices.filter { trace.frames[$0].isHole && trace.frames[$0].smoothedKneeY != nil }
        try #require(!holesWithKnee.isEmpty, "setup: expected hole frames that still have a smoothed knee")
        for i in holesWithKnee { #expect(trace.depthLineY(at: i, configuration: c) == nil, "hole frame \(i)") }
        // And the same trace does draw a line away from the hole.
        let ok = try #require(trace.frames.firstIndex { !$0.isHole && $0.smoothedKneeY != nil })
        #expect(trace.depthLineY(at: ok, configuration: c) != nil)
    }

    @Test func nilWhenSmoothedKneeMissing() {
        let s = squat { $0.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 1.2...1.9)] }
        let (_, trace) = traced(s)
        let noKnee = trace.frames.indices.filter { trace.frames[$0].smoothedKneeY == nil }
        #expect(!noKnee.isEmpty)
        for i in noKnee { #expect(trace.depthLineY(at: i, configuration: config()) == nil, "frame \(i)") }
    }

    @Test func handBuiltFrames() {
        let trace = AnalysisTrace(sideUsed: .left, thighLength: 0.2, baselineY: 0.6, minExcursion: 0.05, frames: [
            FrameTrace(time: 0, smoothedHipY: 0.5, smoothedKneeY: 0.4, depthD: -0.5, isHole: false),
            // Not a hole by flag, but no smoothed knee: nil (the line needs the smoothed knee).
            FrameTrace(time: 0.1, smoothedHipY: 0.5, smoothedKneeY: nil, isHole: false),
            // Hole with every smoothed value present: still nil.
            FrameTrace(time: 0.2, smoothedHipY: 0.5, smoothedKneeY: 0.4, isHole: true),
        ])
        let line0 = trace.depthLineY(at: 0, configuration: config())
        let line1 = trace.depthLineY(at: 0, configuration: config(offset: 0.1))
        #expect(line0 != nil && abs((line0 ?? .nan) - 0.4) < 1e-12)
        #expect(line1 != nil && abs((line1 ?? .nan) - 0.42) < 1e-12)
        #expect(trace.depthLineY(at: 1, configuration: config()) == nil)
        #expect(trace.depthLineY(at: 2, configuration: config()) == nil)
    }

    @Test func outOfRangeIndexIsNil() {
        let (_, trace) = traced(squat())
        #expect(!trace.frames.isEmpty)
        for i in [-1, trace.frames.count, trace.frames.count + 10, Int.min, Int.max] {
            #expect(trace.depthLineY(at: i, configuration: config()) == nil, "index \(i)")
        }
        let empty = SquatAnalyzer().analyzeWithTrace(frames: [], imageAspectRatio: 1).trace
        #expect(empty.depthLineY(at: 0, configuration: config()) == nil)
    }

    @Test(arguments: offsets)
    func lineMinusSmoothedHipOverThighEqualsDepthD(offset: Double) throws {
        let c = config(offset: offset)
        for s in [squat(depths: [0.4, -0.2, 0.03]), squat { $0.noiseSigma = 0.004; $0.seed = 11; $0.aspectRatio = 16.0 / 9.0 }] {
            let (_, trace) = traced(s, c)
            var checked = 0
            var bad: [String] = []
            for (i, f) in trace.frames.enumerated() where !f.isHole {
                guard let d = f.depthD, let hip = f.smoothedHipY else { continue }
                checked += 1
                guard let line = trace.depthLineY(at: i, configuration: c) else { bad.append("frame \(i): depthD \(d) but no line"); continue }
                let got = (line - hip) / trace.thighLength
                if abs(got - d) >= 1e-9 { bad.append("frame \(i): \(got) != depthD \(d)") }
            }
            #expect(checked > 100)
            #expect(bad.isEmpty, "offset \(offset): \(bad.count) mismatches; first: \(bad.first ?? "")")
        }
    }

    @Test func topOfKneeOffsetRaisesTheLineByOffsetThighs() throws {
        // Smoothed values do not depend on topOfKneeOffset, so the two traces share hips/knees.
        let s = squat(depths: [0.3])
        let (_, t0) = traced(s, config())
        let (_, t1) = traced(s, config(offset: 0.1))
        try #require(t0.frames.count == t1.frames.count)
        #expect(t0.thighLength == t1.thighLength)
        var checked = 0
        var bad: [Int] = []
        for i in t0.frames.indices {
            guard let a = t0.depthLineY(at: i, configuration: config()),
                  let b = t1.depthLineY(at: i, configuration: config(offset: 0.1)) else { continue }
            if !(abs((b - a) - 0.1 * t0.thighLength) < 1e-12 && b > a) { bad.append(i) }
            checked += 1
        }
        #expect(checked > 100, "expected lines on most frames, got \(checked)")
        #expect(bad.isEmpty, "frames where the 0.1 offset did not raise the line by 0.1 thigh: \(bad.prefix(10))")
    }
}

// MARK: - repSpans

@Suite("Overlay geometry: repSpans")
struct RepSpanTests {
    /// Every span property that must hold for any trace/result pair.
    private func checkSpans(_ result: AnalysisResult, _ trace: AnalysisTrace,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        let spans = trace.repSpans()
        #expect(Set(spans.keys) == Set(result.reps.indices), "keys must be 0..<reps.count", sourceLocation: sourceLocation)
        let bottoms = Dictionary(trace.keyFrames().filter { $0.reason == .bottom }.map { (trace.frames[$0.frameIndex].repIndex ?? -1, $0) },
                                 uniquingKeysWith: { a, _ in a })
        for (k, rep) in result.reps.enumerated() {
            guard let span = spans[k] else { continue }
            let first = trace.frames.firstIndex { $0.repIndex == k }
            let last = trace.frames.lastIndex { $0.repIndex == k }
            #expect(span.startFrameIndex == first && span.endFrameIndex == last, "rep \(k) frame range", sourceLocation: sourceLocation)
            if let first, let last {
                #expect(span.startTime == trace.frames[first].time, "rep \(k) start", sourceLocation: sourceLocation)
                #expect(span.endTime == trace.frames[last].time, "rep \(k) end", sourceLocation: sourceLocation)
                // Span frames vs the segment's interpolated boundaries: each end is at most one frame inside,
                // so (end - start) is in (duration - 2 dt, duration].
                let dt = maxInterval(trace, first, last)
                let len = span.endTime - span.startTime
                #expect(len <= rep.duration + 1e-9, "rep \(k): span \(len) > duration \(rep.duration)", sourceLocation: sourceLocation)
                #expect(len > rep.duration - 2 * dt, "rep \(k): span \(len) vs duration \(rep.duration), dt \(dt)", sourceLocation: sourceLocation)
            }
            #expect(span.startTime <= rep.bottomTime && rep.bottomTime <= span.endTime,
                    "rep \(k) bottomTime \(rep.bottomTime) outside [\(span.startTime), \(span.endTime)]", sourceLocation: sourceLocation)
            #expect(span.startTime < span.endTime, sourceLocation: sourceLocation)
            #expect(span.bottomFrameIndex == bottoms[k]?.frameIndex, "rep \(k) bottom frame", sourceLocation: sourceLocation)
            #expect(span.bottomTime == bottoms[k]?.time, "rep \(k) bottom time", sourceLocation: sourceLocation)
            if let b = span.bottomTime {
                #expect(span.startTime <= b && b <= span.endTime, sourceLocation: sourceLocation)
            }
        }
        let ordered = spans.keys.sorted().compactMap { spans[$0] }
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            #expect(a.endTime < b.startTime, "spans must be in time order and disjoint", sourceLocation: sourceLocation)
        }
    }

    @Test func singleRep() throws {
        let (result, trace) = traced(squat())
        try #require(result.reps.count == 1)
        checkSpans(result, trace)
        let span = try #require(trace.repSpans()[0])
        // Clean squat: the bottom key frame is the reported bottom.
        #expect(span.bottomTime == result.reps[0].bottomTime)
    }

    @Test func multipleReps() throws {
        let (result, trace) = traced(squat(depths: [0.4, -0.2, 0.3, 0.25, 0.5]))
        try #require(result.reps.count == 5)
        #expect(trace.repSpans().count == 5)
        checkSpans(result, trace)
    }

    @Test func spanIsWithinTwoFrameIntervalsOfDurationAtThirtyFPS() throws {
        // RepResult.duration is between the segment's INTERPOLATED boundary crossings; the span is between
        // the first and last FRAMES inside them, so each end can be up to one interval inside: the bound is
        // (duration - 2 dt, duration], not one interval (measured 0.062 s = 1.85 dt on rep 0 here).
        let dt = 1.0 / 30
        let (result, trace) = traced(squat(depths: [0.4, 0.2, -0.1]))
        try #require(result.reps.count == 3)
        let spans = trace.repSpans()
        for (k, rep) in result.reps.enumerated() {
            let span = try #require(spans[k])
            let len = span.endTime - span.startTime
            #expect(len <= rep.duration + 1e-9 && len > rep.duration - 2 * dt,
                    "rep \(k): span \(len) vs duration \(rep.duration)")        }
    }

    @Test(arguments: [UInt64(3), 9, 21])
    func variableFrameRateAndNoise(seed: UInt64) {
        let s = squat(depths: [0.4, 0.1]) {
            $0.timing = .variable(minFps: 20, maxFps: 60)
            $0.noiseSigma = 0.003
            $0.seed = seed
        }
        let (result, trace) = traced(s)
        #expect(result.reps.count == 2)
        checkSpans(result, trace)
    }

    @Test func occlusionAtTheBottom() {
        let s = squat { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 2.25...2.75)] }
        let (result, trace) = traced(s)
        #expect(result.reps.count == 1)
        checkSpans(result, trace)
    }

    @Test func kneeBendDroppedRepsAreAbsentAndSurvivorsContiguous() throws {
        // Bob, squat, bob, squat, bob: only the two squats are reported (indices 0 and 1).
        var s = SyntheticSquat()
        s.depths = [0, 0.3, 0, 0.25, 0]
        s.bobs = [0: 0.45, 2: 0.45, 4: 0.45]
        let (result, trace) = traced(s)
        try #require(result.reps.count == 2)
        let spans = trace.repSpans()
        #expect(spans.keys.sorted() == [0, 1])
        checkSpans(result, trace)
        let truth = s.truth
        let s0 = try #require(spans[0]), s1 = try #require(spans[1])
        #expect(s0.startTime <= truth[1].bottomTime && truth[1].bottomTime <= s0.endTime)
        #expect(s1.startTime <= truth[3].bottomTime && truth[3].bottomTime <= s1.endTime)
        // No span covers any bob's bottom.
        for b in [0, 2, 4] {
            for span in spans.values {
                #expect(!(span.startTime...span.endTime).contains(truth[b].bottomTime), "bob \(b) is inside a span")
            }
        }
    }

    @Test func allRepsDroppedGivesNoSpans() {
        var s = SyntheticSquat()
        s.depths = [0, 0]
        s.bobs = [0: 0.45, 1: 0.45]
        let (result, trace) = traced(s)
        #expect(result.reps.isEmpty)
        #expect(trace.repSpans().isEmpty)
    }

    @Test func noRepsStandingStillAndInsufficientData() {
        #expect(traced(squat(depths: [])).trace.repSpans().isEmpty)
        #expect(SquatAnalyzer().analyzeWithTrace(frames: [], imageAspectRatio: 1).trace.repSpans().isEmpty)
        let few = Array(squat().frames().prefix(3))
        #expect(SquatAnalyzer().analyzeWithTrace(frames: few, imageAspectRatio: 9.0 / 16.0).trace.repSpans().isEmpty)
    }

    @Test func handBuiltBottomIsLowestNonHoleBottomFrameOrNil() throws {
        func f(_ i: Int, _ phase: FrameTrace.Phase, _ rep: Int?, hip: Double? = nil, hole: Bool = false) -> FrameTrace {
            FrameTrace(time: Double(i) * 0.1, smoothedHipY: hip, isHole: hole, phase: phase, repIndex: rep)
        }
        let trace = AnalysisTrace(sideUsed: .left, thighLength: 0.24, baselineY: 0.5, minExcursion: 0.06, frames: [
            f(0, .standing, nil, hip: 0.5),
            f(1, .descent, 0, hip: 0.45),
            f(2, .bottom, 0, hip: 0.31),
            f(3, .bottom, 0, hip: 0.30),     // lowest
            f(4, .bottom, 0, hip: 0.30),     // tie: earliest wins
            f(5, .bottom, 0, hip: 0.10, hole: true), // lower but a hole: never the bottom
            f(6, .ascent, 0, hip: 0.45),
            f(7, .standing, nil, hip: 0.5),
            f(8, .descent, 1, hip: 0.45),
            f(9, .bottom, 1, hole: true),    // whole bottom phase is a hole
            f(10, .bottom, 1, hole: true),
            f(11, .ascent, 1, hip: 0.45),
        ])
        let spans = trace.repSpans()
        #expect(spans.keys.sorted() == [0, 1])
        let a = try #require(spans[0]), b = try #require(spans[1])
        let t = trace.frames.map(\.time)
        #expect(a == RepSpan(startTime: t[1], bottomTime: t[3], endTime: t[6], startFrameIndex: 1, bottomFrameIndex: 3, endFrameIndex: 6))
        #expect(b == RepSpan(startTime: t[8], bottomTime: nil, endTime: t[11], startFrameIndex: 8, bottomFrameIndex: nil, endFrameIndex: 11))
    }

    @Test func deterministic() {
        let s = squat(depths: [0.4, 0.2]) { $0.noiseSigma = 0.004; $0.seed = 5 }
        #expect(traced(s).trace.repSpans() == traced(s).trace.repSpans())
    }
}

// MARK: - SkeletonTopology

@Suite("Overlay geometry: SkeletonTopology")
struct SkeletonTopologyTests {
    @Test func leftChain() {
        #expect(SkeletonTopology.chain(side: .left) == [.leftShoulder, .leftHip, .leftKnee, .leftAnkle])
    }

    @Test func rightChain() {
        #expect(SkeletonTopology.chain(side: .right) == [.rightShoulder, .rightHip, .rightKnee, .rightAnkle])
    }
}
