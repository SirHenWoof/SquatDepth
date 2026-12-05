import Foundation
import Testing
@testable import SquatCore

// MARK: - Helpers

private func run(_ s: SyntheticSquat, _ analyzer: SquatAnalyzer = SquatAnalyzer()) -> AnalysisResult {
    analyzer.analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio)
}

private func angleError(_ rep: RepResult, _ truth: SyntheticSquat.RepTruth) -> Double {
    guard let a = rep.minHipKneeAnkleAngleDegrees else { return .infinity }
    return abs(a - truth.minAngleDegrees)
}

private func squat(depths: [Double] = [0.25], _ configure: (inout SyntheticSquat) -> Void = { _ in }) -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = depths
    configure(&s)
    return s
}

// MARK: - 1 Perfect squat

@Suite("1 Perfect squat")
struct PerfectSquatTests {
    @Test func singleDeepRep() throws {
        let s = squat()
        let truth = s.truth[0]
        let r = run(s)
        #expect(r.reps.count == 1)
        let rep = try #require(r.reps.first)
        #expect(rep.verdict == .pass)
        #expect(angleError(rep, truth) <= 3)
        #expect(abs(rep.bottomTime - truth.bottomTime) <= 0.1)
        #expect(abs(rep.duration - truth.duration) <= 0.15)
        #expect(rep.confidence >= 0.8)
        #expect(r.warnings.isEmpty)
        #expect(r.sideUsed != nil)
    }
}

// MARK: - 2 Shallow

@Suite("2 Shallow squat")
struct ShallowSquatTests {
    @Test func failsAndHasLargerAngle() throws {
        let deep = try #require(run(squat()).reps.first)
        let r = run(squat(depths: [-0.2]))
        #expect(r.reps.count == 1)
        let rep = try #require(r.reps.first)
        #expect(rep.verdict == .fail)
        let shallowAngle = try #require(rep.minHipKneeAnkleAngleDegrees)
        let deepAngle = try #require(deep.minHipKneeAnkleAngleDegrees)
        #expect(shallowAngle > deepAngle)
        #expect(angleError(rep, squat(depths: [-0.2]).truth[0]) <= 3)
    }
}

// MARK: - 3 Partial occlusion

@Suite("3 Partial occlusion")
struct OcclusionTests {
    // Single rep: scheduled 1.0 ... 4.0, bottom at 2.5.
    @Test(arguments: [
        ("both knees missing", SyntheticSquat.kneeJoints, SyntheticSquat.DropoutMode.missing),
        ("both ankles missing", SyntheticSquat.ankleJoints, .missing),
        ("both knees low conf", SyntheticSquat.kneeJoints, .lowConfidence(0.1)),
        ("both ankles low conf", SyntheticSquat.ankleJoints, .lowConfidence(0.1)),
    ])
    func occludedAtBottomIsUncertain(name: String, joints: Set<Joint>, mode: SyntheticSquat.DropoutMode) throws {
        let s = squat { $0.dropouts = [.init(joints: joints, range: 1.8...3.2, mode: mode)] }
        let r = run(s)
        #expect(r.reps.count == 1, "\(name)")
        let rep = try #require(r.reps.first)
        #expect(rep.verdict == .uncertain, "\(name)")
        #expect(rep.confidence < 0.5, "\(name)")
    }

    @Test func briefDropoutAwayFromBottomStillGivesVerdict() throws {
        // Two frames at 30 fps (~0.067 s) during descent, both knees.
        let s = squat { $0.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 1.6...1.67)] }
        let r = run(s)
        #expect(r.reps.count == 1)
        let rep = try #require(r.reps.first)
        #expect(rep.verdict == .pass)
        #expect(rep.confidence >= 0.5)
    }

    @Test func briefDropoutOfAllJointsDuringAscent() throws {
        let s = squat { $0.dropouts = [.init(joints: Set(SyntheticSquat.generatedJoints), range: 3.3...3.37)] }
        let r = run(s)
        let rep = try #require(r.reps.first)
        #expect(r.reps.count == 1)
        #expect(rep.verdict == .pass)
    }
}

// MARK: - 4 Noise

