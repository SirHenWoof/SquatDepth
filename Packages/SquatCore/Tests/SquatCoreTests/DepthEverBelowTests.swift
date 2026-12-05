import Foundation
import Testing
@testable import SquatCore

// Rule under test ("depth ever below" with a SUSTAINED dip, user-approved):
// - d = (kneeReferenceY - smoothedHipY) / thighLength (the `FrameTrace.depthD` formula), d > 0 = hip below.
// - A rep frame QUALIFIES when it lies in the rep span (the frames whose trace `repIndex` is the rep),
//   is not a hole, and the RAW measured-side hip and knee are both valid (finite, confidence >=
//   `validConfidence`). Interpolated (gap-filled) or weak frames never decide.
// - A SUSTAINED RUN is a maximal sequence of consecutive trace frames of the rep, every one qualifying
//   with d >= depthBand (any non-qualifying frame or any d < depthBand ends the run).
// - Depth basis: PASS iff some run has >= `minDepthHoldFrames` frames (default 3) AND
//   (last.time - first.time) + medianInterval >= `minDepthHoldSeconds` - 1e-9 (default 0.1 s), where
//   medianInterval is the median gap between consecutive analysed (sorted, de-duplicated) frames of the
//   whole clip (3 frames at 30 fps = 0.1 s). Else FAIL iff max qualifying d <= -depthBand. Else UNCERTAIN
//   (brief 1-2 frame dips, best depth inside the band, no qualifying frame).
// - Every existing uncertainty gate still forces uncertain (valid fraction, hole within the reach of the
//   LOWEST-HIP bottom (kept even when the decisive frames are elsewhere), unmeasurable bottom).
//   Truncation forces uncertain only when the basis is not pass (see TruncatedDepthTests). Rep confidence
//   (minRepConfidence) forces uncertain only when the basis is not pass (see PassBasisConfidenceGateTests).
// - depthTime (from the depth basis, BEFORE gates): basis pass -> time of the FIRST frame of the earliest
//   run that meets both thresholds; otherwise -> time of the max-d qualifying frame (earliest on ties);
//   nil iff no frame qualifies.
// - bottomTime, minHipKneeAnkleAngleDegrees, duration and the knee-bend rule stay on the lowest-hip frame.

// MARK: - Hand-built frames

private let fps = 30.0

private func piecewise(_ keys: [(t: Double, y: Double)], _ t: Double) -> Double {
    if t <= keys[0].t { return keys[0].y }
    for i in 1..<keys.count where t <= keys[i].t {
        let a = keys[i - 1], b = keys[i]
        return a.y + (b.y - a.y) * (t - a.t) / (b.t - a.t)
    }
    return keys[keys.count - 1].y
}

/// Left-side-only side view at `rate` fps (default 30), aspect 1: hip x 0.3, knee x 0.5, ankle fixed at (0.5, 0.1).
/// `edit` may rewrite the keypoints of frame `index` (time `index / rate`).
private func handFrames(
    hip: [(t: Double, y: Double)], knee: [(t: Double, y: Double)], end: Double = 5, rate: Double = fps,
    edit: (_ index: Int, _ time: Double, _ kps: inout [Joint: Keypoint]) -> Void = { _, _, _ in }
) -> [PoseFrame] {
    (0...Int((end * rate).rounded())).map { k in
        let t = Double(k) / rate
        var kps: [Joint: Keypoint] = [
            .leftHip: Keypoint(x: 0.3, y: piecewise(hip, t), confidence: 0.9),
            .leftKnee: Keypoint(x: 0.5, y: piecewise(knee, t), confidence: 0.9),
            .leftAnkle: Keypoint(x: 0.5, y: 0.1, confidence: 0.9),
        ]
        edit(k, t, &kps)
        return PoseFrame(time: t, keypoints: kps)
    }
}

/// One rep whose deepest hip-vs-knee moment is a STRETCH that excludes the lowest-hip frame.
///
/// Hip (y): 0.70 standing until 1.0 s, down to `kneeY - gap` by 1.6 s, flat through 2.2 s (the stretch),
/// down to its LOWEST 0.46 at 2.6 s, back to 0.70 by 3.4 s. Knee: 0.55, except it drops to 0.40 over
/// 2.2-2.45 s, stays there through 2.75 s and returns to 0.55 by 3.4 s. So in the stretch the hip is
/// `gap` (y units) below the knee, while at the lowest hip it is 0.06 ABOVE the knee (d about -0.25):
/// the old bottom-frame rule says fail. Bottom hip-knee-ankle angle is about 107 degrees (kept).
private enum OffBottom {
    static let stretch: ClosedRange<Double> = 1.6...2.2
    /// Where d >= band when gap = 0.05: from late descent (about 1.47 s) to just after the stretch.
    static let belowKnee: ClosedRange<Double> = 1.4...2.3
    static let bottom: ClosedRange<Double> = 2.5...2.7
    static let kneeY = 0.55

    static func hip(gap: Double) -> [(t: Double, y: Double)] {
        [(0, 0.70), (1.0, 0.70), (1.6, kneeY - gap), (2.2, kneeY - gap), (2.6, 0.46), (3.4, 0.70), (1000, 0.70)]
    }
    static let knee: [(t: Double, y: Double)] = [(0, kneeY), (2.2, kneeY), (2.45, 0.40), (2.75, 0.40), (3.4, kneeY), (1000, kneeY)]

    static func frames(gap: Double, end: Double = 5, rate: Double = fps,
                       edit: (_ index: Int, _ time: Double, _ kps: inout [Joint: Keypoint]) -> Void = { _, _, _ in }) -> [PoseFrame] {
        handFrames(hip: hip(gap: gap), knee: knee, end: end, rate: rate, edit: edit)
    }
}

// MARK: - Analysis helpers

private struct Run {
    var result: AnalysisResult
    var trace: AnalysisTrace
    var configuration: SquatAnalyzer.Configuration
}

/// Runs `analyze` and `analyzeWithTrace`; checks they agree (contract 9) on every call.
private func analyze(_ frames: [PoseFrame], aspect: Double = 1,
                     _ c: SquatAnalyzer.Configuration = .init(),
                     sourceLocation: SourceLocation = #_sourceLocation) -> Run {
    let a = SquatAnalyzer(configuration: c)
    let plain = a.analyze(frames: frames, imageAspectRatio: aspect)
    let traced = a.analyzeWithTrace(frames: frames, imageAspectRatio: aspect)
    #expect(plain == traced.result, "analyze must equal analyzeWithTrace.result", sourceLocation: sourceLocation)
    return Run(result: plain, trace: traced.trace, configuration: c)
}

private func analyze(_ s: SyntheticSquat, _ c: SquatAnalyzer.Configuration = .init(),
                     sourceLocation: SourceLocation = #_sourceLocation) -> Run {
    analyze(s.frames(), aspect: s.aspectRatio, c, sourceLocation: sourceLocation)
}

private func config(_ edit: (inout SquatAnalyzer.Configuration) -> Void) -> SquatAnalyzer.Configuration {
    var c = SquatAnalyzer.Configuration()
    edit(&c)
    return c
}

private func isValid(_ k: Keypoint?, _ c: SquatAnalyzer.Configuration) -> Bool {
    guard let k else { return false }
    return k.x.isFinite && k.y.isFinite && k.confidence.isFinite && k.confidence >= c.validConfidence
}

private func qualifies(_ f: FrameTrace, _ c: SquatAnalyzer.Configuration) -> Bool {
    !f.isHole && isValid(f.hip, c) && isValid(f.knee, c) && f.depthD != nil
}

/// The qualifying frame of rep `r` with the largest depthD (earliest on ties); nil if none qualifies.
private func reference(_ run: Run, rep r: Int) -> (d: Double, time: TimeInterval, index: Int)? {
    var best: (d: Double, time: TimeInterval, index: Int)?
    for (i, f) in run.trace.frames.enumerated() where f.repIndex == r && qualifies(f, run.configuration) {
        let d = f.depthD!
        if best == nil || d > best!.d { best = (d, f.time, i) }
    }
    return best
}

/// Median gap between consecutive analysed frames of the clip (0 with fewer than 2 frames).
private func medianInterval(_ trace: AnalysisTrace) -> Double {
    let gaps = zip(trace.frames, trace.frames.dropFirst()).map { $1.time - $0.time }.sorted()
    guard !gaps.isEmpty else { return 0 }
    let m = gaps.count / 2
    return gaps.count % 2 == 1 ? gaps[m] : (gaps[m - 1] + gaps[m]) / 2
}

/// Sustained runs of rep `r`: maximal consecutive trace frames, all qualifying with d >= depthBand.
private func sustainedRuns(_ run: Run, rep r: Int) -> [ClosedRange<Int>] {
    let c = run.configuration
    var runs: [ClosedRange<Int>] = []
    var start: Int?
    let frames = run.trace.frames
    for i in frames.indices {
        let f = frames[i]
        let inRun = f.repIndex == r && qualifies(f, c) && f.depthD! >= c.depthBand
        if inRun { if start == nil { start = i } } else if let s0 = start { runs.append(s0...(i - 1)); start = nil }
    }
    if let s0 = start { runs.append(s0...(frames.count - 1)) }
    return runs
}

