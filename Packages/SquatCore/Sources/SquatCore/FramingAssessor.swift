import Foundation

// M5 C2: per-frame framing assessment for the live framing guide (advice only, D4).
// Contract: FramingAssessorTests.

/// The device gravity vector (CoreMotion convention: portrait upright reads (0, -1, 0)).
public struct GravityVector: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

/// Every threshold used by `FramingAssessor` (C2) and `FramingGuide` (C3), as named constants.
public struct FramingConfiguration: Sendable, Equatable {
    // MARK: C2, per frame
    /// The head joint (nose, else neck) must be strictly below `1 - topMargin` (y-up).
    public var topMargin: Double = 0.05
    /// Visible ankles must be strictly above `bottomMargin`.
    public var bottomMargin: Double = 0.03
    /// Every valid subject joint's x must lie in `sideMargin...(1 - sideMargin)`.
    public var sideMargin: Double = 0.03
    /// Another person is competing when their lower-body box area is >= this fraction of the subject's.
    public var competingPersonBoxFraction: Double = 0.5
    /// The analyzer configuration whose per-frame rules are shared (`validConfidence`, `frontViewRatio`,
    /// `frontViewFrameFraction`, `minFrames`).
    public var analyzer: SquatAnalyzer.Configuration = SquatAnalyzer.Configuration()

    // MARK: C3, hysteresis and timing (seconds, observation time)
    public var raiseAfter: TimeInterval = 0.7
    public var clearAfter: TimeInterval = 1.2
    public var minDisplay: TimeInterval = 1.5
    public var readyAfter: TimeInterval = 1.0
    /// `noPerson` is raised after MORE than this long with nobody detected.
    public var noPersonAfter: TimeInterval = 1.0
    /// `otherPerson` is raised after MORE than this long with `competingPerson`.
    public var otherPersonAfter: TimeInterval = 1.0
    /// Binary conditions are smoothed over a rolling window of this length: samples with
    /// time > now - conditionWindow (half-open), unknown samples counting as off.
    public var conditionWindow: TimeInterval = 1.0
    /// Smoothed condition turns on when the share of on samples is >= this...
    public var conditionOnShare: Double = 0.5
    /// ...and off when it is <= this; in between it holds its previous state.
    public var conditionOffShare: Double = 0.3
    /// Tolerance for time comparisons (window edges, raise/clear/display timers).
    public var timeTolerance: TimeInterval = 1e-9
    /// Too far / too close compare the STANDING height: rolling max of `bodyHeightFraction` over `thighWindow`.
    public var minBodyHeightFraction: Double = 0.40
    public var maxBodyHeightFraction: Double = 0.85
    /// Hysteresis band on the standing height: tooFar clears above min + band, tooClose below max - band.
    public var bodyHeightHysteresis: Double = 0.03
    public var frontWindow: TimeInterval = 2.0
    public var frontClearFraction: Double = 0.3
    public var thighWindow: TimeInterval = 3.0
    /// Lower-body confidence: a raw sample is on below `visibilityRaiseBelow` and off above `visibilityClearAbove`
    /// (in between it repeats the previous sample); then smoothed over `conditionWindow` like every condition.
    public var visibilityRaiseBelow: Double = 0.4
    public var visibilityClearAbove: Double = 0.5
    public var rollRaiseDegrees: Double = 5
    public var rollClearDegrees: Double = 3
    public var pitchRaiseDegrees: Double = 15
    public var pitchClearDegrees: Double = 10

    public init() {}
}

/// One frame's framing facts. nil means unknown (never "good").
public struct FramingObservation: Sendable, Equatable {
    public var time: TimeInterval
    public var personCount: Int
    public var competingPerson: Bool
    public var headInFrame: Bool?
    public var feetInFrame: Bool?
    public var sidesInFrame: Bool?
    public var bodyHeightFraction: Double?
    /// `FrontViewRule.separationRatio` with THIS frame's `thighSample`. `FramingGuide` rescales it to its
    /// rolling median thigh (`frontRatio * thighSample / rollingThigh`).
    public var frontRatio: Double?
    /// Aspect-corrected hip-knee distance, image-height units (`FrontViewRule.thighLength`).
    public var thighSample: Double?
    public var lowerBodyConfidence: Double?
    public var rollDegrees: Double?
    public var pitchDegrees: Double?

