import Foundation
@testable import SquatCore

/// Deterministic SplitMix64 generator (seeded; no system randomness anywhere in the test suite).
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func nextDouble() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }

    /// Standard normal via Box-Muller (always consumes exactly two uniforms).
    mutating func nextGaussian() -> Double {
        let u1 = max(nextDouble(), 1e-12)
        let u2 = nextDouble()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Synthetic side/45/front-view squat generator.
///
/// Physical model (units: fraction of image HEIGHT, y up, lifter faces +x):
/// ankle fixed on the floor; shin angle from vertical grows with the squat phase `p`;
/// thigh angle above horizontal goes from 88 degrees (standing) to the angle that yields the requested
/// depth; hip depth `d = (kneeY - hipY) / thighLength` equals `-sin(thighAngle)` exactly, so
/// positive d means hip below knee. Normalized x = physicalX / aspectRatio, so a squat generated at
/// different aspect ratios is the same physical motion.
///
/// Rep profile: p(u) = 0.5 * (1 - cos(2 pi u)) over the rep duration (descent, bottom, ascent).
struct SyntheticSquat: Sendable {
    enum View: Sendable { case side, fortyFive, front }

    enum Timing: Sendable {
        case uniform(fps: Double)
        /// Each timestamp is shifted by up to +-`fraction` of a frame interval (keep < 0.5).
        case jittered(fps: Double, fraction: Double)
        /// Random frame interval between 1/maxFps and 1/minFps.
        case variable(minFps: Double, maxFps: Double)
    }

    enum DropoutMode: Sendable, Equatable {
        case missing
        case lowConfidence(Double)
    }

    struct Dropout: Sendable {
        var joints: Set<Joint>
        var range: ClosedRange<TimeInterval>
        var mode: DropoutMode = .missing
    }

    struct RepTruth: Sendable {
        var startTime: TimeInterval      // first time hip is `phaseFraction` (10%) of excursion below standing
        var endTime: TimeInterval        // last such time
        var bottomTime: TimeInterval     // exact middle of the rep
        var depth: Double                // requested hip-below-knee, thigh lengths
        var minAngleDegrees: Double      // physical hip-knee-ankle angle at the bottom
        var duration: TimeInterval { endTime - startTime }
        var scheduledStart: TimeInterval // nominal start of the cosine profile
        var scheduledDuration: TimeInterval
    }

    // MARK: Parameters
    var seed: UInt64 = 1
    var timing: Timing = .uniform(fps: 30)
    /// Requested depth per rep (thigh lengths; positive = hip below knee). Clamped to [-0.99, 1].
    var depths: [Double] = [0.25]
    var repDuration: TimeInterval = 3.0
    /// Optional per-rep durations overriding `repDuration`.
    var repDurations: [TimeInterval]? = nil
    var holdBefore: TimeInterval = 1.0
    var holdAfter: TimeInterval = 1.0
    var restBetweenReps: TimeInterval = 0.6
    /// Gaussian noise sigma in normalized image units, applied to x and y of every keypoint.
    var noiseSigma: Double = 0
    var confidence: Double = 0.9
    var jointConfidence: [Joint: Double] = [:]
    var dropouts: [Dropout] = []
    /// Image width / height.
    var aspectRatio: Double = 9.0 / 16.0
    var view: View = .side
    /// Whole-body sway amplitude in thigh lengths (applied equally to all joints).
    var swayAmplitude: Double = 0
    /// Keep only frames whose time lies in this range (to build truncated series).
    var window: ClosedRange<TimeInterval>? = nil
    /// Straight-leg "bob" (walking the bar out/back): for rep index i with an entry here, the leg stays
    /// nearly straight (hip-knee-ankle angle stays at its standing value, about 175 degrees) while hip and
    /// shoulder drop by `bobs[i]` thigh lengths (as if foreshortened) following the usual cosine profile.
    /// The `depths` entry of such a rep is ignored. Empty (default) leaves every rep a normal squat.
    var bobs: [Int: Double] = [:]

    // MARK: Skeleton constants (physical units)
    static let thigh = 0.24
    static let shin = 0.22
    static let torso = 0.30
    static let ankleY = 0.05
    static let standingThighDegrees = 88.0
    static let phaseFraction = 0.10

    static let leftJoints: Set<Joint> = [.leftShoulder, .leftHip, .leftKnee, .leftAnkle]
    static let rightJoints: Set<Joint> = [.rightShoulder, .rightHip, .rightKnee, .rightAnkle]
    static let kneeJoints: Set<Joint> = [.leftKnee, .rightKnee]
    static let ankleJoints: Set<Joint> = [.leftAnkle, .rightAnkle]
    static let generatedJoints: [Joint] = [
        .leftShoulder, .rightShoulder, .leftHip, .rightHip,
        .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
    ]

    // MARK: Schedule

    private var effectiveDepths: [Double] { depths.map { min(1, max(-0.99, $0)) } }

    private func duration(ofRep i: Int) -> TimeInterval {
        if let ds = repDurations, i < ds.count { return ds[i] }
        return repDuration
    }

    /// Nominal rep start times.
    private var repStarts: [TimeInterval] {
        var t = holdBefore
        var out: [TimeInterval] = []
        for i in depths.indices {
            out.append(t)
            t += duration(ofRep: i) + restBetweenReps
        }
        return out
    }

    var totalDuration: TimeInterval {
        guard !depths.isEmpty else { return holdBefore + holdAfter }
        let last = depths.count - 1
        return repStarts[last] + duration(ofRep: last) + holdAfter
    }

    /// Squat phase in [0,1] and the active rep's depth at time t.
    private func phase(at t: TimeInterval) -> (p: Double, depth: Double, bob: Double) {
        let starts = repStarts
        for i in depths.indices {
            let d = duration(ofRep: i)
            if t >= starts[i] && t <= starts[i] + d {
                let u = (t - starts[i]) / d
                return (0.5 * (1 - cos(2 * .pi * u)), effectiveDepths[i], bobs[i] ?? 0)
            }
        }
        return (0, 0, 0)
    }

    private struct Physical { var ankle, knee, hip, shoulder: (x: Double, y: Double) }

    private func skeleton(p: Double, depth: Double, bob: Double = 0) -> Physical {
        let rad = Double.pi / 180
        let standing = Self.standingThighDegrees * rad
        let bottom = asin(-depth)                       // d = -sin(theta)
        let theta = bob > 0 ? standing : standing + (bottom - standing) * p
        let phi = (3 + (bob > 0 ? 0 : 25 * p)) * rad    // shin lean from vertical
        let psi = (3 + (bob > 0 ? 0 : 32 * p)) * rad    // torso lean from vertical
        let ankle = (x: 0.0, y: Self.ankleY)
        let knee = (x: ankle.x + Self.shin * sin(phi), y: ankle.y + Self.shin * cos(phi))
        let drop = bob * p * Self.thigh
        let hip = (x: knee.x - Self.thigh * cos(theta), y: knee.y + Self.thigh * sin(theta) - drop)
        let shoulder = (x: hip.x + Self.torso * sin(psi), y: hip.y + Self.torso * cos(psi))
        return Physical(ankle: ankle, knee: knee, hip: hip, shoulder: shoulder)
    }

    private static func angleDegrees(vertex: (x: Double, y: Double), a: (x: Double, y: Double), b: (x: Double, y: Double)) -> Double {
        let ax = a.x - vertex.x, ay = a.y - vertex.y
        let bx = b.x - vertex.x, by = b.y - vertex.y
        let cosv = (ax * bx + ay * by) / ((ax * ax + ay * ay).squareRoot() * (bx * bx + by * by).squareRoot())
        return acos(min(1, max(-1, cosv))) * 180 / .pi
    }

    // MARK: Ground truth

    /// Per-rep ground truth, in the same order as `depths`.
    var truth: [RepTruth] {
        let starts = repStarts
        return depths.indices.map { i in
            let d = duration(ofRep: i)
            let depth = effectiveDepths[i]
            let bob = bobs[i] ?? 0
            let top = skeleton(p: 0, depth: depth, bob: bob).hip.y
            let bottomSk = skeleton(p: 1, depth: depth, bob: bob)
            let excursion = top - bottomSk.hip.y
            let threshold = top - Self.phaseFraction * excursion
            var first: TimeInterval?
            var last: TimeInterval?
            let steps = 4000
            for k in 0...steps {
                let t = starts[i] + d * Double(k) / Double(steps)
                let (p, dep, bb) = phase(at: t)
                if skeleton(p: p, depth: dep, bob: bb).hip.y <= threshold {
                    if first == nil { first = t }
                    last = t
                }
            }
            let angle = Self.angleDegrees(vertex: bottomSk.knee, a: bottomSk.hip, b: bottomSk.ankle)
            return RepTruth(
                startTime: first ?? starts[i], endTime: last ?? (starts[i] + d),
                bottomTime: starts[i] + d / 2, depth: depth, minAngleDegrees: angle,
                scheduledStart: starts[i], scheduledDuration: d)
        }
    }

    // MARK: Frames

    private func lateralRatio() -> Double {
        switch view {
        case .side: 0.05
        case .fortyFive: 0.3
        case .front: 1.0
        }
    }

    private var forwardFactor: Double {
        switch view {
        case .side: 1
        case .fortyFive: 0.5.squareRoot()
        case .front: 0
        }
    }

    /// Noise-free normalized joint positions at time t (before dropouts).
    func joints(at t: TimeInterval) -> [Joint: (x: Double, y: Double)] {
        let (p, depth, bob) = phase(at: t)
        let sk = skeleton(p: p, depth: depth, bob: bob)
        let cx = aspectRatio / 2
        let swayX = swayAmplitude * Self.thigh * sin(2 * .pi * 0.4 * t)
        let swayY = swayAmplitude * Self.thigh * sin(2 * .pi * 0.28 * t + 1)
        let r = lateralRatio() * Self.thigh
        func place(_ pt: (x: Double, y: Double), sep: Double, left: Bool) -> (x: Double, y: Double) {
            let x = cx + pt.x * forwardFactor + swayX + (left ? -sep / 2 : sep / 2)
            return (x / aspectRatio, pt.y + swayY)
        }
        var out: [Joint: (x: Double, y: Double)] = [:]
        out[.leftShoulder] = place(sk.shoulder, sep: r, left: true)
        out[.rightShoulder] = place(sk.shoulder, sep: r, left: false)
        out[.leftHip] = place(sk.hip, sep: r, left: true)
        out[.rightHip] = place(sk.hip, sep: r, left: false)
        out[.leftKnee] = place(sk.knee, sep: r, left: true)
        out[.rightKnee] = place(sk.knee, sep: r, left: false)
        out[.leftAnkle] = place(sk.ankle, sep: 0.8 * r, left: true)
        out[.rightAnkle] = place(sk.ankle, sep: 0.8 * r, left: false)
        return out
    }

    /// Frame timestamps (before windowing), deterministic for the seed.
    func timestamps() -> [TimeInterval] {
        var rng = SplitMix64(seed: seed)
        let end = totalDuration
        var times: [TimeInterval] = []
        switch timing {
        case .uniform(let fps):
            var k = 0
            while Double(k) / fps <= end { times.append(Double(k) / fps); k += 1 }
        case .jittered(let fps, let fraction):
            var k = 0
            while Double(k) / fps <= end {
                let jitter = k == 0 ? 0 : (rng.nextDouble() * 2 - 1) * fraction / fps
                times.append(Double(k) / fps + jitter)
                k += 1
            }
        case .variable(let minFps, let maxFps):
            var t = 0.0
            while t <= end {
                times.append(t)
                t += 1 / maxFps + rng.nextDouble() * (1 / minFps - 1 / maxFps)
            }
        }
        if let w = window { times = times.filter { w.contains($0) } }
        return times
    }

    /// The pose frames, sorted by time.
    func frames() -> [PoseFrame] {
        var noiseRNG = SplitMix64(seed: seed ^ 0xA5A5_5A5A_1234_5678)
        return timestamps().map { t in
            let clean = joints(at: t)
            var kps: [Joint: Keypoint] = [:]
            for joint in Self.generatedJoints {
                // Always consume noise so results do not shift when dropouts are added.
                let nx = noiseRNG.nextGaussian() * noiseSigma
                let ny = noiseRNG.nextGaussian() * noiseSigma
                guard let c = clean[joint] else { continue }
                var conf = jointConfidence[joint] ?? confidence
                var missing = false
                for d in dropouts where d.joints.contains(joint) && d.range.contains(t) {
                    switch d.mode {
                    case .missing: missing = true
                    case .lowConfidence(let v): conf = v
                    }
                }
                if missing { continue }
                kps[joint] = Keypoint(x: c.x + nx, y: c.y + ny, confidence: conf)
            }
            return PoseFrame(time: t, keypoints: kps)
        }
    }
}

// MARK: - Embedding in a longer timeline

extension SyntheticSquat {
    /// Places `frames` (shifted by `offset` seconds) into a clip of `duration` seconds at `fps`. Every grid
    /// time k/fps outside the span of the shifted frames becomes an ABSENT frame, `PoseFrame(time:, keypoints: [:])`,
    /// exactly what `SubjectSelection.poseFrames` yields where a track has no detection. Result is sorted by time.
    static func embedded(in frames: [PoseFrame], duration: TimeInterval, offset: TimeInterval, fps: Double = 30) -> [PoseFrame] {
        let shifted = frames.map { PoseFrame(time: $0.time + offset, keypoints: $0.keypoints) }
        guard let lo = shifted.first?.time, let hi = shifted.last?.time else { return [] }
        var out: [PoseFrame] = []
        var k = 0
        while Double(k) / fps <= duration {
            let t = Double(k) / fps
            if t < lo - 1e-9 || t > hi + 1e-9 { out.append(PoseFrame(time: t, keypoints: [:])) }
            k += 1
        }
        out += shifted
        return out.sorted { $0.time < $1.time }
    }

    /// This generator's frames embedded in a longer clip of absent frames (see the static overload).
    func embedded(duration: TimeInterval, offset: TimeInterval, fps: Double = 30) -> [PoseFrame] {
        Self.embedded(in: frames(), duration: duration, offset: offset, fps: fps)
    }
}

// MARK: - Self-tests of the generator

import Testing

@Suite("SyntheticSquat generator")
struct SyntheticSquatSelfTests {
    @Test func deterministicForFixedSeed() {
        var s = SyntheticSquat()
        s.noiseSigma = 0.01
        s.timing = .jittered(fps: 30, fraction: 0.4)
        s.seed = 42
        #expect(s.frames() == s.frames())
        var other = s
        other.seed = 43
        #expect(s.frames() != other.frames())
    }

    @Test func dropoutsDoNotShiftNoise() {
        var s = SyntheticSquat()
        s.noiseSigma = 0.01
        let base = s.frames()
        s.dropouts = [.init(joints: [.leftKnee], range: 1...2)]
        let dropped = s.frames()
        #expect(base.count == dropped.count)
        for (a, b) in zip(base, dropped) where b.keypoints[.leftKnee] != nil {
            #expect(a == b)
        }
        #expect(dropped.contains { $0.keypoints[.leftKnee] == nil })
    }

    @Test(arguments: [-0.3, -0.05, 0.0, 0.25, 0.8])
    func truthDepthMatchesRequest(depth: Double) {
        for aspect in [16.0 / 9.0, 9.0 / 16.0] {
            var s = SyntheticSquat()
            s.depths = [depth]
            s.aspectRatio = aspect
            let t = s.truth[0]
            let j = s.joints(at: t.bottomTime)
            let hip = j[.leftHip]!, knee = j[.leftKnee]!
            // Aspect-corrected thigh length and depth, measured from generated keypoints.
            let dx = (hip.x - knee.x) * aspect, dy = hip.y - knee.y
            let thigh = (dx * dx + dy * dy).squareRoot()
            let measured = (knee.y - hip.y) / thigh
            #expect(abs(measured - depth) < 1e-9)
            #expect(abs(t.depth - depth) < 1e-12)
        }
    }

    @Test func truthAngleMatchesKeypoints() {
        for aspect in [16.0 / 9.0, 9.0 / 16.0] {
            var s = SyntheticSquat()
            s.aspectRatio = aspect
            let t = s.truth[0]
            let j = s.joints(at: t.bottomTime)
            func v(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> (Double, Double) {
                ((a.x - b.x) * aspect, a.y - b.y)
            }
            let h = v(j[.leftHip]!, j[.leftKnee]!), a = v(j[.leftAnkle]!, j[.leftKnee]!)
            let cosv = (h.0 * a.0 + h.1 * a.1) / ((h.0 * h.0 + h.1 * h.1).squareRoot() * (a.0 * a.0 + a.1 * a.1).squareRoot())
            // Left/right lateral offset in the side view is x-only and small; allow 1 degree.
            #expect(abs(acos(cosv) * 180 / .pi - t.minAngleDegrees) < 1.0)
        }
    }

    @Test func scheduleAndWindow() {
        var s = SyntheticSquat()
        s.depths = [0.2, 0.2, 0.2]
        let t = s.truth
        #expect(t.count == 3)
        #expect(t[0].bottomTime < t[1].bottomTime && t[1].bottomTime < t[2].bottomTime)
        #expect(t[0].duration > 0 && t[0].duration < s.repDuration)
        s.window = 2...4
        let f = s.frames()
        #expect(f.first!.time >= 2 && f.last!.time <= 4)
        #expect(zip(f, f.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    @Test func embeddingKeepsPresentFramesAndFillsTheRestWithAbsentOnes() {
        var s = SyntheticSquat()
        s.depths = [0.3]
        let present = s.frames()
        let clip = s.embedded(duration: 40, offset: 10)
        #expect(zip(clip, clip.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(clip.first?.time == 0)
        #expect(clip.filter { !$0.keypoints.isEmpty }.count == present.count)
        #expect(clip.filter { $0.keypoints.isEmpty }.allSatisfy { $0.time < 10 || $0.time > 10 + present.last!.time })
        #expect(clip.last!.time >= 39.9)
    }

    @Test func allJointsInsideImage() {
        for aspect in [16.0 / 9.0, 9.0 / 16.0] {
            for view in [SyntheticSquat.View.side, .fortyFive, .front] {
                var s = SyntheticSquat()
                s.aspectRatio = aspect
                s.view = view
                s.depths = [0.8]
                for f in s.frames() {
                    for (_, k) in f.keypoints { #expect((0...1).contains(k.x) && (0...1).contains(k.y)) }
                }
            }
        }
    }
}