/// Reference implementation of the full depth basis (no uncertainty gates): verdict and depthTime.
private func expected(_ run: Run, rep r: Int) -> (verdict: DepthVerdict, depthTime: TimeInterval?) {
    let c = run.configuration
    let frames = run.trace.frames
    let dt = medianInterval(run.trace)
    let sustained = sustainedRuns(run, rep: r).first {
        $0.count >= c.minDepthHoldFrames
            && frames[$0.upperBound].time - frames[$0.lowerBound].time + dt >= c.minDepthHoldSeconds - 1e-9
    }
    if let s0 = sustained { return (.pass, frames[s0.lowerBound].time) }
    guard let best = reference(run, rep: r) else { return (.uncertain, nil) }
    return (best.d <= -c.depthBand ? .fail : .uncertain, best.time)
}

/// depthD on the trace frame at the rep's bottomTime (the frame the OLD rule judged).
private func bottomD(_ run: Run, rep r: Int = 0) -> Double? {
    let bt = run.result.reps[r].bottomTime
    return run.trace.frames.first { $0.time == bt }?.depthD
}

// MARK: - (1) Depth reached away from the lowest-hip frame

@Suite("Depth ever below: off-bottom depth")
struct DepthOffBottomTests {
    @Test func belowKneeStretchAwayFromBottomPasses() throws {
        let run = analyze(OffBottom.frames(gap: 0.05))
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let band = run.configuration.depthBand

        // Teeth: the lowest-hip frame is clearly above the knee, so the old rule said fail.
        let atBottom = try #require(bottomD(run))
        #expect(atBottom <= -band, "fixture: bottom-frame d \(atBottom) should be a clear fail")
        #expect(OffBottom.bottom.contains(rep.bottomTime), "bottomTime \(rep.bottomTime) stays on the lowest hip")

        #expect(rep.verdict == .pass)
        let dt = try #require(rep.depthTime, "depthTime must be set when a qualifying frame exists")
        #expect(OffBottom.belowKnee.contains(dt), "depthTime \(dt) must start the below-knee run")
        #expect(sustainedRuns(run, rep: 0).contains { $0.count >= 10 }, "fixture: the stretch is a long sustained run")
        #expect(abs(dt - rep.bottomTime) > 0.3)
        // Angle is still measured at the lowest-hip frame (about 107 degrees), not at the stretch (about 76).
        let angle = try #require(rep.minHipKneeAnkleAngleDegrees)
        #expect((100...115).contains(angle), "angle \(angle)")
    }

    @Test func depthTimeIsTheReferenceFrame() throws {
        let run = analyze(OffBottom.frames(gap: 0.05))
        let rep = try #require(run.result.reps.first)
        let exp = expected(run, rep: 0)
        #expect(exp.verdict == .pass)
        #expect(rep.depthTime == exp.depthTime, "pass: depthTime is the FIRST frame of the sustained run")
        #expect(rep.verdict == exp.verdict)
    }

    // (2) Best qualifying depth within the band.
    @Test(arguments: [0.0, 0.004, -0.004])
    func bestDepthInsideBandIsUncertain(gap: Double) throws {
        let run = analyze(OffBottom.frames(gap: gap))
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let atBottom = try #require(bottomD(run))
        #expect(atBottom <= -run.configuration.depthBand, "fixture: old rule said fail (bottom d \(atBottom))")
        let ref = try #require(reference(run, rep: 0))
        #expect(abs(ref.d) < run.configuration.depthBand, "fixture: best qualifying d \(ref.d) must be in the band")
        #expect(rep.verdict == .uncertain, "gap \(gap)")
        let dt = try #require(rep.depthTime)
        #expect(OffBottom.stretch.contains(dt), "depthTime \(dt)")
        #expect(dt == ref.time)
    }

    // (3) Above the knee throughout.
    @Test func aboveKneeThroughoutFails() throws {
        let run = analyze(OffBottom.frames(gap: -0.05))
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let ref = try #require(reference(run, rep: 0))
        #expect(ref.d <= -run.configuration.depthBand)
        #expect(rep.verdict == .fail)
        #expect(rep.depthTime == ref.time)
        #expect(rep.depthTime.map { OffBottom.stretch.contains($0) } == true, "max d is the (less shallow) stretch")
    }

    @Test(arguments: [-0.2, -0.3, -0.5])
    func shallowSyntheticSquatFails(depth: Double) throws {
        var s = SyntheticSquat()
        s.depths = [depth]
        let run = analyze(s)
        let rep = try #require(run.result.reps.first)
        #expect(rep.verdict == .fail)
        #expect(rep.depthTime != nil)
    }
}

// MARK: - (4) Safeguard: interpolated or weak frames never decide

@Suite("Depth ever below: only real measurements decide")
struct DepthQualifyingFrameTests {
    enum Bad: String, CaseIterable, Sendable { case hip, knee }
    enum Mode: String, CaseIterable, Sendable { case missing, weak }

    /// Frames 54...57 (1.8-1.9 s, inside the stretch). The stretch hip is 0.06 ABOVE the knee (gap -0.06),
    /// and the lowest-hip frame is above the knee too, so every real measurement says fail.
    /// On the bad frames one joint is gap-filled (missing, or present with confidence 0.1 and a raw value
    /// that would read deep), while the OTHER joint really moves so the gap-filled frame reads deep:
    /// - bad hip: knee really rises to 0.70 (hip interpolated at 0.61, d about +0.4).
    /// - bad knee: hip really drops to 0.48 (knee interpolated at 0.55, d about +0.3).
    static let badFrames = 54...57
    static let badTimes = (Double(badFrames.lowerBound) - 0.5) / fps...(Double(badFrames.upperBound) + 0.5) / fps

    static func frames(bad: Bad, mode: Mode) -> [PoseFrame] {
        OffBottom.frames(gap: -0.06) { i, _, kps in
            guard badFrames.contains(i) else { return }
            switch bad {
            case .hip:
                kps[.leftKnee]!.y = 0.70
                if mode == .missing { kps[.leftHip] = nil } else { kps[.leftHip] = Keypoint(x: 0.3, y: 0.40, confidence: 0.1) }
            case .knee:
                kps[.leftHip]!.y = 0.48
                if mode == .missing { kps[.leftKnee] = nil } else { kps[.leftKnee] = Keypoint(x: 0.5, y: 0.75, confidence: 0.1) }
            }
        }
    }

    /// Unsmoothed: the deep reading exists ONLY on the bad frames, so the verdict is exactly fail.
    @Test(arguments: Bad.allCases, Mode.allCases)
    func gapFilledDepthCannotPassUnsmoothed(bad: Bad, mode: Mode) throws {
        let c = config { $0.smoothingWindow = 0 }
        let run = analyze(Self.frames(bad: bad, mode: mode), c)
        try #require(run.result.reps.count == 1, "\(bad) \(mode)")
        let rep = run.result.reps[0]
        // Teeth: some in-rep, non-hole frame reads as a clear pass, all of them on bad frames.
        let deep = run.trace.frames.enumerated().filter { $0.element.repIndex == 0 && !$0.element.isHole && ($0.element.depthD ?? -1) >= c.depthBand }
        #expect(!deep.isEmpty, "fixture: a gap-filled frame must read deep")
        #expect(deep.allSatisfy { Self.badFrames.contains($0.offset) }, "fixture: only bad frames read deep")

        #expect(rep.verdict == .fail, "\(bad) \(mode)")
        let dt = try #require(rep.depthTime, "\(bad) \(mode)")
        #expect(!Self.badTimes.contains(dt), "depthTime \(dt) is a gap-filled frame (\(bad) \(mode))")
        #expect(dt == reference(run, rep: 0)?.time)
    }

    /// Default smoothing spreads part of the real spike onto neighbouring real frames; the verdict must
    /// follow the qualifying frames only, and never pass.
    @Test(arguments: Bad.allCases, Mode.allCases)
    func gapFilledDepthCannotPassSmoothed(bad: Bad, mode: Mode) throws {
        let run = analyze(Self.frames(bad: bad, mode: mode))
        try #require(run.result.reps.count == 1, "\(bad) \(mode)")
        let rep = run.result.reps[0]
        let ref = try #require(reference(run, rep: 0))
        #expect(ref.d < run.configuration.depthBand, "fixture: no qualifying frame reaches the band (\(ref.d))")
        let deep = run.trace.frames.filter { $0.repIndex == 0 && !$0.isHole && ($0.depthD ?? -1) >= run.configuration.depthBand }
        #expect(!deep.isEmpty, "fixture: a gap-filled frame must read deep")

        #expect(rep.verdict != .pass, "\(bad) \(mode)")
        #expect(rep.verdict == expected(run, rep: 0).verdict, "\(bad) \(mode)")
        let dt = try #require(rep.depthTime)
        #expect(!Self.badTimes.contains(dt), "depthTime \(dt) is a gap-filled frame")
        #expect(dt == expected(run, rep: 0).depthTime)
    }