@Suite("4 Noisy keypoints")
struct NoiseTests {
    @Test(arguments: [0.005, 0.0075, 0.01], [1, 2, 3] as [UInt64])
    func deepSquatSurvivesNoise(sigma: Double, seed: UInt64) throws {
        let s = squat(depths: [0.3]) { $0.noiseSigma = sigma; $0.seed = seed }
        let r = run(s)
        #expect(r.reps.count == 1)
        let rep = try #require(r.reps.first)
        #expect(rep.verdict == .pass)
        #expect(angleError(rep, s.truth[0]) <= 6)
    }

    @Test(arguments: [0.02, -0.02], [1, 2, 3, 4] as [UInt64])
    func marginalDepthNeverFlips(depth: Double, seed: UInt64) {
        let s = squat(depths: [depth]) { $0.noiseSigma = 0.005; $0.seed = seed }
        let r = run(s)
        #expect(r.reps.count == 1)
        let v = r.reps.first?.verdict
        if depth > 0 { #expect(v != .fail && v != nil) } else { #expect(v != .pass && v != nil) }
    }

    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func kneeLevelWithNoiseIsUncertain(seed: UInt64) {
        let s = squat(depths: [0]) { $0.noiseSigma = 0.005; $0.seed = seed }
        #expect(run(s).reps.first?.verdict == .uncertain)
    }
}

// MARK: - 5 Multiple reps

@Suite("5 Multiple reps")
struct MultiRepTests {
    @Test func fiveRepsInOrder() {
        let s = squat(depths: Array(repeating: 0.25, count: 5)) { $0.repDuration = 2.5 }
        let r = run(s)
        #expect(r.reps.count == 5)
        #expect(zip(r.reps, r.reps.dropFirst()).allSatisfy { $0.bottomTime < $1.bottomTime })
        for (rep, t) in zip(r.reps, s.truth) {
            #expect(rep.verdict == .pass)
            #expect(abs(rep.bottomTime - t.bottomTime) <= 0.1)
        }
    }

    @Test func mixedPassFailPass() {
        let s = squat(depths: [0.25, -0.2, 0.3])
        let r = run(s)
        #expect(r.reps.map(\.verdict) == [.pass, .fail, .pass])
    }

    @Test func backToBackRepsWithShortRest() {
        let s = squat(depths: [0.25, 0.25, 0.25]) { $0.repDuration = 2.0; $0.restBetweenReps = 0.1 }
        #expect(run(s).reps.count == 3)
    }
}

// MARK: - 6 No reps / degenerate input

@Suite("6 No reps")
struct NoRepTests {
    @Test func emptyInput() {
        let r = SquatAnalyzer().analyze(frames: [], imageAspectRatio: 1)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
        #expect(r.sideUsed == nil)
    }

    @Test func singleFrame() {
        let f = SyntheticSquat().frames()[10]
        let r = SquatAnalyzer().analyze(frames: [f], imageAspectRatio: 9.0 / 16.0)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test func framesWithNoKeypoints() {
        let frames = (0..<60).map { PoseFrame(time: Double($0) / 30, keypoints: [:]) }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: 1)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test func allLowConfidence() {
        let s = squat { $0.confidence = 0.05 }
        let r = run(s)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData) || r.warnings.contains(.lowOverallConfidence))
    }
}

// MARK: - 6b Degenerate numeric input (reviewer Milestone 1)

private func isSane(_ r: AnalysisResult) -> Bool {
    r.reps.allSatisfy { rep in
        rep.bottomTime.isFinite && rep.duration.isFinite && rep.duration >= 0
            && rep.confidence.isFinite && (0...1).contains(rep.confidence)
            && (rep.minHipKneeAnkleAngleDegrees.map { $0.isFinite && (0...180).contains($0) } ?? true)
    }
}

private func shifted(_ frames: [PoseFrame], by dt: Double) -> [PoseFrame] {
    frames.map { PoseFrame(time: $0.time + dt, keypoints: $0.keypoints) }
}

