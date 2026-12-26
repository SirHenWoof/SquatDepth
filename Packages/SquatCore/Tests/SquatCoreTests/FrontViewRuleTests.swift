import Foundation
import Testing
@testable import SquatCore

// M5 C1: the per-frame front-view rule, shared by `SquatAnalyzer` and the live framing guide.
//
// Contract (from the analyzer's `frontViewStats` as of 219d3bf):
// - A pair (left/right shoulder, left/right hip) is valid when both keypoints are present, both
//   confidences are >= `validConfidence`, and both x are finite.
// - Pair value = |a.x - b.x| * aspect / thigh  (x aspect-scaled, y ignored).
// - Ratio = the mean of the valid pairs' values; nil if no pair is valid.
// - Front-on = ratio > `frontViewRatio` (strict).
// - Non-finite or non-positive aspect/thigh give nil; no input may crash or yield a non-finite ratio.
//
// In the analyzer, keypoints are the RAW per-frame detections (time-sorted, de-duplicated; not smoothed)
// and `thigh` is the clip's median aspect-corrected raw hip-knee distance on the chosen side
// (`AnalysisTrace.thighLength`).

private let conf = SquatAnalyzer.Configuration()
private let vc = conf.validConfidence

private func kp(_ x: Double, _ y: Double = 0.5, _ c: Double = 0.9) -> Keypoint { Keypoint(x: x, y: y, confidence: c) }

private func ratio(_ k: [Joint: Keypoint], aspect: Double = 1, thigh: Double = 1, validConfidence: Double = vc) -> Double? {
    FrontViewRule.separationRatio(keypoints: k, aspect: aspect, thigh: thigh, validConfidence: validConfidence)
}

private func close(_ a: Double?, _ b: Double, _ tol: Double = 1e-12) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tol
}

@Suite("C1 FrontViewRule.separationRatio")
struct FrontViewRuleRatioTests {
    @Test func nilWithNoKeypoints() {
        #expect(ratio([:]) == nil)
    }