    /// The lowest hip itself falls on frames whose knee is gap-filled (knee missing, hip really at 0.45,
    /// below the 0.46 bottom). The OLD rule judged that frame and passed; now it must not decide.
    @Test(arguments: Mode.allCases)
    func lowestHipOnGapFilledKneeCannotPass(mode: Mode) throws {
        let c = config { $0.smoothingWindow = 0 }
        let frames = OffBottom.frames(gap: -0.06) { i, _, kps in
            guard Self.badFrames.contains(i) else { return }
            kps[.leftHip]!.y = 0.45
            if mode == .missing { kps[.leftKnee] = nil } else { kps[.leftKnee] = Keypoint(x: 0.5, y: 0.75, confidence: 0.1) }
        }
        let run = analyze(frames, c)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(Self.badTimes.contains(rep.bottomTime), "fixture: bottom (lowest hip) is on a gap-filled frame")
        #expect((bottomD(run) ?? -1) >= c.depthBand, "fixture: old rule passed")
        #expect(rep.verdict == .fail, "\(mode)")
        let dt = try #require(rep.depthTime)
        #expect(!Self.badTimes.contains(dt))
    }

    /// Hole frames never decide, even when their raw hip and knee are valid: the ankle is missing for
    /// 1.75-2.1 s (0.35 s > maxInterpolationGap, so those frames are holes) while the hip really drops to
    /// 0.48 (d about +0.3). The hole is 0.5 s from the lowest hip, so the hole rule does not apply.
    @Test func holeFrameWithValidHipAndKneeCannotDecide() throws {
        let c = config { $0.smoothingWindow = 0 }
        let holeTimes = 1.75...2.1
        let frames = OffBottom.frames(gap: -0.06) { _, t, kps in
            guard holeTimes.contains(t) else { return }
            kps[.leftHip]!.y = 0.48
            kps[.leftAnkle] = nil
        }
        let run = analyze(frames, c)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let deep = run.trace.frames.filter { $0.repIndex == 0 && ($0.depthD ?? -1) >= c.depthBand }
        #expect(!deep.isEmpty && deep.allSatisfy(\.isHole), "fixture: only hole frames read deep")
        #expect(rep.confidence >= c.minRepConfidence, "fixture: no gate applies (\(rep.confidence))")
        #expect(rep.verdict == .fail)
        let dt = try #require(rep.depthTime)
        #expect(!holeTimes.contains(dt), "depthTime \(dt) is a hole frame")
    }

    /// A rep in which NO frame has both raw hip and knee valid (they alternate frame by frame, each
    /// gap-filled on the other's frames). Gates are disabled so only the depth rule decides.
    /// The old rule measured the interpolated bottom (fail here); now: uncertain with no depthTime.
    @Test func noQualifyingFrameIsUncertainWithNilDepthTime() throws {
        let c = config { $0.minValidFraction = 0; $0.minRepConfidence = 0 }
        // Long standing tail keeps side coverage above 0.6 despite the alternating rep.
        let frames = OffBottom.frames(gap: 0.05, end: 8) { i, t, kps in
            guard (0.9...3.6).contains(t) else { return }
            if i % 2 == 0 { kps[.leftKnee]!.confidence = 0.1 } else { kps[.leftHip]!.confidence = 0.1 }
        }
        let run = analyze(frames, c)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(reference(run, rep: 0) == nil, "fixture: no frame of the rep qualifies")
        #expect(run.trace.frames.filter { $0.repIndex == 0 }.allSatisfy { !$0.isHole }, "fixture: no holes")
        #expect(rep.verdict == .uncertain)
        #expect(rep.depthTime == nil)
    }
}

// MARK: - (5), (6) Existing uncertainty rules still force uncertain

@Suite("Depth ever below: uncertainty rules kept")
struct DepthUncertaintyRulesTests {
    /// Stretch bright and deep (dMax well past the band) but the bottom window is dim (0.35, valid but
    /// below minRepConfidence): rep confidence is still measured around the lowest hip.
    static func dimBottom() -> [PoseFrame] {
        OffBottom.frames(gap: 0.05) { _, t, kps in
            guard (2.4...2.8).contains(t) else { return }
            for j in kps.keys { kps[j]!.confidence = 0.35 }
        }
    }

    /// CHANGED (pass-basis confidence rule): was uncertain. The basis is pass (the bright 1.6-2.2 s stretch),
    /// so the dim bottom window no longer blocks it. The reported confidence is unchanged (< 0.5).
    @Test func lowConfidenceAtBottomWithPassBasisPasses() throws {
        let run = analyze(Self.dimBottom())
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(rep.confidence < run.configuration.minRepConfidence, "fixture: confidence \(rep.confidence)")
        let ref = try #require(reference(run, rep: 0))
        #expect(ref.d >= run.configuration.depthBand, "fixture: dMax \(ref.d) past the band")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(rep.verdict == .pass)
    }

    /// CHANGED (pass-basis confidence rule): was uncertain for depth 0.4. Every joint at 0.4 everywhere is
    /// still >= validConfidence, so every dip frame qualifies and the deep rep's basis is pass -> pass.
    /// Twins: the same dim set with a fail basis (-0.2) or a band basis (0.0) stays uncertain.
    @Test(arguments: [(0.4, DepthVerdict.pass, DepthVerdict.pass), (-0.2, .fail, .uncertain), (0.0, .uncertain, .uncertain)])
    func lowConfidenceEverywhere(depth: Double, basis: DepthVerdict, verdict: DepthVerdict) throws {
        var s = SyntheticSquat()
        s.depths = [depth]
        s.confidence = 0.4
        let run = analyze(s)
        let rep = try #require(run.result.reps.first)
        #expect(rep.confidence < run.configuration.minRepConfidence, "fixture: confidence \(rep.confidence)")
        #expect(expected(run, rep: 0).verdict == basis, "fixture: basis (depth \(depth))")
        #expect(rep.verdict == verdict, "depth \(depth)")
    }

    /// Contract choice (flagged): depthTime still reports the measured decisive frame when a gate forces
    /// uncertain. CHANGED fixture: the dim bottom no longer forces uncertain on a pass basis, so a hole
    /// next to the lowest hip (all joints missing 2.7-3.0 s) is the gate here.
    @Test func depthTimeIsReportedEvenWhenForcedUncertain() throws {
        let run = analyze(OffBottom.frames(gap: 0.05) { _, t, kps in
            if (2.7...3.0).contains(t) { kps = [:] }
        })
        let rep = try #require(run.result.reps.first)
        #expect(rep.verdict == .uncertain)
        let dt = try #require(rep.depthTime)
        #expect(OffBottom.belowKnee.contains(dt))
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(dt == expected(run, rep: 0).depthTime, "basis pass: first frame of the sustained run")
    }

    /// All joints missing 2.7-3.0 s (0.3 s > maxInterpolationGap: real holes), 0.1 s after the lowest hip.
    /// The decisive stretch (1.6-2.2 s) is far from the hole, yet the rep stays uncertain (rule kept).
    @Test func holeAdjacentToBottomForcesUncertainEvenIfDecisiveFrameIsElsewhere() throws {
        let frames = OffBottom.frames(gap: 0.05) { _, t, kps in
            if (2.7...3.0).contains(t) { kps = [:] }
        }
        let run = analyze(frames)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(run.trace.frames.contains { $0.isHole && $0.repIndex == 0 }, "fixture: holes inside the rep")
        #expect(rep.confidence >= run.configuration.minRepConfidence, "fixture: only the hole rule should bite (\(rep.confidence))")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(rep.verdict == .uncertain)
    }

    /// Control: the same hole moved into the early descent (1.15-1.45 s, more than holeReach from the
    /// bottom) does not force uncertain.
    @Test func holeFarFromBottomDoesNotForceUncertain() throws {
        let frames = OffBottom.frames(gap: 0.05) { _, t, kps in
            if (1.15...1.45).contains(t) { kps = [:] }
        }
        let run = analyze(frames)
        try #require(run.result.reps.count == 1)
        #expect(run.trace.frames.contains { $0.isHole && $0.repIndex == 0 }, "fixture: holes inside the rep")
        let rep = run.result.reps[0]
        #expect(rep.verdict == .pass)
        #expect(rep.depthTime.map { OffBottom.belowKnee.contains($0) && $0 > 1.45 } == true, "\(String(describing: rep.depthTime))")
    }

    /// Changed (truncation rule): reps scheduled at 1.0, 4.6, 8.2; the window cuts the first and last, but
    /// both cut reps keep their bottoms in the clip (basis pass), so they now pass (was uncertain).
    @Test func truncatedRepWithPassBasisPasses() throws {
        var s = SyntheticSquat()
        s.depths = [0.25, 0.25, 0.25]
        s.window = 1.9...10.3
        let run = analyze(s)
        let truncated = SegmentationReplay.truncatedFlags(run.result, run.trace, run.configuration)
        #expect(truncated == [true, false, true], "fixture: first and last reps truncated")
        #expect((0..<3).map { expected(run, rep: $0).verdict } == [.pass, .pass, .pass], "fixture: all bases pass")
        #expect(run.result.reps.map(\.verdict) == [.pass, .pass, .pass])
        #expect(run.result.reps.allSatisfy { $0.depthTime != nil })
    }