    public init(time: TimeInterval, personCount: Int, competingPerson: Bool = false,
                headInFrame: Bool? = nil, feetInFrame: Bool? = nil, sidesInFrame: Bool? = nil,
                bodyHeightFraction: Double? = nil, frontRatio: Double? = nil, thighSample: Double? = nil,
                lowerBodyConfidence: Double? = nil, rollDegrees: Double? = nil, pitchDegrees: Double? = nil) {
        self.time = time
        self.personCount = personCount
        self.competingPerson = competingPerson
        self.headInFrame = headInFrame
        self.feetInFrame = feetInFrame
        self.sidesInFrame = sidesInFrame
        self.bodyHeightFraction = bodyHeightFraction
        self.frontRatio = frontRatio
        self.thighSample = thighSample
        self.lowerBodyConfidence = lowerBodyConfidence
        self.rollDegrees = rollDegrees
        self.pitchDegrees = pitchDegrees
    }
}

/// Per-frame framing facts for the live guide. Pure and stateless; `FramingGuide` adds the hysteresis.
///
/// A joint is VALID when present, with finite x/y/confidence and confidence >= `analyzer.validConfidence`;
/// invalid joints count as missing everywhere (unknown is never read as "good").
public enum FramingAssessor {
    static let lowerBody: [Joint] = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]

    /// Assesses one frame from every detected person.
    ///
    /// - Subject: the person with the largest valid lower-body (hip/knee/ankle) box area, with the same
    ///   tie-breaks as SquatPipeline's `SubjectSelector.largest` (areas within 1e-9 tie; then more joints, then
    ///   higher mean confidence; then the first listed). Restated here because SquatCore cannot import it.
    /// - Feet (decision 1): true iff at least one ankle is valid AND every valid ankle is strictly above
    ///   `bottomMargin`. From the side the far ankle is often hidden, so one visible ankle is enough; no valid
    ///   ankle at all reads as cut off (false), not unknown.
    /// - Sides: every valid subject joint has x in `sideMargin...(1 - sideMargin)`; nil when the subject has
    ///   no valid joint at all (a vacuous "true" would claim good framing from nothing).
    /// - Roll and pitch (decision 4): computed from `gravity` whether or not anyone is detected, because phone
    ///   tilt does not depend on the person.
    public static func assess(people: [[Joint: Keypoint]], aspect: Double, time: TimeInterval,
                              gravity: GravityVector? = nil,
                              configuration: FramingConfiguration = FramingConfiguration()) -> FramingObservation {
        let tilt = gravity.flatMap { Self.tilt(gravity: $0) }
        var obs = FramingObservation(time: time, personCount: people.count,
                                     rollDegrees: tilt?.rollDegrees, pitchDegrees: tilt?.pitchDegrees)
        let vc = configuration.analyzer.validConfidence
        let candidates = people.map { person in Candidate(person: person, validConfidence: vc) }
        guard var subjectIndex = candidates.indices.first else { return obs }
        for i in candidates.indices.dropFirst() where candidates[i].beats(candidates[subjectIndex]) {
            subjectIndex = i
        }
        let subject = candidates[subjectIndex]

        // Competing: any other person's box >= fraction x the subject's. A zero-area box never competes, so two
        // degenerate (single-joint) detections are not flagged against each other.
        let threshold = configuration.competingPersonBoxFraction * subject.area
        obs.competingPerson = candidates.indices.contains { i in
            i != subjectIndex && candidates[i].area > 0 && candidates[i].area >= threshold
        }

        let valid = subject.valid
        // Head: the nose takes precedence over the neck, so a nose at the top edge is cut off even when the
        // neck is lower. No valid head joint reads as cut off.
        let head = valid[.nose] ?? valid[.neck]
        obs.headInFrame = head.map { $0.y < 1 - configuration.topMargin } ?? false

        let ankles = [valid[.leftAnkle], valid[.rightAnkle]].compactMap { $0 }
        obs.feetInFrame = !ankles.isEmpty && ankles.allSatisfy { $0.y > configuration.bottomMargin }

        if !valid.isEmpty {
            let lo = configuration.sideMargin, hi = 1 - configuration.sideMargin
            obs.sidesInFrame = valid.values.allSatisfy { $0.x >= lo && $0.x <= hi }
        }

        if let head, let lowest = ankles.map(\.y).min() {
            let h = head.y - lowest
            obs.bodyHeightFraction = h.isFinite ? h : nil
        }

        // Thigh: the side whose hip and knee are both valid; with both valid, the higher hip+knee confidence
        // (ties left), mirroring the analyzer's confidence-based side choice.
        var best: (thigh: Double, confidence: Double)?
        for (h, k) in [(Joint.leftHip, Joint.leftKnee), (.rightHip, .rightKnee)] {
            guard let hip = valid[h], let knee = valid[k],
                  let thigh = FrontViewRule.thighLength(hip: hip, knee: knee, aspect: aspect) else { continue }
            let c = hip.confidence + knee.confidence
            if best == nil || c > (best?.confidence ?? 0) { best = (thigh, c) }
        }
        if let thigh = best?.thigh {
            obs.thighSample = thigh
            obs.frontRatio = FrontViewRule.separationRatio(keypoints: subject.person, aspect: aspect, thigh: thigh,
                                                           configuration: configuration.analyzer)
        }

        // Mean over the six lower-body joints; a missing or non-finite joint counts 0 (as the analyzer's tracks).
        let confidences = lowerBody.map { j -> Double in
            guard let k = subject.person[j], k.x.isFinite, k.y.isFinite, k.confidence.isFinite else { return 0 }
            return min(1, max(0, k.confidence))
        }
        obs.lowerBodyConfidence = confidences.reduce(0, +) / Double(lowerBody.count)
        return obs
    }

    /// Roll and pitch in degrees from a gravity vector (CoreMotion convention, portrait upright = (0, -1, 0)):
    /// roll = atan2(x, -y), pitch = asin(-z / |g|). nil for a zero or non-finite vector. The vector is scaled
    /// by its largest component first so huge finite components cannot overflow |g|.
    public static func tilt(gravity: GravityVector) -> (rollDegrees: Double, pitchDegrees: Double)? {
        let g = gravity
        guard g.x.isFinite, g.y.isFinite, g.z.isFinite else { return nil }
        let scale = max(abs(g.x), abs(g.y), abs(g.z))
        guard scale > 0 else { return nil }
        let x = g.x / scale, y = g.y / scale, z = g.z / scale
        let norm = (x * x + y * y + z * z).squareRoot()
        let roll = atan2(x, -y) * 180 / .pi
        let pitch = asin(min(1, max(-1, -z / norm))) * 180 / .pi
        guard roll.isFinite, pitch.isFinite else { return nil }
        return (roll, pitch)
    }

    /// One detected person with their valid joints and lower-body box score.
    private struct Candidate {
        let person: [Joint: Keypoint]
        let valid: [Joint: Keypoint]
        let area: Double
        let jointCount: Int
        let meanConfidence: Double

        init(person: [Joint: Keypoint], validConfidence: Double) {
            self.person = person
            let valid = person.filter { _, k in
                k.x.isFinite && k.y.isFinite && k.confidence.isFinite && k.confidence >= validConfidence
            }
            self.valid = valid
            // Fixed joint order (not dictionary order) so the result is deterministic.
            let pts = FramingAssessor.lowerBody.compactMap { valid[$0] }
            guard let first = pts.first else {
                area = 0; jointCount = 0; meanConfidence = 0
                return
            }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let a = (maxX - minX) * (maxY - minY)
            area = a.isFinite ? a : 0
            jointCount = pts.count
            meanConfidence = pts.reduce(0) { $0 + $1.confidence } / Double(pts.count)
        }

        func beats(_ other: Candidate) -> Bool {
            let tied = abs(area - other.area) <= 1e-9
            return area > other.area + 1e-9
                || (tied && (jointCount > other.jointCount
                             || (jointCount == other.jointCount && meanConfidence > other.meanConfidence)))
        }
    }
}

extension FrontViewRule {
    /// The aspect-corrected hip-knee distance in image-height units (x scaled by `aspect`), the analyzer's
    /// thigh definition. nil when any coordinate or `aspect` is non-finite, `aspect` <= 0, or the result is
    /// non-finite. Confidence filtering is the caller's job.
    ///
    /// x is scaled per point before subtracting (`hip.x * aspect - knee.x * aspect`, not `(hip.x - knee.x) *
    /// aspect`) because that is exactly what the analyzer's `JointTrack` does; the analyzer uses this helper,
    /// so its output stays bit-for-bit what it was before the helper existed.
    public static func thighLength(hip: Keypoint, knee: Keypoint, aspect: Double) -> Double? {
        guard aspect.isFinite, aspect > 0,
              hip.x.isFinite, hip.y.isFinite, knee.x.isFinite, knee.y.isFinite else { return nil }
        let hx = hip.x * aspect, kx = knee.x * aspect
        guard hx.isFinite, kx.isFinite else { return nil }
        let d = Geometry.distance(dx: hx - kx, dy: hip.y - knee.y)
        return d.isFinite ? d : nil
    }
}