    @Test func nilWhenNeitherPairIsComplete() {
        // One of each pair present, plus unrelated joints: still no valid pair.
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.3), .rightHip: kp(0.6),
                                    .leftKnee: kp(0.4), .rightKnee: kp(0.6), .nose: kp(0.5)]
        #expect(ratio(k) == nil)
    }

    @Test func nilWhenBothPairsAreLowConfidence() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.3, 0.8, 0.9), .rightShoulder: kp(0.7, 0.8, 0.1),
                                    .leftHip: kp(0.35, 0.5, 0.1), .rightHip: kp(0.65, 0.5, 0.9)]
        #expect(ratio(k) == nil)
    }

    @Test func shoulderPairOnly() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(0.70)]
        #expect(close(ratio(k, thigh: 0.5), 0.8))
    }

    @Test func hipPairOnly() {
        let k: [Joint: Keypoint] = [.leftHip: kp(0.45), .rightHip: kp(0.55)]
        #expect(close(ratio(k, thigh: 0.25), 0.4))
    }

    @Test func invalidPairIsIgnoredNotAveragedAsZero() {
        // Hips present but one is below validConfidence: only the shoulders count.
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(0.70),
                                    .leftHip: kp(0.40, 0.5, 0.9), .rightHip: kp(0.60, 0.5, 0.05)]
        #expect(close(ratio(k, thigh: 0.5), 0.8))
        // Shoulders missing one side: only the hips count.
        let h: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .leftHip: kp(0.40), .rightHip: kp(0.60)]
        #expect(close(ratio(h, thigh: 0.5), 0.4))
    }

    @Test func bothPairsAreAveraged() {
        // Shoulders 0.4 -> 0.8 thighs, hips 0.2 -> 0.4 thighs; mean 0.6.
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8), .rightShoulder: kp(0.70, 0.8),
                                    .leftHip: kp(0.40, 0.5), .rightHip: kp(0.60, 0.5)]
        #expect(close(ratio(k, thigh: 0.5), 0.6))
    }

    @Test func separationIsAbsoluteSoMirroringDoesNotMatter() {
        let a: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(0.70)]
        let b: [Joint: Keypoint] = [.leftShoulder: kp(0.70), .rightShoulder: kp(0.30)]
        #expect(close(ratio(a, thigh: 0.5), 0.8))
        #expect(close(ratio(b, thigh: 0.5), 0.8))
    }

    @Test func verticalSeparationIsIgnored() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.50, 0.9), .rightShoulder: kp(0.50, 0.1)]
        #expect(close(ratio(k, thigh: 0.5), 0))
    }

    @Test(arguments: [9.0 / 16.0, 1.0, 4.0 / 3.0, 16.0 / 9.0])
    func xIsScaledByAspect(aspect: Double) {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.40), .rightShoulder: kp(0.60),
                                    .leftHip: kp(0.45), .rightHip: kp(0.55)]
        let expected = (0.2 * aspect / 0.24 + 0.1 * aspect / 0.24) / 2
        #expect(close(ratio(k, aspect: aspect, thigh: 0.24), expected))
    }

    @Test func aspectScalingIsLinearAndMatchesTodaysFormula() {
        // Same normalized separation: landscape (16:9) reads 16/9 / (9/16) = 3.16x the portrait value.
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.40), .rightShoulder: kp(0.60)]
        let portrait = ratio(k, aspect: 9.0 / 16.0, thigh: 0.24)
        let landscape = ratio(k, aspect: 16.0 / 9.0, thigh: 0.24)
        #expect(close(portrait, 0.46875))
        #expect(close(landscape, abs(0.40 - 0.60) * (16.0 / 9.0) / 0.24))
        if let p = portrait, let l = landscape { #expect(abs(l / p - (16.0 / 9.0) / (9.0 / 16.0)) < 1e-9) }
    }

    @Test func confidenceAtValidConfidenceCounts() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8, vc), .rightShoulder: kp(0.70, 0.8, vc)]
        #expect(close(ratio(k, thigh: 0.5), 0.8))
    }

    @Test func confidenceJustBelowValidConfidenceDoesNot() {
        let low = vc.nextDown
        let left: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8, low), .rightShoulder: kp(0.70, 0.8, 0.9)]
        let right: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8, 0.9), .rightShoulder: kp(0.70, 0.8, low)]
        #expect(ratio(left, thigh: 0.5) == nil)
        #expect(ratio(right, thigh: 0.5) == nil)
        // With a valid hip pair, the dim shoulder pair simply drops out.
        var mixed = left
        mixed[.leftHip] = kp(0.40); mixed[.rightHip] = kp(0.60)
        #expect(close(ratio(mixed, thigh: 0.5), 0.4))
    }

    @Test func validConfidenceParameterIsHonoured() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8, 0.6), .rightShoulder: kp(0.70, 0.8, 0.6)]
        #expect(close(ratio(k, thigh: 0.5, validConfidence: 0.6), 0.8))
        #expect(ratio(k, thigh: 0.5, validConfidence: 0.6.nextUp) == nil)
    }

    // MARK: Non-finite inputs

    @Test(arguments: [Double.nan, .infinity, -.infinity, 0, -1])
    func badAspectGivesNil(aspect: Double) {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(0.70),
                                    .leftHip: kp(0.40), .rightHip: kp(0.60)]
        #expect(ratio(k, aspect: aspect, thigh: 0.5) == nil)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, 0, -0.5])
    func badThighGivesNil(thigh: Double) {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(0.70),
                                    .leftHip: kp(0.40), .rightHip: kp(0.60)]
        #expect(ratio(k, aspect: 1, thigh: thigh) == nil)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteXInvalidatesOnlyItsPair(bad: Double) {
        let onlyShoulders: [Joint: Keypoint] = [.leftShoulder: kp(bad), .rightShoulder: kp(0.70)]
        #expect(ratio(onlyShoulders, thigh: 0.5) == nil)
        let withHips: [Joint: Keypoint] = [.leftShoulder: kp(0.30), .rightShoulder: kp(bad),
                                           .leftHip: kp(0.40), .rightHip: kp(0.60)]
        #expect(close(ratio(withHips, thigh: 0.5), 0.4))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteYIsIrrelevant(bad: Double) {
        // y is never used, so a non-finite y must not drop the pair (today's analyzer only checks x).
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30, bad), .rightShoulder: kp(0.70, 0.8)]
        #expect(close(ratio(k, thigh: 0.5), 0.8))
    }

    @Test func nanConfidenceInvalidatesThePair() {
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.30, 0.8, .nan), .rightShoulder: kp(0.70, 0.8, 0.9),
                                    .leftHip: kp(0.40), .rightHip: kp(0.60)]
        #expect(close(ratio(k, thigh: 0.5), 0.4))
    }

    @Test func overflowingSeparationNeverYieldsNonFinite() {
        // Finite x whose scaled separation overflows: the result is nil or finite, never inf/NaN.
        let huge: [Joint: Keypoint] = [.leftShoulder: kp(-Double.greatestFiniteMagnitude),
                                       .rightShoulder: kp(Double.greatestFiniteMagnitude)]
        let r1 = ratio(huge, aspect: 16.0 / 9.0, thigh: 1e-300)
        #expect(r1 == nil || r1!.isFinite)
        let r2 = ratio([.leftHip: kp(0.4), .rightHip: kp(0.6)], aspect: .greatestFiniteMagnitude, thigh: 1e-300)
        #expect(r2 == nil || r2!.isFinite)
        // Both pairs finite but large: their sum overflows; the mean must not become inf.
        let big = 0.45e308
        let both: [Joint: Keypoint] = [.leftShoulder: kp(-big), .rightShoulder: kp(big),
                                       .leftHip: kp(-big), .rightHip: kp(big)]
        let r3 = ratio(both, aspect: 1, thigh: 1)
        #expect(r3 == nil || r3!.isFinite)
    }

    @Test func configurationOverloadUsesValidConfidence() {
        var c = SquatAnalyzer.Configuration()
        c.validConfidence = 0.95
        let k: [Joint: Keypoint] = [.leftHip: kp(0.4, 0.5, 0.9), .rightHip: kp(0.6, 0.5, 0.9)]
        #expect(FrontViewRule.separationRatio(keypoints: k, aspect: 1, thigh: 0.5, configuration: c) == nil)
        c.validConfidence = 0.5
        #expect(FrontViewRule.separationRatio(keypoints: k, aspect: 1, thigh: 0.5, configuration: c) != nil)
    }
}

