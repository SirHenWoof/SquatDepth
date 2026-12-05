import Foundation
import Testing
@testable import SquatCore

// Focused tests added after mutation sanity runs (T4) showed these behaviors were not pinned down.

private func run(_ s: SyntheticSquat, _ analyzer: SquatAnalyzer = SquatAnalyzer()) -> AnalysisResult {
    analyzer.analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
}

@Suite("15 Mutation coverage gaps")
struct MutationGapTests {
    /// Left side tracked well but only 55% of the time (< minSideCoverage); right always valid but dimmer.
    @Test func sideBelowCoverageIsNotSelectedEvenIfBrighter() {
        var s = SyntheticSquat()
        s.jointConfidence = Dictionary(uniqueKeysWithValues: SyntheticSquat.rightJoints.map { ($0, 0.5) })
        s.jointConfidence.merge(SyntheticSquat.leftJoints.map { ($0, 1.0) }) { $1 }
        s.dropouts = [.init(joints: SyntheticSquat.leftJoints, range: 0...2.3)]
        #expect(run(s).sideUsed == .right)
    }

    /// Shallow-but-above-minExcursion bend (about 0.3 thigh lengths of hip travel) is a rep.
    @Test func moderateExcursionIsCounted() {
        var s = SyntheticSquat()
        s.depths = [-0.8]
        let r = run(s)
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .fail)
    }

    /// Confidence above validConfidence but below minRepConfidence/minOverallConfidence.
    /// CHANGED (pass-basis confidence rule): depth 0.25 was uncertain; every frame is validly seen, so the
    /// sustained dip is a pass basis and passes. Fail-basis twin (-0.2) stays uncertain. Both still warn.
    @Test(arguments: [(0.25, DepthVerdict.pass), (-0.2, .uncertain)])
    func dimButValidKeypointsWarn(depth: Double, verdict: DepthVerdict) {
        var s = SyntheticSquat()
        s.depths = [depth]
        s.confidence = 0.4
        let r = run(s)
        #expect(r.reps.count == 1)
        #expect((r.reps.first?.confidence ?? 1) < 0.5, "confidence is still reported low")
        #expect(r.reps.first?.verdict == verdict, "depth \(depth)")
        #expect(r.warnings.contains(.lowOverallConfidence))
    }

    /// Moderate confidence (valid, not low) must still be measured and judged.
    @Test func moderateConfidenceStillMeasures() {
        var s = SyntheticSquat()
        s.confidence = 0.6
        let r = run(s)
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .pass)
        #expect(!r.warnings.contains(.lowOverallConfidence))
    }

    /// Ankles missing for over a third of the rep, but not near the bottom: confidence stays high,
    /// so only minValidFraction makes this uncertain.
    @Test func manyInvalidFramesInRepIsUncertain() {
        var s = SyntheticSquat()
        s.dropouts = [.init(joints: SyntheticSquat.ankleJoints, range: 1.0...2.2)]
        let r = run(s)
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .uncertain)
    }

    /// Only the bottom frame is bright; its neighbours inside bottomWindow are dim.
    /// CHANGED (pass-basis confidence rule): depth 0.25 was uncertain; 0.35 >= validConfidence so the dip is
    /// a pass basis and now passes, with confidence still < 0.5. Fail-basis twin (-0.2) stays uncertain.
    @Test(arguments: [(0.25, DepthVerdict.pass), (-0.2, .uncertain)])
    func dimFramesAroundBottomLowerConfidence(depth: Double, verdict: DepthVerdict) {
        var s = SyntheticSquat()
        s.depths = [depth]
        s.dropouts = [
            .init(joints: Set(SyntheticSquat.generatedJoints), range: 2.3...2.49, mode: .lowConfidence(0.35)),
            .init(joints: Set(SyntheticSquat.generatedJoints), range: 2.51...2.7, mode: .lowConfidence(0.35)),
        ]
        let r = run(s)
        #expect(r.reps.count == 1)
        #expect((r.reps.first?.confidence ?? 1) < 0.5, "the dim neighbours lower the reported confidence")
        #expect(r.reps.first?.verdict == verdict, "depth \(depth)")
    }

    /// Shoulder/hip separation about 0.75 thigh lengths: front-on (> 0.5) but below a doubled ratio.
    @Test func partiallyFrontOnViewWarns() {
        var s = SyntheticSquat()
        s.view = .front
        let frames: [PoseFrame] = s.frames().map { f in
            var kps = f.keypoints
            for (l, r) in [(Joint.leftShoulder, Joint.rightShoulder), (.leftHip, .rightHip),
                           (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)] {
                if let a = kps[l], let b = kps[r] {
                    kps[l] = Keypoint(x: b.x + 0.75 * (a.x - b.x), y: a.y, confidence: a.confidence)
                }
            }
            return PoseFrame(time: f.time, keypoints: kps)
        }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(r.warnings.contains(.frontViewSuspected))
    }
}