    /// Kept: the window starts after rep 1's bottom and ends before rep 3's, so what was seen of the cut
    /// reps is a fail basis; truncation still forces uncertain.
    @Test func truncatedRepWithoutPassBasisStaysUncertain() throws {
        var s = SyntheticSquat()
        s.depths = [0.25, 0.25, 0.25]
        s.window = 3.1...9.0
        let run = analyze(s)
        let truncated = SegmentationReplay.truncatedFlags(run.result, run.trace, run.configuration)
        #expect(truncated == [true, false, true], "fixture: first and last reps truncated")
        #expect(expected(run, rep: 0).verdict == .fail && expected(run, rep: 2).verdict == .fail, "fixture: cut reps fail basis")
        #expect(run.result.reps.map(\.verdict) == [.uncertain, .pass, .uncertain])
        #expect(run.result.reps.allSatisfy { $0.depthTime != nil })
    }

    @Test func lowValidFractionStaysUncertain() throws {
        var s = SyntheticSquat()
        s.dropouts = [.init(joints: SyntheticSquat.ankleJoints, range: 1.0...2.2)]
        let rep = try #require(analyze(s).result.reps.first)
        #expect(rep.verdict == .uncertain)
    }
}

// MARK: - (7) Old fixtures where the max coincides with the bottom keep their verdicts

@Suite("Depth ever below: bottom-coincident fixtures unchanged")
struct DepthBottomCoincidentTests {
    @Test(arguments: [0.8, 0.4, 0.25, 0.1, 0.05, 0.04, 0.02, 0.01, 0.0, -0.01, -0.02, -0.04, -0.05, -0.2, -0.5])
    func syntheticVerdictAndDepthTime(depth: Double) throws {
        var s = SyntheticSquat()
        s.depths = [depth]
        let run = analyze(s)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let band: DepthVerdict = depth >= 0.03 ? .pass : (depth <= -0.03 ? .fail : .uncertain)
        #expect(rep.verdict == band, "depth \(depth)")
        let dt = try #require(rep.depthTime, "depth \(depth)")
        let exp = expected(run, rep: 0)
        #expect(dt == exp.depthTime, "depth \(depth)")
        #expect(rep.verdict == exp.verdict, "depth \(depth)")
        if rep.verdict == .pass {
            // First frame of the sustained run around the bottom: at or before the bottom.
            #expect(dt <= rep.bottomTime && rep.bottomTime - dt <= 1.0, "depth \(depth): depthTime \(dt) vs bottom \(rep.bottomTime)")
        } else {
            #expect(abs(dt - rep.bottomTime) <= 0.1, "depth \(depth): depthTime \(dt) vs bottom \(rep.bottomTime)")
        }
    }

    @Test func multiRepMixedVerdicts() throws {
        var s = SyntheticSquat()
        s.depths = [0.25, -0.2, 0.3, 0.0]
        let run = analyze(s)
        try #require(run.result.reps.count == 4)
        #expect(run.result.reps.map(\.verdict) == [.pass, .fail, .pass, .uncertain])
        for (i, rep) in run.result.reps.enumerated() {
            let dt = try #require(rep.depthTime, "rep \(i)")
            #expect(dt <= rep.bottomTime + 0.1, "rep \(i)")
            #expect(dt == expected(run, rep: i).depthTime, "rep \(i)")
        }
    }

    @Test func depthTimeLiesInsideTheRepSpan() throws {
        var s = SyntheticSquat()
        s.depths = [0.4, -0.2, 0.3]
        let run = analyze(s)
        let spans = run.trace.repSpans()
        for (i, rep) in run.result.reps.enumerated() {
            let span = try #require(spans[i])
            let dt = try #require(rep.depthTime)
            #expect(span.startTime <= dt && dt <= span.endTime, "rep \(i)")
        }
    }
}

// MARK: - (8), (9) Determinism and analyze == analyzeWithTrace.result

private let contractFixtureNames = [
    "off-bottom pass", "off-bottom band", "off-bottom fail", "gap-filled hip", "weak knee", "dim bottom", "noisy multi-rep",
]

private func contractFixture(_ name: String) -> (frames: [PoseFrame], aspect: Double) {
    switch name {
    case "off-bottom pass": return (OffBottom.frames(gap: 0.05), 1)
    case "off-bottom band": return (OffBottom.frames(gap: 0.0), 1)
    case "off-bottom fail": return (OffBottom.frames(gap: -0.05), 1)
    case "gap-filled hip": return (DepthQualifyingFrameTests.frames(bad: .hip, mode: .missing), 1)
    case "weak knee": return (DepthQualifyingFrameTests.frames(bad: .knee, mode: .weak), 1)
    case "dim bottom": return (DepthUncertaintyRulesTests.dimBottom(), 1)
    default:
        var s = SyntheticSquat()
        s.depths = [0.3, 0.02, -0.2, 0.0]
        s.noiseSigma = 0.005
        s.seed = 9
        return (s.frames(), s.aspectRatio)
    }
}

@Suite("Depth ever below: determinism and trace contract")
struct DepthContractTests {
    @Test(arguments: contractFixtureNames)
    func deterministicAcrossRunsAndInputOrder(name: String) throws {
        let (frames, aspect) = contractFixture(name)
        let first = analyze(frames, aspect: aspect).result
        #expect(!first.reps.isEmpty, "\(name)")
        for _ in 0..<3 { #expect(analyze(frames, aspect: aspect).result == first, "\(name)") }
        var rng = SplitMix64(seed: 21)
        var shuffled = frames
        shuffled.shuffle(using: &rng)
        #expect(analyze(shuffled, aspect: aspect).result == first, "\(name): input order")
    }

    @Test(arguments: contractFixtureNames)
    func analyzeEqualsTracedResult(name: String) throws {
        let (frames, aspect) = contractFixture(name)
        let a = SquatAnalyzer()
        let plain = a.analyze(frames: frames, imageAspectRatio: aspect)
        let traced = a.analyzeWithTrace(frames: frames, imageAspectRatio: aspect)
        #expect(plain == traced.result, "\(name)")
        #expect(plain.reps.map(\.depthTime) == traced.result.reps.map(\.depthTime), "\(name)")
    }

    /// Every rep's verdict and depthTime equal the reference depth basis (clean fixtures: no gate applies).
    @Test(arguments: ["off-bottom pass", "off-bottom band", "off-bottom fail", "noisy multi-rep"])
    func matchesReferenceRule(name: String) throws {
        let (frames, aspect) = contractFixture(name)
        let run = analyze(frames, aspect: aspect)
        for (i, rep) in run.result.reps.enumerated() {
            let exp = expected(run, rep: i)
            #expect(rep.depthTime == exp.depthTime, "\(name) rep \(i)")
            #expect(rep.verdict == exp.verdict, "\(name) rep \(i)")
        }
    }

    @Test func repResultDepthTimeIsAdditive() {
        let a = RepResult(verdict: .pass, minHipKneeAnkleAngleDegrees: 80, bottomTime: 2, duration: 2, confidence: 0.9)
        #expect(a.depthTime == nil, "default is nil (existing call sites unchanged)")
        let b = RepResult(verdict: .pass, minHipKneeAnkleAngleDegrees: 80, bottomTime: 2, duration: 2, confidence: 0.9, depthTime: 1.5)
        #expect(b.depthTime == 1.5)
        #expect(a != b, "depthTime takes part in Equatable")
    }
}

// MARK: - Sustained dip (minDepthHoldFrames / minDepthHoldSeconds)

/// OffBottom with gap 0: the stretch hip sits exactly at the knee (d = 0, inside the band) and the lowest
/// hip is above the knee (d about -0.25), so without a dip the rep is uncertain. `count` consecutive frames
/// from 1.8 s have the hip 0.05 below the knee (d about +0.2). Unsmoothed, so frame counts are exact.
private enum Dip {
    static let unsmoothed = config { $0.smoothingWindow = 0 }
    static func start(_ rate: Double) -> Int { Int((1.8 * rate).rounded()) }
    static func time(_ offset: Int, _ rate: Double) -> TimeInterval { Double(start(rate) + offset) / rate }

    static func frames(count: Int, rate: Double = fps,
                       edit: (_ offset: Int, _ kps: inout [Joint: Keypoint]) -> Void = { _, _ in }) -> [PoseFrame] {
        let s0 = start(rate)
        return OffBottom.frames(gap: 0, rate: rate) { i, _, kps in
            guard (s0..<(s0 + count)).contains(i) else { return }
            kps[.leftHip]!.y = OffBottom.kneeY - 0.05
            edit(i - s0, &kps)
        }
    }