@Suite("6b Degenerate input")
struct DegenerateInputTests {
    @Test(arguments: [0.0, -1.0, Double.nan, Double.infinity, -Double.infinity])
    func invalidAspectIsInsufficient(aspect: Double) {
        let frames = SyntheticSquat().frames()
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: aspect)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
        #expect(r.sideUsed == nil)
    }

    /// Reviewer: x * 1e308 overflows the thigh length to +inf, which slips past `thigh > 1e-6`.
    @Test(arguments: [1e308, 1e200, Double.greatestFiniteMagnitude])
    func hugeAspectIsInsufficient(aspect: Double) {
        let frames = SyntheticSquat().frames()
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: aspect)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test func tinyAspectDoesNotCrash() {
        let frames = SyntheticSquat().frames()
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: 1e-300)
        #expect(isSane(r))
    }

    enum Field: CaseIterable { case x, y, confidence }

    @Test(arguments: Field.allCases, [Double.nan, .infinity, -.infinity])
    func nonFiniteKeypointValuesAreSane(field: Field, bad: Double) {
        let s = squat(depths: [0.25])
        // Corrupt every 9th frame, every joint.
        let frames = s.frames().enumerated().map { i, f -> PoseFrame in
            guard i % 9 == 4 else { return f }
            var kps = f.keypoints
            for (j, k) in kps {
                var k = k
                switch field {
                case .x: k.x = bad
                case .y: k.y = bad
                case .confidence: k.confidence = bad
                }
                kps[j] = k
            }
            return PoseFrame(time: f.time, keypoints: kps)
        }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(isSane(r))
        #expect(r.reps.count <= 1)
    }

    @Test(arguments: Field.allCases, [Double.nan, .infinity])
    func everyKeypointNonFiniteIsInsufficientOrSane(field: Field, bad: Double) {
        let s = squat(depths: [0.25])
        let frames = s.frames().map { f -> PoseFrame in
            var kps = f.keypoints
            for (j, k) in kps {
                var k = k
                switch field {
                case .x: k.x = bad
                case .y: k.y = bad
                case .confidence: k.confidence = bad
                }
                kps[j] = k
            }
            return PoseFrame(time: f.time, keypoints: kps)
        }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(isSane(r))
        // Nothing usable: must not fabricate a verdict.
        #expect(r.reps.allSatisfy { $0.verdict == .uncertain })
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteTimesAreIgnored(bad: Double) {
        let s = squat(depths: [0.25])
        let clean = s.frames()
        var frames = clean
        for i in stride(from: 3, to: clean.count, by: 11) { frames.append(PoseFrame(time: bad, keypoints: clean[i].keypoints)) }
        let a = SquatAnalyzer().analyze(frames: clean, imageAspectRatio: s.aspectRatio)
        let b = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(a.reps.count == 1)
        #expect(a == b)
    }

    @Test func zeroThighLengthIsInsufficient() {
        let s = squat(depths: [0.25])
        let frames = s.frames().map { f -> PoseFrame in
            var kps = f.keypoints
            for (h, k) in [(Joint.leftHip, Joint.leftKnee), (.rightHip, .rightKnee)] { kps[h] = kps[k] }
            return PoseFrame(time: f.time, keypoints: kps)
        }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test func allKeypointsIdenticalPointIsInsufficient() {
        let kp = Keypoint(x: 0.5, y: 0.5, confidence: 0.9)
        let frames = (0..<90).map { i in
            PoseFrame(time: Double(i) / 30, keypoints: Dictionary(uniqueKeysWithValues: Joint.allCases.map { ($0, kp) }))
        }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: 1)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test(arguments: [1e9, -1e9, -5.0, 86_400.0 * 365, -0.0333])
    func timeOffsetDoesNotChangeResult(offset: Double) throws {
        let s = squat(depths: [0.25, -0.2])
        let base = s.frames()
        let a = SquatAnalyzer().analyze(frames: base, imageAspectRatio: s.aspectRatio)
        let b = SquatAnalyzer().analyze(frames: shifted(base, by: offset), imageAspectRatio: s.aspectRatio)
        #expect(a.reps.count == 2)
        #expect(b.reps.count == a.reps.count)
        #expect(a.sideUsed == b.sideUsed)
        #expect(a.warnings == b.warnings)
        // Absolute precision at 1e9 is ~1e-7 s, so allow 5 ms.
        for (ra, rb) in zip(a.reps, b.reps) {
            #expect(ra.verdict == rb.verdict)
            #expect(abs(ra.bottomTime + offset - rb.bottomTime) < 5e-3)
            #expect(abs(ra.duration - rb.duration) < 5e-3)
            #expect(abs((ra.minHipKneeAnkleAngleDegrees ?? 0) - (rb.minHipKneeAnkleAngleDegrees ?? .infinity)) < 0.5)
            #expect(abs(ra.confidence - rb.confidence) < 0.05)
        }
    }

    @Test func negativeTimestampsUnsortedStillWork() {
        let s = squat(depths: [0.25])
        var frames = shifted(s.frames(), by: -3)
        frames.reverse()
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .pass)
    }

    @Test func allFramesSameTimestamp() {
        let frames = SyntheticSquat().frames().map { PoseFrame(time: 1.0, keypoints: $0.keypoints) }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: 9.0 / 16.0)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }

    @Test func fewDistinctTimestampsManyDuplicates() {
        let base = SyntheticSquat().frames()
        let frames = base.enumerated().map { PoseFrame(time: Double($0.offset % 3), keypoints: $0.element.keypoints) }
        let r = SquatAnalyzer().analyze(frames: frames, imageAspectRatio: 9.0 / 16.0)
        #expect(r.reps.isEmpty)
        #expect(r.warnings.contains(.insufficientData))
    }
}