// MARK: - Reviewer Milestone 1 gaps

/// Builds side-view frames from a piecewise-linear hip-height trajectory (aspect 1, y up).
/// Knee and ankle are fixed; the thigh is about 0.2 long, so a 0.25 dip is more than a thigh length.
private func trajectoryFrames(_ keys: [(t: Double, y: Double)], fps: Double = 100) -> [PoseFrame] {
    func hipY(_ t: Double) -> Double {
        if t <= keys[0].t { return keys[0].y }
        for i in 1..<keys.count where t <= keys[i].t {
            let a = keys[i - 1], b = keys[i]
            return a.y + (b.y - a.y) * (t - a.t) / (b.t - a.t)
        }
        return keys.last!.y
    }
    let end = keys.last!.t
    return (0...Int(end * fps)).map { k in
        let t = Double(k) / fps
        return PoseFrame(time: t, keypoints: [
            .leftHip: Keypoint(x: 0.3, y: hipY(t), confidence: 0.9),
            .leftKnee: Keypoint(x: 0.5, y: 0.5, confidence: 0.9),
            .leftAnkle: Keypoint(x: 0.5, y: 0.1, confidence: 0.9),
        ])
    }
}

private func unsmoothed() -> SquatAnalyzer {
    var c = SquatAnalyzer.Configuration()
    c.smoothingWindow = 0
    return SquatAnalyzer(configuration: c)
}

@Suite("15b minRepSeparation")
struct MinRepSeparationTests {
    static let top = 0.7, bottom = 0.42

    /// Two dips whose crossings are ~0.1 s apart; the hip only rises to `blip` in between.
    private func twoDips(blip: Double) -> [PoseFrame] {
        trajectoryFrames([
            (0, Self.top), (1, Self.top), (1.8, Self.bottom), (2.0, Self.bottom),
            (2.1, blip), (2.2, Self.bottom), (2.4, Self.bottom), (3.2, Self.top), (5, Self.top),
        ])
    }

    /// Hip never gets back near standing between the dips: one rep.
    @Test func shortGapWithoutRecoveryMerges() {
        let r = unsmoothed().analyze(frames: twoDips(blip: 0.66), imageAspectRatio: 1)
        #expect(r.reps.count == 1)
    }

    /// Same timing, but the hip returns to standing in between: two reps.
    @Test func shortGapWithRecoveryStaysTwo() {
        let frames = trajectoryFrames([
            (0, Self.top), (1, Self.top), (1.8, Self.bottom), (2.0, Self.bottom),
            (2.1, Self.top), (2.15, Self.top), (2.25, Self.bottom), (2.4, Self.bottom), (3.2, Self.top), (5, Self.top),
        ])
        let r = unsmoothed().analyze(frames: frames, imageAspectRatio: 1)
        #expect(r.reps.count == 2)
    }

    /// A long gap (> minRepSeparation) with no real recovery is still two runs only if the hip
    /// actually leaves the dip; verify the separation knob is what merges them.
    @Test func shortGapMergesOnlyBecauseOfSeparationSetting() {
        var c = SquatAnalyzer.Configuration()
        c.smoothingWindow = 0
        c.minRepSeparation = 0.01
        let r = SquatAnalyzer(configuration: c).analyze(frames: twoDips(blip: 0.66), imageAspectRatio: 1)
        #expect(r.reps.count == 2)
    }