    static func rep(count: Int, rate: Double = fps, _ c: SquatAnalyzer.Configuration = unsmoothed,
                    edit: (_ offset: Int, _ kps: inout [Joint: Keypoint]) -> Void = { _, _ in },
                    sourceLocation: SourceLocation = #_sourceLocation) throws -> (rep: RepResult, run: Run) {
        let run = analyze(frames(count: count, rate: rate, edit: edit), c, sourceLocation: sourceLocation)
        try #require(run.result.reps.count == 1, sourceLocation: sourceLocation)
        let rep = run.result.reps[0]
        // Teeth: the dip frames are the only ones at or past the band; no gate applies.
        let deep = run.trace.frames.filter { $0.repIndex == 0 && ($0.depthD ?? -1) >= c.depthBand }
        #expect(deep.count == count, "fixture: \(deep.count) deep frames, wanted \(count)", sourceLocation: sourceLocation)
        #expect(rep.confidence >= c.minRepConfidence, "fixture: confidence \(rep.confidence)", sourceLocation: sourceLocation)
        #expect(rep.verdict == expected(run, rep: 0).verdict, "matches the reference basis", sourceLocation: sourceLocation)
        #expect(rep.depthTime == expected(run, rep: 0).depthTime, sourceLocation: sourceLocation)
        return (rep, run)
    }
}

@Suite("Depth ever below: sustained dip")
struct DepthSustainedDipTests {
    @Test func defaults() {
        let c = SquatAnalyzer.Configuration()
        #expect(c.minDepthHoldFrames == 3)
        #expect(c.minDepthHoldSeconds == 0.1)
    }

    @Test func noDipIsUncertain() throws {
        let run = analyze(Dip.frames(count: 0), Dip.unsmoothed)
        let rep = try #require(run.result.reps.first)
        #expect(rep.verdict == .uncertain)
    }

    /// 1-2 frames past the band at 30 fps: a brief dip is not depth. depthTime = the max-d frame
    /// (earliest on ties), i.e. the first dip frame.
    @Test(arguments: [1, 2])
    func briefDipAt30fpsIsUncertain(count: Int) throws {
        let (rep, _) = try Dip.rep(count: count)
        #expect(rep.verdict == .uncertain, "\(count) frames")
        #expect(rep.depthTime == Dip.time(0, fps))
    }

    /// Exactly 3 frames at 30 fps = (2/30) + 1/30 = 0.1 s: pass (both thresholds met at equality).
    @Test(arguments: [3, 4, 10])
    func threeOrMoreFramesAt30fpsPass(count: Int) throws {
        let (rep, _) = try Dip.rep(count: count)
        #expect(rep.verdict == .pass, "\(count) frames")
        #expect(rep.depthTime == Dip.time(0, fps), "pass: first frame of the run")
    }

    /// At 60 fps, 3 frames last only 0.05 s; 6 frames (5/60 + 1/60 = 0.1 s) are needed.
    @Test(arguments: [(3, DepthVerdict.uncertain), (5, .uncertain), (6, .pass), (8, .pass)])
    func sixtyFpsNeedsSixFrames(count: Int, verdict: DepthVerdict) throws {
        let (rep, run) = try Dip.rep(count: count, rate: 60)
        #expect(abs(medianInterval(run.trace) - 1.0 / 60) < 1e-9, "fixture: 60 fps")
        #expect(rep.verdict == verdict, "\(count) frames at 60 fps")
        #expect(rep.depthTime == Dip.time(0, 60))
    }

    /// At 10 fps, 2 frames last 0.2 s (time rule met) but are fewer than minDepthHoldFrames: not pass.
    @Test(arguments: [(2, DepthVerdict.uncertain), (3, .pass)])
    func tenFpsStillNeedsThreeFrames(count: Int, verdict: DepthVerdict) throws {
        let (rep, _) = try Dip.rep(count: count, rate: 10)
        #expect(rep.verdict == verdict, "\(count) frames at 10 fps")
    }

    enum Break: String, CaseIterable, Sendable { case weakHip, weakKnee, missingKnee, hole, shallow }

    /// 5 dip frames whose middle frame does not count: the run splits 2 + 2, so no pass.
    /// - weakHip / weakKnee: confidence 0.1 (gap-filled, not qualifying); missingKnee: knee absent.
    /// - hole: ankle absent with maxInterpolationGap 0, so that single frame is a hole.
    /// - shallow: the middle frame is real but back at the knee (d = 0 < band).
    @Test(arguments: Break.allCases)
    func runBrokenInTwoByOneFrameIsNotPass(how: Break) throws {
        var c = Dip.unsmoothed
        if how == .hole { c.maxInterpolationGap = 0 }
        let frames = Dip.frames(count: 5) { offset, kps in
            guard offset == 2 else { return }
            switch how {
            case .weakHip: kps[.leftHip]!.confidence = 0.1
            case .weakKnee: kps[.leftKnee]!.confidence = 0.1
            case .missingKnee: kps[.leftKnee] = nil
            case .hole: kps[.leftAnkle] = nil
            case .shallow: kps[.leftHip]!.y = OffBottom.kneeY
            }
        }
        let run = analyze(frames, c)
        try #require(run.result.reps.count == 1, "\(how)")
        let rep = run.result.reps[0]
        #expect(sustainedRuns(run, rep: 0).map(\.count) == [2, 2], "fixture: runs \(sustainedRuns(run, rep: 0)) (\(how))")
        if how == .hole { #expect(run.trace.frames.contains { $0.isHole }, "fixture: a hole frame") }
        #expect(rep.confidence >= c.minRepConfidence, "fixture: no gate (\(how))")
        #expect(rep.verdict == .uncertain, "\(how)")
        #expect(rep.depthTime == Dip.time(0, fps), "\(how): max-d frame, earliest on ties")
    }

    @Test func unbrokenFiveFrameRunPasses() throws {
        let (rep, _) = try Dip.rep(count: 5)
        #expect(rep.verdict == .pass)
    }

    @Test func holdThresholdsAreConfigurable() throws {
        // One frame is enough when both thresholds are relaxed.
        var c = Dip.unsmoothed
        c.minDepthHoldFrames = 1
        c.minDepthHoldSeconds = 0
        #expect(try Dip.rep(count: 1, c).rep.verdict == .pass)
        // A longer time threshold: 3 frames (0.1 s) no longer pass, 6 frames (0.2 s) do.
        var d = Dip.unsmoothed
        d.minDepthHoldSeconds = 0.2
        #expect(try Dip.rep(count: 3, d).rep.verdict == .uncertain)
        #expect(try Dip.rep(count: 6, d).rep.verdict == .pass)
        // A larger frame threshold alone.
        var e = Dip.unsmoothed
        e.minDepthHoldFrames = 5
        #expect(try Dip.rep(count: 4, e).rep.verdict == .uncertain)
        #expect(try Dip.rep(count: 5, e).rep.verdict == .pass)
    }

    /// True depth about -0.02 (inside the band, above the knee) with seeded noise: never a pass.
    @Test(arguments: Array(1...12) as [UInt64])
    func noisyShallowRepNeverPasses(seed: UInt64) throws {
        var s = SyntheticSquat()
        s.depths = [-0.02]
        s.noiseSigma = 0.005
        s.seed = seed
        let run = analyze(s)
        let rep = try #require(run.result.reps.first)
        #expect(rep.verdict != .pass, "seed \(seed)")
        #expect(rep.depthTime == expected(run, rep: 0).depthTime, "seed \(seed)")
    }

    /// Deep synthetic reps hold past the band for many frames around the bottom.
    @Test(arguments: [0.25, 0.4, 0.8])
    func deepRepsHaveLongSustainedRuns(depth: Double) throws {
        var s = SyntheticSquat()
        s.depths = [depth]
        let run = analyze(s)
        let rep = try #require(run.result.reps.first)
        #expect(sustainedRuns(run, rep: 0).contains { $0.count >= 10 }, "depth \(depth)")
        #expect(rep.verdict == .pass)
    }
}

// MARK: - Truncated reps: sustained depth counts however the clip starts or ends

// Rule under test (user-approved): "if the hip was clearly seen below the knee, that is depth, however the
// clip starts or ends". `RepSegment.truncated` forces uncertain ONLY when the depth basis is NOT pass.
// - truncated + basis pass: pass, provided every other gate clears (measurable bottom, no hole near the
//   bottom, validFraction >= minValidFraction). Rep confidence no longer gates a pass basis.
// - truncated + basis fail or uncertain: uncertain (the clip may have missed the deepest part).
// - Unchanged: depthTime, bottomTime, angle, duration, the knee-bend rule, the trace, Segmentation spans.
// Every test asserts the rep really is truncated via `SegmentationReplay` (the analyzer's own inputs).

/// Analyzes with a trace and returns the run plus the per-rep `truncated` flags.
private func analyzeCut(_ frames: [PoseFrame], aspect: Double = 1, _ c: SquatAnalyzer.Configuration = .init(),
                        sourceLocation: SourceLocation = #_sourceLocation) -> (run: Run, truncated: [Bool?]) {
    let run = analyze(frames, aspect: aspect, c, sourceLocation: sourceLocation)
    return (run, SegmentationReplay.truncatedFlags(run.result, run.trace, c, sourceLocation: sourceLocation))
}

private func analyzeCut(_ s: SyntheticSquat, _ c: SquatAnalyzer.Configuration = .init(),
                        sourceLocation: SourceLocation = #_sourceLocation) -> (run: Run, truncated: [Bool?]) {
    analyzeCut(s.frames(), aspect: s.aspectRatio, c, sourceLocation: sourceLocation)
}

/// Fraction of rep `r`'s trace frames with raw hip, knee and ankle all valid (the validFraction gate).
private func validFraction(_ run: Run, rep r: Int) -> Double {
    let c = run.configuration
    let inRep = run.trace.frames.filter { $0.repIndex == r }
    guard !inRep.isEmpty else { return 0 }
    return Double(inRep.filter { isValid($0.hip, c) && isValid($0.knee, c) && isValid($0.ankle, c) }.count) / Double(inRep.count)
}

/// Clip fixtures for truncated reps.
private enum Cut {
    /// One synthetic rep scheduled 1.0...4.0 s (bottom 2.5 s), standing to 6.0 s, clipped to `window`.
    /// - 1.9...6.0: starts mid-descent (hip still well above the knee), the bottom is in the clip.
    /// - 0...3.0: ends mid-ascent, after the bottom.
    /// - 3.1...6.0: starts mid-ascent, AFTER the bottom (the deep part was missed).
    /// - 0...2.0: ends mid-descent, BEFORE the bottom (the deep part was missed).
    static func synthetic(depth: Double, window: ClosedRange<TimeInterval>) -> SyntheticSquat {
        var s = SyntheticSquat()
        s.depths = [depth]
        s.holdAfter = 2.0
        s.window = window
        return s
    }