// MARK: - 7 Standing still

@Suite("7 Standing still")
struct StandingTests {
    @Test func tenSecondsWithNoise() {
        let s = squat(depths: []) { $0.holdBefore = 5; $0.holdAfter = 5; $0.noiseSigma = 0.005 }
        #expect(s.totalDuration >= 10)
        let r = run(s)
        #expect(r.reps.isEmpty)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(r.sideUsed != nil)
    }

    @Test func swayOnly() {
        let s = squat(depths: []) { $0.holdBefore = 5; $0.holdAfter = 5; $0.swayAmplitude = 0.05; $0.noiseSigma = 0.003 }
        #expect(run(s).reps.isEmpty)
    }

    @Test func subThresholdBends() {
        // d = -0.9 gives ~0.205 L of hip travel (L = thigh length); with 0.03 L sway the measured
        // excursion was 0.257-0.262 L, just over the 0.25 L minExcursion. d = -0.95 (less travel)
        // with 0.015 L sway keeps it clearly below the threshold.
        let s = squat(depths: [-0.95, -0.95, -0.95]) { $0.noiseSigma = 0.003; $0.swayAmplitude = 0.015 }
        #expect(run(s).reps.isEmpty)
    }
}

// MARK: - 8 Boundary

@Suite("8 Exact boundary")
struct BoundaryTests {
    @Test func hipExactlyAtKneeLevelIsUncertain() {
        let r = run(squat(depths: [0]))
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .uncertain)
    }

    @Test(arguments: [0.04, 0.05, 0.1])
    func justBelowBandPasses(depth: Double) {
        #expect(run(squat(depths: [depth])).reps.first?.verdict == .pass)
    }

    @Test(arguments: [-0.04, -0.05, -0.1])
    func justAboveBandFails(depth: Double) {
        #expect(run(squat(depths: [depth])).reps.first?.verdict == .fail)
    }

    @Test(arguments: [0.02, 0.01, -0.01, -0.02])
    func insideBandIsUncertain(depth: Double) {
        #expect(run(squat(depths: [depth])).reps.first?.verdict == .uncertain)
    }

    @Test func deterministicAcrossRuns() {
        let s = squat(depths: [0.0, 0.04, -0.04]) { $0.noiseSigma = 0.004 }
        let first = run(s)
        for _ in 0..<3 { #expect(run(s) == first) }
        #expect(first.reps.count == 3)
    }

    @Test func sweepMatchesBandRule() {
        for i in -12...12 {
            let d = Double(i) * 0.01
            if abs(abs(d) - 0.03) < 0.0075 { continue } // skip the immediate neighbourhood of the edge
            let expected: DepthVerdict = d >= 0.03 ? .pass : (d <= -0.03 ? .fail : .uncertain)
            #expect(run(squat(depths: [d])).reps.first?.verdict == expected, "depth \(d)")
        }
    }
}