    /// Gap above 0.3 s with a shallow blip: separate reps.
    @Test func longGapWithoutRecoveryStaysTwo() {
        let frames = trajectoryFrames([
            (0, Self.top), (1, Self.top), (1.8, Self.bottom), (2.0, Self.bottom),
            (2.3, 0.66), (2.6, 0.66), (2.9, Self.bottom), (3.1, Self.bottom), (3.9, Self.top), (6, Self.top),
        ])
        let r = unsmoothed().analyze(frames: frames, imageAspectRatio: 1)
        #expect(r.reps.count == 2)
    }
}

@Suite("15c maxInterpolationGap")
struct InterpolationGapTests {
    private func result(dropout: Double, center: Double = 0, minRepConfidence: Double? = nil) throws -> RepResult {
        var s = SyntheticSquat()
        s.depths = [0.4]
        let mid = s.truth[0].bottomTime + center
        s.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: (mid - dropout / 2)...(mid + dropout / 2))]
        var c = SquatAnalyzer.Configuration()
        if let m = minRepConfidence { c.minRepConfidence = m }
        let r = SquatAnalyzer(configuration: c).analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
        #expect(r.reps.count == 1)
        return try #require(r.reps.first)
    }

    /// 0.15 s hole just after the bottom (default config): interpolated, still a verdict.
    @Test func shortDropoutNearBottomIsInterpolated() throws {
        let rep = try result(dropout: 0.15, center: 0.12)
        #expect(rep.verdict == .pass)
        #expect(rep.minHipKneeAnkleAngleDegrees != nil)
    }

    /// 0.15 s hole centered on the bottom; confidence threshold lowered so only interpolation decides.
    @Test func shortDropoutCenteredOnBottomIsInterpolated() throws {
        let rep = try result(dropout: 0.15, minRepConfidence: 0.3)
        #expect(rep.verdict == .pass)
        #expect(rep.minHipKneeAnkleAngleDegrees != nil)
    }

    /// 0.35 s hole centered on the bottom (default config): must not be filled, and the verdict
    /// must not be measured from a frame 0.2 s away from the true bottom.
    /// EXPECTED TO FAIL on current code (returns .pass from an edge frame).
    @Test func longDropoutAtBottomIsNotInterpolated() throws {
        let rep = try result(dropout: 0.35)
        #expect(rep.verdict == .uncertain)
    }

    /// Gap length is the only thing changed: widening the limit makes a 0.35 s hole fillable.
    @Test func interpolationLimitIsConfigurable() throws {
        var s = SyntheticSquat()
        s.depths = [0.4]
        let mid = s.truth[0].bottomTime
        s.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: (mid - 0.175)...(mid + 0.175))]
        var c = SquatAnalyzer.Configuration()
        c.maxInterpolationGap = 0.0
        c.minRepConfidence = 0.0
        let none = SquatAnalyzer(configuration: c).analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
        c.maxInterpolationGap = 1.0
        let wide = SquatAnalyzer(configuration: c).analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
        #expect(none.reps.count == 1 && wide.reps.count == 1)
        // With no interpolation the bottom cannot lie inside the hole; with it, it may.
        let nb = none.reps[0].bottomTime
        #expect(!((mid - 0.175)...(mid + 0.175)).contains(nb) || abs(nb - mid) > 0.17)
    }
}

@Suite("15d Duplicate timestamp tie-break")
struct DuplicateTieBreakTests {
    private func frame(_ t: Double, x: Double, confs: [Double]) -> PoseFrame {
        var kps: [Joint: Keypoint] = [:]
        for (j, c) in zip(Joint.allCases, confs) { kps[j] = Keypoint(x: x, y: 0.5, confidence: c) }
        return PoseFrame(time: t, keypoints: kps)
    }

    // Awkward confidences so float sums are order-sensitive.
    private let lowC = [0.1, 0.2, 0.3, 0.7, 0.9, 0.05, 0.33, 0.61, 0.17, 0.44]
    private let highC = [0.1, 0.2, 0.3, 0.7, 0.9, 0.05, 0.33, 0.61, 0.17, 0.46]