    /// OffBottom with the first 1.3 s dropped: the clip starts mid-descent (hip 0.625, below the 0.676 phase
    /// boundary), so the start cannot be found and the rep is truncated. The sustained stretch is kept.
    static let startTime = 1.3
    static func offBottom(gap: Double, rate: Double = fps,
                          edit: (_ index: Int, _ time: Double, _ kps: inout [Joint: Keypoint]) -> Void = { _, _, _ in }) -> [PoseFrame] {
        OffBottom.frames(gap: gap, rate: rate, edit: edit).filter { $0.time >= startTime - 1e-9 }
    }

    /// Dip frames (see `Dip`) with the first 1.3 s dropped.
    static func dip(count: Int, rate: Double = fps) -> [PoseFrame] {
        Dip.frames(count: count, rate: rate).filter { $0.time >= startTime - 1e-9 }
    }
}

@Suite("Truncated reps: sustained depth counts at the clip edge")
struct TruncatedDepthTests {
    // MARK: Basis pass -> pass

    @Test func truncatedStartWithSustainedDeepDipPasses() throws {
        let (run, truncated) = analyzeCut(Cut.synthetic(depth: 0.25, window: 1.9...6.0))
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: the rep must be truncated (start cut off)")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(sustainedRuns(run, rep: 0).contains { $0.count >= 10 }, "fixture: long sustained run")
        let rep = run.result.reps[0]
        #expect(rep.confidence >= run.configuration.minRepConfidence)
        #expect(rep.verdict == .pass)
        #expect(rep.depthTime == expected(run, rep: 0).depthTime, "depthTime unchanged: first frame of the run")
    }

    @Test func truncatedEndWithSustainedDeepDipPasses() throws {
        let (run, truncated) = analyzeCut(Cut.synthetic(depth: 0.25, window: 0...3.0))
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: the rep must be truncated (end cut off)")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        let rep = run.result.reps[0]
        #expect(rep.verdict == .pass)
        #expect(rep.depthTime == expected(run, rep: 0).depthTime)
    }

    /// Hand-built control for the gate tests below: OffBottom (deep stretch 1.6-2.2 s) with the start cut off.
    @Test func truncatedHandBuiltDeepStretchPasses() throws {
        let (run, truncated) = analyzeCut(Cut.offBottom(gap: 0.05))
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        let rep = run.result.reps[0]
        #expect(rep.confidence >= run.configuration.minRepConfidence)
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction)
        #expect(rep.verdict == .pass)
        #expect(rep.depthTime.map { OffBottom.belowKnee.contains($0) } == true)
        #expect(OffBottom.bottom.contains(rep.bottomTime), "bottomTime unchanged: lowest hip")
    }

    /// Only the gate changes: bottomTime, angle, duration and depthTime equal those of a twin analyzer run
    /// where nothing forces uncertain (gates relaxed), and the trace is identical.
    @Test func onlyTheVerdictChanges() throws {
        let s = Cut.synthetic(depth: 0.25, window: 1.9...6.0)
        let (run, truncated) = analyzeCut(s)
        #expect(truncated == [true], "fixture: truncated")
        var relaxed = SquatAnalyzer.Configuration()
        relaxed.minRepConfidence = 0
        relaxed.minValidFraction = 0
        let other = analyze(s, relaxed)
        try #require(run.result.reps.count == 1 && other.result.reps.count == 1)
        let a = run.result.reps[0], b = other.result.reps[0]
        #expect(a.bottomTime == b.bottomTime)
        #expect(a.minHipKneeAnkleAngleDegrees == b.minHipKneeAnkleAngleDegrees)
        #expect(a.duration == b.duration)
        #expect(a.depthTime == b.depthTime)
        #expect(a.confidence == b.confidence)
        #expect(run.trace.frames == other.trace.frames, "trace unchanged by the gate")
    }

    // MARK: Basis fail or uncertain -> uncertain

    @Test(arguments: [(1.9...6.0, "start cut"), (0...3.0, "end cut")] as [(ClosedRange<TimeInterval>, String)])
    func truncatedShallowRepStaysUncertain(window: ClosedRange<TimeInterval>, name: String) throws {
        let (run, truncated) = analyzeCut(Cut.synthetic(depth: -0.2, window: window))
        try #require(run.result.reps.count == 1, "\(name)")
        #expect(truncated == [true], "fixture: truncated (\(name))")
        #expect(expected(run, rep: 0).verdict == .fail, "fixture: depth basis is fail (\(name))")
        #expect(run.result.reps[0].verdict == .uncertain, "\(name): not deep enough would be a guess")
        #expect(run.result.reps[0].depthTime == expected(run, rep: 0).depthTime, "\(name)")
    }

    /// A deep squat whose deepest part lies outside the clip: what was seen is a fail basis.
    @Test(arguments: [(3.1...6.0, "starts after the bottom"), (0...2.0, "ends before the bottom")] as [(ClosedRange<TimeInterval>, String)])
    func deepRepWithBottomOutsideTheClipStaysUncertain(window: ClosedRange<TimeInterval>, name: String) throws {
        let (run, truncated) = analyzeCut(Cut.synthetic(depth: 0.25, window: window))
        try #require(run.result.reps.count == 1, "\(name)")
        #expect(truncated == [true], "fixture: truncated (\(name))")
        #expect(expected(run, rep: 0).verdict == .fail, "fixture: what the clip saw is a fail basis (\(name))")
        #expect(run.result.reps[0].verdict == .uncertain, "\(name)")
    }

    /// Best depth inside the band (straddling the knee): basis uncertain, stays uncertain.
    @Test(arguments: [0.0, 0.01, -0.01])
    func truncatedBandStraddlingRepStaysUncertain(depth: Double) throws {
        let (run, truncated) = analyzeCut(Cut.synthetic(depth: depth, window: 1.9...6.0))
        try #require(run.result.reps.count == 1, "depth \(depth)")
        #expect(truncated == [true], "fixture: truncated (depth \(depth))")
        #expect(expected(run, rep: 0).verdict == .uncertain, "fixture: depth basis is uncertain (depth \(depth))")
        #expect(run.result.reps[0].verdict == .uncertain, "depth \(depth)")
    }

    /// No qualifying frame at all (hip and knee alternate gap-filled): basis uncertain with nil depthTime.
    @Test func truncatedRepWithNoQualifyingFrameStaysUncertain() throws {
        let c = config { $0.minValidFraction = 0; $0.minRepConfidence = 0 }
        let frames = OffBottom.frames(gap: 0.05, end: 8) { i, t, kps in
            guard (0.9...3.6).contains(t) else { return }
            if i % 2 == 0 { kps[.leftKnee]!.confidence = 0.1 } else { kps[.leftHip]!.confidence = 0.1 }
        }.filter { $0.time >= Cut.startTime - 1e-9 }
        let (run, truncated) = analyzeCut(frames, c)
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated")
        #expect(reference(run, rep: 0) == nil, "fixture: no frame qualifies")
        #expect(run.result.reps[0].verdict == .uncertain)
        #expect(run.result.reps[0].depthTime == nil)
    }

    // MARK: Sustained-dip thresholds still apply

    /// Too short (2 frames at 30 fps; 5 frames = 0.083 s at 60 fps): basis uncertain, stays uncertain.
    /// Controls: 3 frames at 30 fps and 6 frames at 60 fps (both 0.1 s) pass even though truncated.
    @Test(arguments: [(2, 30.0, DepthVerdict.uncertain), (1, 30.0, .uncertain), (5, 60.0, .uncertain),
                      (3, 30.0, .pass), (6, 60.0, .pass)])
    func truncatedDipNeedsTheSustainedHold(count: Int, rate: Double, verdict: DepthVerdict) throws {
        let (run, truncated) = analyzeCut(Cut.dip(count: count, rate: rate), Dip.unsmoothed)
        try #require(run.result.reps.count == 1, "\(count) frames at \(rate) fps")
        #expect(truncated == [true], "fixture: truncated (\(count) at \(rate))")
        let deep = run.trace.frames.filter { $0.repIndex == 0 && ($0.depthD ?? -1) >= Dip.unsmoothed.depthBand }
        #expect(deep.count == count, "fixture: \(deep.count) deep frames, wanted \(count)")
        #expect(run.result.reps[0].confidence >= Dip.unsmoothed.minRepConfidence, "fixture: no confidence gate")
        #expect(expected(run, rep: 0).verdict == verdict, "fixture: basis (\(count) at \(rate))")
        #expect(run.result.reps[0].verdict == verdict, "\(count) frames at \(rate) fps")
    }