@Suite("C1 FrontViewRule.isFrontOn")
struct FrontViewRuleThresholdTests {
    @Test func exactlyAtThresholdIsNotFrontOn() {
        #expect(conf.frontViewRatio == 0.5)
        #expect(FrontViewRule.isFrontOn(ratio: 0.5, configuration: conf) == false)
    }

    @Test func justAboveThresholdIsFrontOn() {
        #expect(FrontViewRule.isFrontOn(ratio: 0.5.nextUp, configuration: conf) == true)
        #expect(FrontViewRule.isFrontOn(ratio: 2, configuration: conf) == true)
    }

    @Test func belowThresholdIsNotFrontOn() {
        #expect(FrontViewRule.isFrontOn(ratio: 0.5.nextDown, configuration: conf) == false)
        #expect(FrontViewRule.isFrontOn(ratio: 0, configuration: conf) == false)
    }

    @Test func nanIsNotFrontOn() {
        #expect(FrontViewRule.isFrontOn(ratio: .nan, configuration: conf) == false)
    }

    @Test func usesTheConfiguredThreshold() {
        var c = conf
        c.frontViewRatio = 0.8
        #expect(FrontViewRule.isFrontOn(ratio: 0.75, configuration: c) == false)
        #expect(FrontViewRule.isFrontOn(ratio: 0.8, configuration: c) == false)
        #expect(FrontViewRule.isFrontOn(ratio: 0.81, configuration: c) == true)
    }

    @Test func endToEndBoundaryThroughSeparationRatio() {
        // Shoulder separation of exactly half a thigh (0.25 / 0.5 with aspect 1) is not front-on.
        let k: [Joint: Keypoint] = [.leftShoulder: kp(0.25), .rightShoulder: kp(0.5)]
        let r = ratio(k, aspect: 1, thigh: 0.5)
        #expect(r == 0.5)
        #expect(r.map { FrontViewRule.isFrontOn(ratio: $0, configuration: conf) } == false)
    }
}

// MARK: - Equivalence: the analyzer's front-view verdict is exactly the shared rule