// MARK: - 9 Camera angle

@Suite("9 Camera view")
struct ViewTests {
    @Test func frontViewWarns() {
        let r = run(squat { $0.view = .front })
        #expect(r.warnings.contains(.frontViewSuspected))
    }

    @Test(arguments: [SyntheticSquat.View.side, .fortyFive])
    func sideAndFortyFiveDoNotWarn(view: SyntheticSquat.View) {
        let r = run(squat { $0.view = view })
        #expect(!r.warnings.contains(.frontViewSuspected))
        #expect(r.reps.count == 1)
    }
}

// MARK: - 10 Aspect ratio

@Suite("10 Aspect ratio")
struct AspectTests {
    @Test func landscapeAndPortraitAgree() throws {
        let wide = squat { $0.aspectRatio = 16.0 / 9.0 }
        let tall = squat { $0.aspectRatio = 9.0 / 16.0 }
        let a = try #require(run(wide).reps.first)
        let b = try #require(run(tall).reps.first)
        let aa = try #require(a.minHipKneeAnkleAngleDegrees)
        let bb = try #require(b.minHipKneeAnkleAngleDegrees)
        #expect(abs(aa - bb) <= 1)
        #expect(abs(aa - wide.truth[0].minAngleDegrees) <= 3)
        #expect(a.verdict == .pass && b.verdict == .pass)
    }

    @Test func wrongAspectIsDetectableByTest() throws {
        // Sanity: feeding the wrong aspect must change the angle, so the previous test has teeth.
        // Portrait (9:16) at the default pose: correct 48.1 deg vs 38.9 deg with aspect 1 (9.2 deg apart).
        // Landscape at d = 0.25 only differs by 1.2 deg (48.1 vs 49.3), so it cannot serve as the sanity case.
        let s = squat { $0.aspectRatio = 9.0 / 16.0 }
        let right = try #require(run(s).reps.first?.minHipKneeAnkleAngleDegrees)
        let wrong = try #require(SquatAnalyzer().analyze(frames: s.frames(), imageAspectRatio: 1).reps.first?.minHipKneeAnkleAngleDegrees)
        #expect(abs(right - wrong) > 3)
    }
}

// MARK: - 11 Side selection

@Suite("11 Side selection")
struct SideTests {
    @Test func leftOccludedUsesRight() throws {
        let base = squat()
        let occluded = squat { $0.dropouts = [.init(joints: SyntheticSquat.leftJoints, range: 0...100)] }
        let r = run(occluded)
        #expect(r.sideUsed == .right)
        let rep = try #require(r.reps.first)
        let ref = try #require(run(base).reps.first)
        #expect(rep.verdict == ref.verdict)
        #expect(abs((rep.minHipKneeAnkleAngleDegrees ?? .infinity) - (ref.minHipKneeAnkleAngleDegrees ?? 0)) <= 1)
    }

    @Test func rightOccludedUsesLeft() throws {
        let occluded = squat { $0.dropouts = [.init(joints: SyntheticSquat.rightJoints, range: 0...100, mode: .lowConfidence(0.1))] }
        let r = run(occluded)
        #expect(r.sideUsed == .left)
        #expect(r.reps.first?.verdict == .pass)
    }

    @Test func singleKneeOccludedOnOneSideUsesOther() {
        let s = squat { $0.dropouts = [.init(joints: [.leftKnee], range: 1.8...3.2)] }
        let r = run(s)
        #expect(r.reps.first?.verdict == .pass)
    }
}

// MARK: - 12 Truncated

@Suite("12 Truncated reps")
struct TruncationTests {
    /// Changed (truncation rule): reps scheduled at 1.0, 4.6, 8.2 (3 s each). Start mid-descent of rep 1,
    /// end mid-ascent of rep 3. Both cut reps still show a sustained below-knee bottom, so they pass
    /// (was [uncertain, pass, uncertain]).
    @Test func cutRepsWithSustainedDepthPass() {
        let s = squat(depths: [0.25, 0.25, 0.25]) { $0.window = 1.9...10.3 }
        let r = SegmentationReplay.analyze(s.frames(), aspect: s.aspectRatio)
        #expect(r.result.reps.count == 3)
        #expect(r.truncated == [true, false, true], "fixture: first and last reps truncated")
        #expect(r.result.reps.map(\.verdict) == [.pass, .pass, .pass])
        #expect(r.result == run(s), "analyze agrees with analyzeWithTrace")
    }