    // MARK: Low rep confidence on a truncated rep (pass-basis confidence rule)

    /// CHANGED (pass-basis confidence rule; was truncatedDeepRepWithLowConfidenceStaysUncertain): bottom
    /// window dimmed to 0.35 (valid, rep confidence < minRepConfidence), basis pass, truncated -> pass.
    /// Twin: the same cut and dimming with a fail basis (gap -0.05) stays uncertain.
    @Test(arguments: [(0.05, DepthVerdict.pass, DepthVerdict.pass), (-0.05, .fail, .uncertain)])
    func truncatedDeepRepWithLowConfidence(gap: Double, basis: DepthVerdict, verdict: DepthVerdict) throws {
        let frames = Cut.offBottom(gap: gap) { _, t, kps in
            guard (2.4...2.8).contains(t) else { return }
            for j in kps.keys { kps[j]!.confidence = 0.35 }
        }
        let (run, truncated) = analyzeCut(frames)
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated (gap \(gap))")
        #expect(expected(run, rep: 0).verdict == basis, "fixture: depth basis (gap \(gap))")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction, "fixture: valid fraction ok")
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes")
        #expect(run.result.reps[0].confidence < run.configuration.minRepConfidence, "fixture: confidence below the gate")
        #expect(run.result.reps[0].verdict == verdict, "gap \(gap)")
    }

    // MARK: Other gates still force uncertain on a truncated pass-basis rep

    /// Only the ankle is weak (0.1) on every third rep frame: interpolated (no holes), hip and knee
    /// still qualify, rep confidence stays >= 0.5, but validFraction is about 2/3 < 0.7.
    @Test func truncatedDeepRepWithLowValidFractionStaysUncertain() throws {
        let frames = Cut.offBottom(gap: 0.05) { i, t, kps in
            // From 1.35 s: a weak ankle on the clip's first frame could not be interpolated (a hole).
            guard (1.35...3.5).contains(t), i % 3 == 0 else { return }
            kps[.leftAnkle]!.confidence = 0.1
        }
        let (run, truncated) = analyzeCut(frames)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes")
        #expect(rep.confidence >= run.configuration.minRepConfidence, "fixture: only the valid-fraction gate (\(rep.confidence))")
        #expect(validFraction(run, rep: 0) < run.configuration.minValidFraction, "fixture: valid fraction \(validFraction(run, rep: 0))")
        #expect(rep.verdict == .uncertain)
    }

    /// All joints missing 2.7-3.0 s (real holes, 0.1 s after the lowest hip); the stretch is far away.
    @Test func truncatedDeepRepWithHoleNearBottomStaysUncertain() throws {
        let frames = Cut.offBottom(gap: 0.05) { _, t, kps in
            if (2.7...3.0).contains(t) { kps = [:] }
        }
        let (run, truncated) = analyzeCut(frames)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(run.trace.frames.contains { $0.isHole && $0.repIndex == 0 }, "fixture: holes in the rep")
        #expect(rep.confidence >= run.configuration.minRepConfidence, "fixture: only the hole gate (\(rep.confidence))")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction, "fixture: valid fraction ok")
        #expect(rep.verdict == .uncertain)
    }

    // MARK: IMG_5296 shape: late walk-off inflates the baseline

    /// Standing 0-1 s, one squat 1.0-4.0 s, standing, then from 5.0 s the whole body rises 0.2 thigh lengths
    /// (over 0.5 s) and stays up to 8.0 s (31% of the clip, so it owns the top-20% baseline). The squat never
    /// climbs back above the inflated phase boundary before it, so its start cannot be found: truncated.
    static func walkOff(depth: Double) -> (frames: [PoseFrame], plain: SyntheticSquat) {
        var s = SyntheticSquat()
        s.depths = [depth]
        s.holdAfter = 4.0
        return (s.frames(rise: .init(start: 5.0, ramp: 0.5, height: 0.2)), s)
    }

    @Test func lateWalkOffTruncatedDeepRepPasses() throws {
        let (frames, plain) = Self.walkOff(depth: 0.25)
        // Control: without the rise the same squat is not truncated and passes.
        let control = analyzeCut(plain)
        #expect(control.truncated == [false], "control: not truncated without the rise")
        #expect(control.run.result.reps.map(\.verdict) == [.pass])

        let (run, truncated) = analyzeCut(frames, aspect: plain.aspectRatio)
        try #require(run.result.reps.count == 1, "the rise must not add a rep")
        #expect(run.trace.baselineY > control.run.trace.baselineY + 0.1 * SyntheticSquat.thigh, "fixture: baseline inflated")
        #expect(truncated == [true], "fixture: the late rise makes the rep truncated")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        let rep = run.result.reps[0]
        #expect(rep.confidence >= run.configuration.minRepConfidence)
        #expect(rep.verdict == .pass)
        #expect(abs(rep.bottomTime - plain.truth[0].bottomTime) <= 0.1)
    }

    @Test func lateWalkOffTruncatedShallowRepStaysUncertain() throws {
        let (frames, plain) = Self.walkOff(depth: -0.2)
        let (run, truncated) = analyzeCut(frames, aspect: plain.aspectRatio)
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict == .fail, "fixture: depth basis is fail")
        #expect(run.result.reps[0].verdict == .uncertain)
    }
}

// MARK: - Pass-basis confidence rule

// Rule under test (user-approved: "the lines show the hip below the knee, that is depth"):
// - `confidence < minRepConfidence` (confidence = min(windowConfidence, validFraction), windowConfidence =
//   mean joint confidence around the lowest-hip bottom) forces uncertain ONLY when the depth basis is NOT
//   pass. A pass basis is a sustained run of frames each individually seen (raw hip and knee valid at
//   >= validConfidence, not holes), so a dim bottom window no longer blocks it.
// - Still forcing uncertain on a pass basis, exactly as before: validFraction < minValidFraction (its own
//   check), an unmeasurable bottom, and a hole near the lowest-hip bottom.
// - Unchanged: the reported `confidence` value, depthTime, bottomTime, angle, duration, spans, the
//   knee-bend rule, the trace, and the truncation rule (truncated blocks only a non-pass basis).

private enum DimBottom {
    /// The bottom window (lowest hip 2.6 s +- bottomWindow 0.15 s) with margin.
    static let window: ClosedRange<Double> = 2.4...2.8

    /// OffBottom (decisive stretch 1.6-2.2 s at 0.9) with every joint in `window` set to `level`.
    static func frames(gap: Double, level: Double, end: Double = 5,
                       edit: (_ index: Int, _ time: Double, _ kps: inout [Joint: Keypoint]) -> Void = { _, _, _ in }) -> [PoseFrame] {
        OffBottom.frames(gap: gap, end: end) { i, t, kps in
            if window.contains(t) { for j in kps.keys { kps[j]!.confidence = level } }
            edit(i, t, &kps)
        }
    }

    /// Same analyzer with the confidence gate disabled: what the rep looks like when only the other gates apply.
    static func relaxed(_ c: SquatAnalyzer.Configuration = .init()) -> SquatAnalyzer.Configuration {
        var r = c
        r.minRepConfidence = 0
        return r
    }
}

@Suite("Pass-basis confidence rule")
struct PassBasisConfidenceGateTests {
    // MARK: (1) Pass basis + low window confidence -> pass

    @Test(arguments: [0.35, 0.40, 0.45])
    func passBasisWithDimBottomPasses(level: Double) throws {
        let frames = DimBottom.frames(gap: 0.05, level: level)
        let run = analyze(frames)
        try #require(run.result.reps.count == 1, "level \(level)")
        let rep = run.result.reps[0]
        let c = run.configuration
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass (level \(level))")
        #expect(validFraction(run, rep: 0) >= c.minValidFraction, "fixture: valid fraction ok")
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes")
        #expect(OffBottom.bottom.contains(rep.bottomTime), "fixture: bottom on the lowest hip, inside the dim window")
        // The reported confidence is still computed and still low.
        #expect(rep.confidence < c.minRepConfidence, "confidence \(rep.confidence) must stay < 0.5 (level \(level))")
        #expect(rep.confidence > 0)
        #expect(rep.verdict == .pass, "level \(level)")
        // Only the gate moved: identical to a run with the confidence gate off (confidence, depthTime, all).
        let other = analyze(frames, DimBottom.relaxed())
        #expect(other.result == run.result, "level \(level): result equals the confidence-gate-off twin")
        #expect(other.trace.frames == run.trace.frames, "trace unchanged")
        #expect(rep.depthTime == expected(run, rep: 0).depthTime, "depthTime: first frame of the sustained run")
    }

