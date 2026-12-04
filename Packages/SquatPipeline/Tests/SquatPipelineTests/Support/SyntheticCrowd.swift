import Foundation
import SquatCore
@testable import SquatPipeline

/// Deterministic SplitMix64 (seeded; no system randomness anywhere in the suite).
struct CrowdRNG: RandomNumberGenerator {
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

    mutating func nextGaussian() -> Double {
        let u1 = max(nextDouble(), 1e-12)
        let u2 = nextDouble()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Seeded per-frame multi-person keypoint generator (what Vision would report for a crowded gym).
///
/// Units: physical lengths are fractions of image HEIGHT (y up, Vision convention). A person's
/// normalized x = cx + physicalX / aspect, so the SAME scene rendered at 16:9 and 9:16 is the same
/// physical motion (`dx * aspect` is invariant). Standing hip is ~0.46 * scale above `floorY`.
///
/// Kinematics for squats mirror SquatCore's SyntheticSquat: hip-knee vertical separation (in thigh
/// lengths) is `sin(thighAngle)`, 1.0 standing and negative below parallel, so `squatMotion`-style
/// excursion of a 0.4-depth rep is about 1.4 thigh lengths.
struct SyntheticCrowd: Sendable {
    // MARK: Behaviors

    enum Behavior: Sendable {
        /// Stands still the whole clip.
        case stationary
        /// Cosine-profile squat reps (`depths` in thigh lengths, positive = hip below knee).
        case squat(depths: [Double], repDuration: Double, holdBefore: Double, rest: Double)
        /// Hip-hinge toward the floor: shoulders drop a lot, hip-knee separation changes < 0.2 thigh.
        case bend(cycles: Int, period: Double, holdBefore: Double)
        /// Walks horizontally at `speed` (normalized image widths per second) with a small hip bob.
        case walker(speed: Double)
    }

    struct Person: Sendable {
        var behavior: Behavior
        /// Normalized x of the ankles at t = 0.
        var cx: Double
        /// Normalized y of the ankles (floor contact).
        var floorY = 0.05
        /// Body scale (1 = lifter near the camera, 0.5 = far away).
        var scale = 1.0
        /// Confidence of every joint (except hips/knees when `hipKneeConfidenceRange` is set).
        var confidence = 0.9
        /// When set, hips and knees get a per-frame deterministic confidence drawn from this range.
        var hipKneeConfidenceRange: ClosedRange<Double>? = nil
        /// First and last frame (inclusive) in which the person is visible.
        var firstFrame = 0
        var lastFrame: Int? = nil
        /// Frame windows (inclusive) in which the person is NOT detected at all.
        var dropouts: [ClosedRange<Int>] = []
        /// Joints never reported for this person.
        var missingJoints: Set<Joint> = []
        /// Smoothstep x shift of the whole body (unrack / walkout), normalized width.
        var walkout: (start: Double, duration: Double, dx: Double)? = nil
    }

    enum Order: Sendable, Equatable {
        case natural
        case reversed
        /// Deterministic per-frame permutation (different for every frame and seed).
        case shuffled(seed: UInt64)
    }

    // MARK: Parameters

    var people: [Person]
    var frameCount: Int
    var fps = 30.0
    /// Image width / height.
    var aspect = 16.0 / 9.0
    var order: Order = .natural
    /// Gaussian noise sigma in normalized units, per joint per frame (independent of `order`).
    var noiseSigma = 0.0
    var seed: UInt64 = 1

    // MARK: Constants (physical)

    static let thigh = 0.24
    static let shin = 0.22
    static let torso = 0.30
    static let halfHipWidth = 0.025
    static let standingThighDegrees = 88.0
    /// Joints below this confidence are omitted (VisionJointMapping floor).
    static let confidenceFloor = 0.1

    // MARK: Output

    var times: [TimeInterval] { (0..<frameCount).map { Double($0) / fps } }

    /// Frames in which person `index` is detected.
    func isPresent(person index: Int, frame: Int) -> Bool {
        let p = people[index]
        guard frame >= p.firstFrame else { return false }
        if let last = p.lastFrame, frame > last { return false }
        return !p.dropouts.contains { $0.contains(frame) }
    }

    /// Ground-truth joints of person `index` in `frame` exactly as emitted (noise and confidence
    /// included), or nil when the person is not detected there.
    func truth(person index: Int, frame: Int) -> [Joint: Keypoint]? {
        guard isPresent(person: index, frame: frame) else { return nil }
        let p = people[index]
        let t = Double(frame) / fps
        let phys = Self.physical(p.behavior, at: t)
        var shiftX = 0.0
        if case let .walker(speed) = p.behavior { shiftX += speed * t }
        if let w = p.walkout {
            let u = min(1, max(0, (t - w.start) / max(w.duration, 1e-9)))
            shiftX += w.dx * u * u * (3 - 2 * u)
        }
        let hw = Self.halfHipWidth * p.scale
        var out: [Joint: Keypoint] = [:]
        func put(_ j: Joint, _ px: Double, _ py: Double, side: Double) {
            guard !p.missingJoints.contains(j) else { return }
            let isHipKnee = [Joint.leftHip, .rightHip, .leftKnee, .rightKnee].contains(j)
            var conf = p.confidence
            if isHipKnee, let r = p.hipKneeConfidenceRange {
                conf = r.lowerBound + (r.upperBound - r.lowerBound) * unit(person: index, frame: frame, joint: j, salt: 1)
            }
            guard conf >= Self.confidenceFloor else { return }
            var x = p.cx + shiftX + (side * hw + p.scale * px) / aspect
            var y = p.floorY + p.scale * py
            if noiseSigma > 0 {
                x += noiseSigma * gaussian(person: index, frame: frame, joint: j, salt: 2)
                y += noiseSigma * gaussian(person: index, frame: frame, joint: j, salt: 3)
            }
            out[j] = Keypoint(x: x, y: y, confidence: conf)
        }
        put(.leftAnkle, phys.ankle.x, phys.ankle.y, side: -1)
        put(.rightAnkle, phys.ankle.x, phys.ankle.y, side: 1)
        put(.leftKnee, phys.knee.x, phys.knee.y, side: -1)
        put(.rightKnee, phys.knee.x, phys.knee.y, side: 1)
        put(.leftHip, phys.hip.x, phys.hip.y, side: -1)
        put(.rightHip, phys.hip.x, phys.hip.y, side: 1)
        put(.leftShoulder, phys.shoulder.x, phys.shoulder.y, side: -1)
        put(.rightShoulder, phys.shoulder.x, phys.shoulder.y, side: 1)
        put(.neck, phys.shoulder.x, phys.shoulder.y + 0.02, side: 0)
        put(.nose, phys.shoulder.x + 0.04, phys.shoulder.y + 0.14, side: 0)
        return out
    }

    /// Candidates of one frame in the configured order.
    func candidates(frame: Int) -> [PersonDetection] {
        var list: [[Joint: Keypoint]] = people.indices.compactMap { truth(person: $0, frame: frame) }
        switch order {
        case .natural: break
        case .reversed: list.reverse()
        case let .shuffled(s):
            var rng = CrowdRNG(seed: s &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(frame) &+ 77)
            list.shuffle(using: &rng)
        }
        return list.map(PersonDetection.init)
    }

    func candidateSet() -> CandidateSet {
        CandidateSet(
            times: times, candidates: (0..<frameCount).map { candidates(frame: $0) },
            imageAspectRatio: aspect, originalStartTime: 0)
    }

    /// Raw per-frame detections (the shape a `CandidateSource` returns).
    var frames: [[[Joint: Keypoint]]] {
        (0..<frameCount).map { candidates(frame: $0).map(\.joints) }
    }

    /// Index of the person whose truth equals `joints` exactly in `frame`, if any.
    func personIndex(matching joints: [Joint: Keypoint], frame: Int) -> Int? {
        people.indices.first { truth(person: $0, frame: frame) == joints }
    }

    /// The PoseFrames a perfect selector would emit for person `index`.
    func expectedPoseFrames(person index: Int) -> [PoseFrame] {
        (0..<frameCount).map { PoseFrame(time: Double($0) / fps, keypoints: truth(person: index, frame: $0) ?? [:]) }
    }

    // MARK: Kinematics

    struct Physical {
        var ankle, knee, hip, shoulder: (x: Double, y: Double)
    }

    static func skeleton(p: Double, depth: Double) -> Physical {
        let rad = Double.pi / 180
        let standing = standingThighDegrees * rad
        let bottom = asin(-min(1, max(-0.99, depth)))
        let theta = standing + (bottom - standing) * p
        let phi = (3 + 25 * p) * rad
        let psi = (3 + 32 * p) * rad
        let ankle = (x: 0.0, y: 0.0)
        let knee = (x: ankle.x + shin * sin(phi), y: ankle.y + shin * cos(phi))
        let hip = (x: knee.x - thigh * cos(theta), y: knee.y + thigh * sin(theta))
        let shoulder = (x: hip.x + torso * sin(psi), y: hip.y + torso * cos(psi))
        return Physical(ankle: ankle, knee: knee, hip: hip, shoulder: shoulder)
    }

    static func physical(_ b: Behavior, at t: Double) -> Physical {
        switch b {
        case .stationary:
            return skeleton(p: 0, depth: 0)
        case let .squat(depths, repDuration, holdBefore, rest):
            var start = holdBefore
            for d in depths {
                if t >= start && t <= start + repDuration {
                    let u = (t - start) / repDuration
                    return skeleton(p: 0.5 * (1 - cos(2 * .pi * u)), depth: d)
                }
                start += repDuration + rest
            }
            return skeleton(p: 0, depth: 0)
        case let .bend(cycles, period, holdBefore):
            var sk = skeleton(p: 0, depth: 0)
            let u = (t - holdBefore) / period
            if u >= 0, u <= Double(cycles) {
                let q = 0.5 * (1 - cos(2 * .pi * u))
                sk.hip.y -= 0.03 * q  // 0.125 thigh: below the 0.25 analyzer minimum
                sk.shoulder.y -= 0.22 * q
                sk.shoulder.x += 0.20 * q
            }
            return sk
        case .walker:
            var sk = skeleton(p: 0, depth: 0)
            let bob = 0.008 * sin(2 * .pi * 1.8 * t)
            sk.hip.y += bob
            sk.shoulder.y += bob
            return sk
        }
    }

    // MARK: Deterministic per-(person, frame, joint) randomness (independent of candidate order)

    private func rng(person: Int, frame: Int, joint: Joint, salt: UInt64) -> CrowdRNG {
        let j = UInt64(Joint.allCases.firstIndex(of: joint) ?? 0)
        var key = seed &* 0xD6E8_FEB8_6659_FD93
        key ^= UInt64(person) &* 0x1000_0000_01B3 &+ UInt64(frame) &* 0x9E37_79B1 &+ j &* 0x85EB_CA6B &+ salt &* 0xC2B2_AE35
        var r = CrowdRNG(seed: key)
        _ = r.next()
        return r
    }

    private func unit(person: Int, frame: Int, joint: Joint, salt: UInt64) -> Double {
        var r = rng(person: person, frame: frame, joint: joint, salt: salt)
        return r.nextDouble()
    }

    private func gaussian(person: Int, frame: Int, joint: Joint, salt: UInt64) -> Double {
        var r = rng(person: person, frame: frame, joint: joint, salt: salt)
        return r.nextGaussian()
    }
}

// MARK: Convenience people

extension SyntheticCrowd.Person {

    /// Confident, large, standing still (the far-left bystander).
    static func bystander(cx: Double = 0.12, scale: Double = 1.1, confidence: Double = 0.95) -> SyntheticCrowd.Person {
        SyntheticCrowd.Person(behavior: .stationary, cx: cx, scale: scale, confidence: confidence)
    }

    /// The lifter: 3 reps by default, hips/knees reported at 0.2...0.8 like the real clips.
    static func squatter(
        cx: Double = 0.6, depths: [Double] = [0.4, 0.4, 0.4], repDuration: Double = 2.5,
        holdBefore: Double = 1.0, rest: Double = 0.6, scale: Double = 0.9,
        hipKneeConfidence: ClosedRange<Double>? = 0.2...0.8, confidence: Double = 0.85
    ) -> SyntheticCrowd.Person {
        SyntheticCrowd.Person(
            behavior: .squat(depths: depths, repDuration: repDuration, holdBefore: holdBefore, rest: rest),
            cx: cx, scale: scale, confidence: confidence, hipKneeConfidenceRange: hipKneeConfidence)
    }

    static func bendingBystander(cx: Double = 0.12, scale: Double = 1.1, cycles: Int = 3) -> SyntheticCrowd.Person {
        SyntheticCrowd.Person(behavior: .bend(cycles: cycles, period: 2.5, holdBefore: 1.0), cx: cx, scale: scale, confidence: 0.95)
    }

    static func walker(cx: Double = 0.1, speed: Double = 0.06, scale: Double = 1.0) -> SyntheticCrowd.Person {
        SyntheticCrowd.Person(behavior: .walker(speed: speed), cx: cx, scale: scale, confidence: 0.95)
    }
}

// MARK: - Helpers shared by the subject tests

extension Keypoint {
    func isClose(to o: Keypoint, tolerance: Double = 1e-9) -> Bool {
        abs(x - o.x) <= tolerance && abs(y - o.y) <= tolerance && abs(confidence - o.confidence) <= tolerance
    }
}

extension SyntheticCrowd {
    /// Hip-knee vertical separation in this person's thigh lengths (hip y minus knee y), mean of sides present.
    func separation(person index: Int, frame: Int) -> Double? {
        guard let kp = truth(person: index, frame: frame) else { return nil }
        let hips = [kp[.leftHip], kp[.rightHip]].compactMap { $0 }
        let knees = [kp[.leftKnee], kp[.rightKnee]].compactMap { $0 }
        guard !hips.isEmpty, !knees.isEmpty else { return nil }
        let hy = hips.map(\.y).reduce(0, +) / Double(hips.count)
        let ky = knees.map(\.y).reduce(0, +) / Double(knees.count)
        return (hy - ky) / (Self.thigh * people[index].scale)
    }
}