    /// Kept: start after rep 1's bottom (3.1 s), end before rep 3's (9.0 s). The cut reps never show depth,
    /// so "fail" would be a guess: uncertain.
    @Test func cutRepsWithoutTheirBottomStayUncertain() {
        let s = squat(depths: [0.25, 0.25, 0.25]) { $0.window = 3.1...9.0 }
        let r = SegmentationReplay.analyze(s.frames(), aspect: s.aspectRatio)
        #expect(r.result.reps.count == 3)
        #expect(r.truncated == [true, false, true], "fixture: first and last reps truncated")
        #expect(r.result.reps.map(\.verdict) == [.uncertain, .pass, .uncertain])
    }

    /// Kept: shallow cut reps (fail basis) stay uncertain; the uncut middle rep fails.
    @Test func shallowCutRepsStayUncertain() {
        let s = squat(depths: [-0.2, -0.2, -0.2]) { $0.window = 1.9...10.3 }
        let r = SegmentationReplay.analyze(s.frames(), aspect: s.aspectRatio)
        #expect(r.result.reps.count == 3)
        #expect(r.truncated == [true, false, true], "fixture: first and last reps truncated")
        #expect(r.result.reps.map(\.verdict) == [.uncertain, .fail, .uncertain])
    }
}

// MARK: - 13 Variable frame rate

@Suite("13 Variable frame rate")
struct VFRTests {
    @Test(arguments: [
        SyntheticSquat.Timing.jittered(fps: 30, fraction: 0.4),
        .variable(minFps: 15, maxFps: 60),
        .uniform(fps: 15),
        .uniform(fps: 60),
    ])
    func segmentsCorrectly(timing: SyntheticSquat.Timing) {
        let s = squat(depths: [0.25, 0.25, 0.25]) { $0.timing = timing; $0.noiseSigma = 0.002 }
        let r = run(s)
        #expect(r.reps.count == 3)
        for (rep, t) in zip(r.reps, s.truth) {
            #expect(rep.verdict == .pass)
            #expect(abs(rep.bottomTime - t.bottomTime) <= 0.15)
            #expect(angleError(rep, t) <= 4)
        }
    }
}

// MARK: - 14 Unsorted / duplicate timestamps (analyzer sorts input)

@Suite("14 Unsorted and duplicate timestamps")
struct SortingTests {
    @Test func shuffledFramesGiveSameResult() throws {
        let s = squat(depths: [0.25, -0.2])
        let sorted = s.frames()
        var rng = SplitMix64(seed: 99)
        var shuffled = sorted
        shuffled.shuffle(using: &rng)
        #expect(shuffled != sorted)
        let a = SquatAnalyzer().analyze(frames: sorted, imageAspectRatio: s.aspectRatio)
        let b = SquatAnalyzer().analyze(frames: shuffled, imageAspectRatio: s.aspectRatio)
        #expect(a.reps.count == 2)
        #expect(a == b)
    }

    @Test func duplicateTimestampsAreTolerated() throws {
        let s = squat(depths: [0.25])
        let sorted = s.frames()
        var withDupes = sorted
        for i in stride(from: 0, to: sorted.count, by: 7) { withDupes.append(sorted[i]) }
        var rng = SplitMix64(seed: 7)
        withDupes.shuffle(using: &rng)
        let a = SquatAnalyzer().analyze(frames: sorted, imageAspectRatio: s.aspectRatio)
        let b = SquatAnalyzer().analyze(frames: withDupes, imageAspectRatio: s.aspectRatio)
        #expect(b.reps.count == 1)
        let ra = try #require(a.reps.first), rb = try #require(b.reps.first)
        #expect(ra.verdict == rb.verdict)
        #expect(abs(ra.bottomTime - rb.bottomTime) <= 0.05)
        #expect(abs((ra.minHipKneeAnkleAngleDegrees ?? 0) - (rb.minHipKneeAnkleAngleDegrees ?? .infinity)) <= 0.5)
    }
}