    /// IMG_5296 shape: the knee drops out right at the lowest point (missing 2.52-2.62 s, short enough to
    /// be interpolated, so no hole), the rest of the bottom window is dim (0.4), but the hip and knee are
    /// both seen below the knee line through the 1.6-2.2 s stretch.
    @Test func kneeDropoutAtLowestPointWithSustainedDipPasses() throws {
        let run = analyze(DimBottom.frames(gap: 0.05, level: 0.4) { _, t, kps in
            if (2.52...2.62).contains(t) { kps[.leftKnee] = nil }
        })
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: the knee gap is interpolated, not a hole")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction, "fixture: valid fraction ok")
        #expect(rep.confidence < run.configuration.minRepConfidence, "fixture: confidence \(rep.confidence)")
        #expect(rep.verdict == .pass)
    }

    // MARK: (2), (3) Same dimming with a fail or uncertain basis -> uncertain

    /// gap -0.05: hip above the knee throughout (fail basis). gap 0: stretch at the knee (band, uncertain basis).
    /// Control: undimmed, the fail basis really is a fail, so the confidence gate is what turns it uncertain.
    @Test(arguments: [(-0.05, DepthVerdict.fail), (0.0, .uncertain), (0.004, .uncertain), (-0.004, .uncertain)])
    func nonPassBasisWithDimBottomStaysUncertain(gap: Double, basis: DepthVerdict) throws {
        let run = analyze(DimBottom.frames(gap: gap, level: 0.4))
        try #require(run.result.reps.count == 1, "gap \(gap)")
        let rep = run.result.reps[0]
        #expect(expected(run, rep: 0).verdict == basis, "fixture: basis (gap \(gap))")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction, "fixture: valid fraction ok")
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes")
        #expect(rep.confidence < run.configuration.minRepConfidence, "fixture: confidence \(rep.confidence)")
        #expect(rep.verdict == .uncertain, "gap \(gap)")
        let control = analyze(OffBottom.frames(gap: gap))
        #expect(control.result.reps.map(\.verdict) == [basis], "control: undimmed gives the basis (gap \(gap))")
    }

    /// Brief dip (2 frames, uncertain basis) and the no-dip band fixture, both with a dim bottom.
    @Test(arguments: [0, 1, 2])
    func briefDipWithDimBottomStaysUncertain(count: Int) throws {
        let frames = Dip.frames(count: count) { _, _ in }.map { f -> PoseFrame in
            guard DimBottom.window.contains(f.time) else { return f }
            return PoseFrame(time: f.time, keypoints: f.keypoints.mapValues { Keypoint(x: $0.x, y: $0.y, confidence: 0.4) })
        }
        let run = analyze(frames, Dip.unsmoothed)
        try #require(run.result.reps.count == 1)
        #expect(expected(run, rep: 0).verdict == .uncertain, "fixture: basis uncertain (\(count) frames)")
        #expect(run.result.reps[0].confidence < Dip.unsmoothed.minRepConfidence)
        #expect(run.result.reps[0].verdict == .uncertain, "\(count) frames")
    }

    // MARK: (4) Dip frames below validConfidence never form a qualifying run

    /// Dip fixture (5 frames, hip 0.05 below the knee at 1.8 s; elsewhere the stretch sits exactly at the
    /// knee) with the dip frames' hip and knee at `dipLevel` and the bottom window dim (0.4). Below 0.3 the
    /// dip frames do not qualify (they are gap-filled, 5 frames < maxInterpolationGap, no holes), so nothing
    /// is past the band and the basis is uncertain. At or above 0.3 the dip is a pass basis and passes.
    @Test(arguments: [(0.1, DepthVerdict.uncertain), (0.25, .uncertain), (0.29, .uncertain), (0.3, .pass), (0.35, .pass)])
    func dipBelowValidConfidenceDoesNotQualify(dipLevel: Double, verdict: DepthVerdict) throws {
        let frames = Dip.frames(count: 5) { _, kps in
            kps[.leftHip]!.confidence = dipLevel
            kps[.leftKnee]!.confidence = dipLevel
        }.map { f -> PoseFrame in
            guard DimBottom.window.contains(f.time) else { return f }
            return PoseFrame(time: f.time, keypoints: f.keypoints.mapValues { Keypoint(x: $0.x, y: $0.y, confidence: 0.4) })
        }
        let c = Dip.unsmoothed
        let run = analyze(frames, c)
        try #require(run.result.reps.count == 1, "dip level \(dipLevel)")
        let rep = run.result.reps[0]
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes (dip level \(dipLevel))")
        #expect(rep.confidence < c.minRepConfidence, "fixture: confidence \(rep.confidence)")
        #expect(expected(run, rep: 0).verdict == verdict, "fixture: basis (dip level \(dipLevel))")
        if verdict == .uncertain {
            #expect(sustainedRuns(run, rep: 0).isEmpty, "fixture: no qualifying run (dip level \(dipLevel))")
        }
        #expect(rep.verdict == verdict, "dip level \(dipLevel)")
    }

    // MARK: (5) validFraction < minValidFraction still forces uncertain on a pass basis

    /// The ankle (not hip or knee, so the stretch still qualifies) is weak (0.1, interpolated, no holes) on
    /// some rep frames 0.9-3.6 s; a long standing tail keeps side coverage up.
    /// - every 3rd frame: validFraction about 2/3 (>= 0.5, so the confidence gate could not bite even before).
    /// - 2 of every 3 frames: validFraction about 1/3, so confidence = min(window, validFraction) < 0.5 too;
    ///   with the confidence gate off on a pass basis, only the separate validFraction check makes it uncertain.
    /// `dim` also dims the bottom window. Control: with minValidFraction 0 the same rep passes.
    @Test(arguments: [(1, false), (1, true), (2, false), (2, true)])
    func passBasisWithLowValidFractionStaysUncertain(weakPerThree: Int, dim: Bool) throws {
        let frames = DimBottom.frames(gap: 0.05, level: dim ? 0.4 : 0.9, end: 8) { i, t, kps in
            guard (0.9...3.6).contains(t), i % 3 < weakPerThree else { return }
            kps[.leftAnkle]!.confidence = 0.1
        }
        let run = analyze(frames)
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        let c = run.configuration
        let vf = validFraction(run, rep: 0)
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(!run.trace.frames.contains { $0.isHole }, "fixture: no holes")
        #expect(vf < c.minValidFraction, "fixture: valid fraction \(vf)")
        if weakPerThree == 2 { #expect(rep.confidence < c.minRepConfidence, "fixture: confidence \(rep.confidence) < 0.5") }
        if weakPerThree == 1, !dim { #expect(rep.confidence >= c.minRepConfidence, "fixture: confidence \(rep.confidence)") }
        #expect(rep.verdict == .uncertain, "\(weakPerThree)/3 weak, dim \(dim)")

        var noVF = c
        noVF.minValidFraction = 0
        let control = analyze(frames, noVF)
        #expect(control.result.reps.map(\.verdict) == [.pass], "control: only validFraction blocks (\(weakPerThree)/3, dim \(dim))")
    }

    // MARK: (6) A hole near the bottom still forces uncertain on a pass basis

    /// All joints missing 2.7-3.0 s (holes 0.1 s after the lowest hip); the dim window before it.
    @Test(arguments: [0.4, 0.9])
    func passBasisWithHoleNearBottomStaysUncertain(level: Double) throws {
        let run = analyze(DimBottom.frames(gap: 0.05, level: level) { _, t, kps in
            if (2.7...3.0).contains(t) { kps = [:] }
        })
        try #require(run.result.reps.count == 1)
        let rep = run.result.reps[0]
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(run.trace.frames.contains { $0.isHole && $0.repIndex == 0 }, "fixture: holes in the rep")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction, "fixture: valid fraction ok (\(level))")
        #expect(rep.verdict == .uncertain, "level \(level)")
        #expect(rep.depthTime == expected(run, rep: 0).depthTime)
    }

    // MARK: (7) Truncated + low confidence + pass basis -> pass (see TruncatedDepthTests twin)

    @Test func truncatedDimBottomPassBasisPasses() throws {
        let frames = DimBottom.frames(gap: 0.05, level: 0.4).filter { $0.time >= Cut.startTime - 1e-9 }
        let (run, truncated) = analyzeCut(frames)
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict == .pass, "fixture: depth basis is pass")
        #expect(validFraction(run, rep: 0) >= run.configuration.minValidFraction)
        let rep = run.result.reps[0]
        #expect(rep.confidence < run.configuration.minRepConfidence, "fixture: confidence \(rep.confidence)")
        #expect(rep.verdict == .pass)
    }

    /// Truncated, dim, uncertain basis (band) and fail basis (bottom outside the clip): both uncertain.
    @Test(arguments: [0.0, -0.05])
    func truncatedDimBottomNonPassBasisStaysUncertain(gap: Double) throws {
        let frames = DimBottom.frames(gap: gap, level: 0.4).filter { $0.time >= Cut.startTime - 1e-9 }
        let (run, truncated) = analyzeCut(frames)
        try #require(run.result.reps.count == 1)
        #expect(truncated == [true], "fixture: truncated")
        #expect(expected(run, rep: 0).verdict != .pass, "fixture: non-pass basis (gap \(gap))")
        #expect(run.result.reps[0].verdict == .uncertain, "gap \(gap)")
    }
}