    @Test func higherTotalConfidenceWinsInAnyOrder() {
        let lo = frame(1, x: 0.1, confs: lowC), hi = frame(1, x: 0.9, confs: highC)
        let other = frame(2, x: 0.5, confs: lowC)
        let perms: [[PoseFrame]] = [[lo, hi], [hi, lo], [other, lo, hi], [hi, other, lo], [lo, other, hi], [hi, lo, other]]
        for p in perms {
            let out = SquatAnalyzer.sortedUnique(p)
            let atOne = out.first { $0.time == 1 }
            #expect(atOne?.keypoints[.nose]?.x == 0.9)
            #expect(out.filter { $0.time == 1 }.count == 1)
        }
    }

    @Test func manyDuplicatesPickTheBestRegardlessOfOrder() {
        var rng = SplitMix64(seed: 5)
        let frames = (0..<20).map { i in
            frame(1, x: Double(i) / 100, confs: Joint.allCases.map { _ in 0.3 + Double(i) * 0.01 })
        }
        for _ in 0..<200 {
            var f = frames
            f.shuffle(using: &rng)
            #expect(SquatAnalyzer.sortedUnique(f).first?.keypoints[.nose]?.x == 0.19)
        }
    }

    /// Rebuilds the dictionaries every iteration (different hash layouts) to expose iteration-order float sums.
    @Test func repeatedRunsAreStable() {
        for i in 0..<300 {
            var g = seeded(i)
            let lo = frame(1, x: 0.1, confs: lowC.shuffled(using: &g)), hi = frame(1, x: 0.9, confs: highC)
            let first = i % 2 == 0 ? [lo, hi] : [hi, lo]
            #expect(SquatAnalyzer.sortedUnique(first).first?.keypoints[.nose]?.x == 0.9)
        }
    }

    private func seeded(_ i: Int) -> SplitMix64 { SplitMix64(seed: UInt64(i)) }

    /// Full-pipeline version: the strong duplicate beats a junk duplicate wherever it is in the input.
    @Test func analyzerResultIndependentOfDuplicateOrder() {
        let s = SyntheticSquat()
        let good = s.frames()
        let junk = good.map { f in
            PoseFrame(time: f.time, keypoints: f.keypoints.mapValues { _ in Keypoint(x: 0.5, y: 0.5, confidence: 0.35) })
        }
        let ref = SquatAnalyzer().analyze(frames: good, imageAspectRatio: s.aspectRatio)
        #expect(ref.reps.count == 1)
        var rng = SplitMix64(seed: 11)
        for _ in 0..<5 {
            var all = good + junk
            all.shuffle(using: &rng)
            #expect(SquatAnalyzer().analyze(frames: all, imageAspectRatio: s.aspectRatio) == ref)
        }
        #expect(SquatAnalyzer().analyze(frames: junk + good, imageAspectRatio: s.aspectRatio) == ref)
        #expect(SquatAnalyzer().analyze(frames: good + junk, imageAspectRatio: s.aspectRatio) == ref)
    }
}

@Suite("16 Performance guard")
struct PerformanceGuardTests {
    /// 1 hour at 30 fps (~108k frames), 1000 reps. Budget 5 s (debug). Measured on current code: 11k frames/100 reps 0.16 s, 112k frames/1000 reps ~9 s (superlinear: per-rep full scan over all frames).
    @Test func oneHourSetAnalyzesQuickly() {
        var base = SyntheticSquat()
        base.depths = Array(repeating: 0.25, count: 10)
        let one = base.frames()
        let period = (floor(base.totalDuration * 30) + 1) / 30
        var frames: [PoseFrame] = []
        frames.reserveCapacity(one.count * 100)
        for k in 0..<PerformanceGuardTests.copies {
            let dt = Double(k) * period
            for f in one { frames.append(PoseFrame(time: f.time + dt, keypoints: f.keypoints)) }
        }
        #expect(frames.count > 100_000)
        let clock = ContinuousClock()
        var result = AnalysisResult()
        let elapsed = clock.measure { result = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: base.aspectRatio) }
        print("PERF analyze \(frames.count) frames -> \(result.reps.count) reps in \(elapsed)")
        #expect(result.reps.count == 10 * PerformanceGuardTests.copies)
        #expect(elapsed < .seconds(PerformanceGuardTests.budgetSeconds))
    }

    static let budgetSeconds = 5
    static let copies = 100
}