/// Reference front-view statistics computed in the test from `FrontViewRule`, on the same frames and
/// thigh the analyzer uses (sorted/de-duplicated raw frames; `trace.thighLength`).
private func referenceFront(_ frames: [PoseFrame], aspect: Double, thigh: Double, configuration c: SquatAnalyzer.Configuration)
    -> (suspected: Bool, overFraction: Double?, medianRatio: Double?, measurable: Int) {
    let ratios = SquatAnalyzer.sortedUnique(frames).compactMap {
        FrontViewRule.separationRatio(keypoints: $0.keypoints, aspect: aspect, thigh: thigh, validConfidence: c.validConfidence)
    }
    let front = ratios.filter { FrontViewRule.isFrontOn(ratio: $0, configuration: c) }.count
    let m = ratios.count
    let over = m > 0 ? Double(front) / Double(m) : nil
    return (m >= c.minFrames && Double(front) / Double(m) > c.frontViewFrameFraction, over, Geometry.median(ratios), m)
}

/// Scales every left joint's x toward its right partner, giving a separation of `factor` x the original.
private func scaleSeparation(_ frames: [PoseFrame], by factor: Double, where pick: (PoseFrame) -> Bool = { _ in true }) -> [PoseFrame] {
    frames.map { f in
        guard pick(f) else { return f }
        var kps = f.keypoints
        for (l, r) in [(Joint.leftShoulder, Joint.rightShoulder), (.leftHip, .rightHip),
                       (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)] {
            if let a = kps[l], let b = kps[r] { kps[l] = Keypoint(x: b.x + factor * (a.x - b.x), y: a.y, confidence: a.confidence) }
        }
        return PoseFrame(time: f.time, keypoints: kps)
    }
}

private struct EquivalenceCase: CustomTestStringConvertible, Sendable {
    var name: String
    var expectWarning: Bool?          // nil: the case is chosen for coverage, not a known verdict
    var aspect: Double
    var frames: @Sendable () -> [PoseFrame]
    var testDescription: String { name }
}

private func synth(_ configure: (inout SyntheticSquat) -> Void) -> (frames: [PoseFrame], aspect: Double) {
    var s = SyntheticSquat()
    configure(&s)
    return (s.frames(), s.aspectRatio)
}

private let equivalenceCases: [EquivalenceCase] = {
    var out: [EquivalenceCase] = []
    func add(_ name: String, _ expect: Bool?, _ make: @escaping @Sendable () -> (frames: [PoseFrame], aspect: Double)) {
        let a = make().aspect
        out.append(EquivalenceCase(name: name, expectWarning: expect, aspect: a, frames: { make().frames }))
    }
    add("side", false) { synth { $0.view = .side } }
    add("45 degrees", false) { synth { $0.view = .fortyFive } }
    add("front", true) { synth { $0.view = .front } }
    add("front landscape", true) { synth { $0.view = .front; $0.aspectRatio = 16.0 / 9.0 } }
    add("front noisy jittered", true) { synth { $0.view = .front; $0.noiseSigma = 0.004; $0.timing = .jittered(fps: 30, fraction: 0.3) } }
    add("partially front-on (0.75)", true) {
        let s = synth { $0.view = .front }
        return (scaleSeparation(s.frames, by: 0.75), s.aspect)
    }
    add("front on 40% of frames only", false) {
        let s = synth { $0.view = .front; $0.depths = [0.25, 0.25] }
        let n = s.frames.count
        // First 60% turned side-on (separation x0.05), so only 40% of frames read front-on.
        let cut = s.frames[Int(Double(n) * 0.6)].time
        return (scaleSeparation(s.frames, by: 0.05, where: { $0.time < cut }), s.aspect)
    }
    add("front on 60% of frames", true) {
        let s = synth { $0.view = .front; $0.depths = [0.25, 0.25] }
        let n = s.frames.count
        let cut = s.frames[Int(Double(n) * 0.4)].time
        return (scaleSeparation(s.frames, by: 0.05, where: { $0.time < cut }), s.aspect)
    }
    add("front, shoulders missing for a stretch", true) {
        synth { $0.view = .front; $0.dropouts = [.init(joints: [.leftShoulder, .rightShoulder], range: 1.0...3.0)] }
    }
    add("front, right hip dim (shoulder pair only; left side measured)", true) {
        synth { $0.view = .front; $0.jointConfidence = [.rightHip: 0.2] }
    }
    add("45 degrees, shoulders at validConfidence", false) {
        synth { $0.view = .fortyFive; $0.jointConfidence = [.leftShoulder: 0.3, .rightShoulder: 0.3] }
    }
    add("side, noisy multi-rep", false) { synth { $0.noiseSigma = 0.005; $0.depths = [0.3, -0.1, 0.1] } }
    add("front, frames shuffled with duplicates", true) {
        let s = synth { $0.view = .front }
        var rng = SplitMix64(seed: 7)
        var f = s.frames + s.frames.prefix(20)
        f.shuffle(using: &rng)
        return (f, s.aspect)
    }
    add("near-threshold front (scaled to straddle 0.5)", nil) {
        // Scale the lateral separation so the median per-frame ratio lands on 0.5 thigh lengths; noise then
        // puts frames on both sides. The scale is measured with plain geometry (not the rule under test):
        // scaling moves each left hip and left knee by the same amount, so the left thigh is unchanged.
        let s = synth { $0.view = .front; $0.noiseSigma = 0.002 }
        let thigh = SquatAnalyzer().analyzeWithTrace(frames: s.frames, imageAspectRatio: s.aspect).trace.thighLength
        let raw = s.frames.compactMap { f -> Double? in
            guard let ls = f.keypoints[.leftShoulder], let rs = f.keypoints[.rightShoulder],
                  let lh = f.keypoints[.leftHip], let rh = f.keypoints[.rightHip] else { return nil }
            return (abs(ls.x - rs.x) + abs(lh.x - rh.x)) / 2 * s.aspect / thigh
        }.sorted()
        let median = raw.isEmpty ? 1 : raw[raw.count / 2]
        return (scaleSeparation(s.frames, by: 0.5 / median), s.aspect)
    }
    return out
}()

@Suite("C1 Analyzer front-view equivalence")
struct FrontViewEquivalenceTests {
    @Test(arguments: equivalenceCases)
    fileprivate func analyzerMatchesSharedRule(_ tc: EquivalenceCase) throws {
        let frames = tc.frames()
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: frames, imageAspectRatio: tc.aspect)
        try #require(!result.warnings.contains(.insufficientData), "case must reach the front-view check")
        let ref = referenceFront(frames, aspect: tc.aspect, thigh: trace.thighLength, configuration: analyzer.configuration)
        #expect(ref.measurable >= analyzer.configuration.minFrames)

        #expect(result.warnings.contains(.frontViewSuspected) == ref.suspected)
        // The trace fields come from the same per-frame ratios, so they must agree exactly.
        #expect(trace.frontViewOverFraction == ref.overFraction)
        #expect(trace.frontViewMedianRatio == ref.medianRatio)
        // `analyze` and `analyzeWithTrace` agree.
        #expect(analyzer.analyze(frames: frames, imageAspectRatio: tc.aspect) == result)
        if let e = tc.expectWarning {
            #expect(result.warnings.contains(.frontViewSuspected) == e, "known verdict for \(tc.name)")
        }
    }

    /// The near-threshold case must really straddle 0.5, otherwise it tests nothing.
    @Test func nearThresholdCaseStraddlesTheBoundary() throws {
        let tc = try #require(equivalenceCases.first { $0.name.hasPrefix("near-threshold") })
        let frames = tc.frames()
        let (_, trace) = SquatAnalyzer().analyzeWithTrace(frames: frames, imageAspectRatio: tc.aspect)
        let ref = referenceFront(frames, aspect: tc.aspect, thigh: trace.thighLength, configuration: SquatAnalyzer().configuration)
        let over = try #require(ref.overFraction)
        #expect(over > 0.05 && over < 0.95, "over-threshold fraction \(over)")
    }

    /// The analyzer's per-frame statistics equal the rule's, applied frame by frame (internal API).
    @Test func frontViewStatsUsesTheRule() {
        let s = synth { $0.view = .front; $0.noiseSigma = 0.003 }
        let analyzer = SquatAnalyzer()
        let thigh = 0.24
        let stats = analyzer.frontViewStats(frames: s.frames, aspect: s.aspect, thigh: thigh, collectRatios: true)
        let ref = referenceFront(s.frames, aspect: s.aspect, thigh: thigh, configuration: analyzer.configuration)
        #expect(stats.suspected == ref.suspected)
        #expect(stats.overFraction == ref.overFraction)
        #expect(stats.medianRatio == ref.medianRatio)
    }
}
