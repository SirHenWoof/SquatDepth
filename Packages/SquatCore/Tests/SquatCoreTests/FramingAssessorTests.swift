import Foundation
import Testing
@testable import SquatCore

// M5 C2: `FramingAssessor.assess` (one frame, all detected people) -> `FramingObservation`.
//
// Contract pinned here (keypoints normalized, bottom-left origin, y-up):
// - A joint is VALID when present, x/y/confidence finite and confidence >= `analyzer.validConfidence`.
//   Invalid joints count as missing everywhere below.
// - Subject = the person with the largest lower-body box AREA (hip/knee/ankle joints), as
//   `SubjectSelector.largest` in SquatPipeline (restated: SquatCore cannot import it).
// - `competingPerson`: another person's lower-body box area >= `competingPersonBoxFraction` (0.5) x the subject's.
// - Head: the nose if valid, else the neck; in frame iff that joint's y < 1 - topMargin. No valid nose/neck => false.
//   The nose takes precedence: a nose at the top edge is "cut off" even if the neck is lower.
// - Feet: no valid ankle => false; a valid ankle at y <= bottomMargin => false; both valid and above => true.
//   (One valid ankle above the margin + the other missing is deliberately NOT pinned: see report.)
// - Sides: every valid subject joint has x in sideMargin...(1 - sideMargin) (closed range).
// - Body height: head joint y (nose, else neck) - lowest valid ankle y; nil without a head joint or an ankle.
// - `competingPerson` is never true for a zero-area other person (including when the subject's area is also 0).
// - thighSample: `FrontViewRule.thighLength` (aspect-corrected hip-knee distance, image-height units) on a side
//   whose hip and knee are both valid. With both sides valid, the higher hip + knee confidence sum wins; a tie goes
//   to the left. nil when no side is valid or aspect is bad.
// - frontRatio: `FrontViewRule.separationRatio(configuration: analyzer)` with THIS frame's thighSample; nil
//   when thighSample is nil. (`FramingGuide`, C3, rescales it to its rolling median thigh.)
// - lowerBodyConfidence: mean confidence of the subject's six lower-body joints, a missing joint counting 0.
// - Nobody: personCount 0, competingPerson false, every other person-derived field nil.
// - Tilt convention (CoreMotion gravity, portrait upright = (0, -1, 0)):
//     roll  = atan2(x, -y) in degrees (positive when gravity has a +x component),
//     pitch = asin(-z / |g|) in degrees (positive when gravity has a -z component, i.e. screen tilted up).
//   A zero or non-finite gravity vector gives nil; no gravity gives nil roll and pitch.

private let config = FramingConfiguration()
private let vc = SquatAnalyzer.Configuration().validConfidence

private func kp(_ x: Double, _ y: Double, _ c: Double = 0.9) -> Keypoint { Keypoint(x: x, y: y, confidence: c) }

private func near(_ a: Double?, _ b: Double, _ tol: Double = 1e-9) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tol
}

/// A standing side-on body. Left joints sit at `cx - sep/2`, right at `cx + sep/2`.
private struct Body {
    var cx = 0.5
    var noseY = 0.85, neckY = 0.78, shoulderY = 0.75, hipY = 0.5, kneeY = 0.3, ankleY = 0.1
    var shoulderSep = 0.0, hipSep = 0.0, kneeSep = 0.0
    var kneeDX = 0.08        // knees forward of the hips
    var ankleDX = -0.02      // ankles slightly behind
    var conf = 0.9
    var omit: Set<Joint> = []
    var confidence: [Joint: Double] = [:]
    var override: [Joint: Keypoint] = [:]

    var keypoints: [Joint: Keypoint] {
        var k: [Joint: Keypoint] = [
            .nose: kp(cx, noseY, conf), .neck: kp(cx, neckY, conf),
            .leftShoulder: kp(cx - shoulderSep / 2, shoulderY, conf), .rightShoulder: kp(cx + shoulderSep / 2, shoulderY, conf),
            .leftHip: kp(cx - hipSep / 2, hipY, conf), .rightHip: kp(cx + hipSep / 2, hipY, conf),
            .leftKnee: kp(cx + kneeDX - kneeSep / 2, kneeY, conf), .rightKnee: kp(cx + kneeDX + kneeSep / 2, kneeY, conf),
            .leftAnkle: kp(cx + ankleDX, ankleY, conf), .rightAnkle: kp(cx + ankleDX, ankleY, conf),
        ]
        for (j, c) in confidence { k[j]?.confidence = c }
        for (j, p) in override { k[j] = p }
        for j in omit { k[j] = nil }
        return k
    }
}

/// A person whose lower-body box is exactly [minX, maxX] x [minY, maxY]; head joints above it.
private func boxPerson(minX: Double, maxX: Double, minY: Double, maxY: Double, noseY: Double? = nil) -> [Joint: Keypoint] {
    let midY = (minY + maxY) / 2
    let n = noseY ?? min(0.94, maxY + (maxY - minY) * 0.5)
    return [
        .nose: kp(minX, n), .neck: kp(minX, n - 0.01),
        .leftHip: kp(minX, maxY), .rightHip: kp(minX, maxY),
        .leftKnee: kp(maxX, midY), .rightKnee: kp(maxX, midY),
        .leftAnkle: kp(minX, minY), .rightAnkle: kp(minX, minY),
    ]
}

private func assess(_ people: [[Joint: Keypoint]], aspect: Double = 1, time: TimeInterval = 1,
                    gravity: GravityVector? = nil, configuration: FramingConfiguration = config) -> FramingObservation {
    FramingAssessor.assess(people: people, aspect: aspect, time: time, gravity: gravity, configuration: configuration)
}

private func assess(_ body: Body, aspect: Double = 1) -> FramingObservation { assess([body.keypoints], aspect: aspect) }

@Suite("C2 FramingConfiguration defaults")
struct FramingConfigurationDefaultsTests {
    @Test func perFrameThresholds() {
        #expect(config.topMargin == 0.05)
        #expect(config.bottomMargin == 0.03)
        #expect(config.sideMargin == 0.03)
        #expect(config.competingPersonBoxFraction == 0.5)
        #expect(config.analyzer == SquatAnalyzer.Configuration())
    }
}

@Suite("C2 FramingAssessor: nobody and basics")
struct FramingAssessorBasicsTests {
    @Test func nobodyIsUnknownNeverGood() {
        let o = assess([], time: 3.25, gravity: GravityVector(x: 0, y: -1, z: 0))
        #expect(o.time == 3.25)
        #expect(o.personCount == 0)
        #expect(o.competingPerson == false)
        #expect(o.headInFrame == nil)
        #expect(o.feetInFrame == nil)
        #expect(o.sidesInFrame == nil)
        #expect(o.bodyHeightFraction == nil)
        #expect(o.frontRatio == nil)
        #expect(o.thighSample == nil)
        #expect(o.lowerBodyConfidence == nil)
    }

    @Test func wellFramedSideOnPerson() {
        let o = assess(Body())
        #expect(o.time == 1)
        #expect(o.personCount == 1)
        #expect(o.competingPerson == false)
        #expect(o.headInFrame == true)
        #expect(o.feetInFrame == true)
        #expect(o.sidesInFrame == true)
        #expect(near(o.bodyHeightFraction, 0.85 - 0.1))
        #expect(near(o.thighSample, (0.08 * 0.08 + 0.2 * 0.2).squareRoot()))
        #expect(near(o.lowerBodyConfidence, 0.9))
        // Side-on: shoulders and hips coincide in x, so the ratio is 0 (measurable, not nil).
        #expect(near(o.frontRatio, 0))
        #expect(o.rollDegrees == nil)
        #expect(o.pitchDegrees == nil)
    }

    @Test func timeIsPassedThrough() {
        #expect(assess([Body().keypoints], time: 12.5).time == 12.5)
    }
}

@Suite("C2 FramingAssessor: head")
struct FramingAssessorHeadTests {
    @Test func noseWellBelowTopIsInFrame() {
        var b = Body(); b.noseY = 0.93
        #expect(assess(b).headInFrame == true)
    }

    @Test func noseInTopMarginIsCutOff() {
        var b = Body(); b.noseY = 0.97
        #expect(assess(b).headInFrame == false)
    }

    @Test func noseTakesPrecedenceOverNeck() {
        var b = Body(); b.noseY = 0.97; b.neckY = 0.90
        #expect(assess(b).headInFrame == false)
    }

    @Test func neckIsUsedWhenNoseIsMissing() {
        var b = Body(); b.omit = [.nose]; b.neckY = 0.90
        #expect(assess(b).headInFrame == true)
        b.neckY = 0.97
        #expect(assess(b).headInFrame == false)
    }

    @Test func neckIsUsedWhenNoseIsLowConfidence() {
        var b = Body(); b.noseY = 0.97; b.confidence = [.nose: vc.nextDown]; b.neckY = 0.90
        #expect(assess(b).headInFrame == true)
    }

    @Test func noHeadJointMeansCutOffNotUnknown() {
        var b = Body(); b.omit = [.nose, .neck]
        #expect(assess(b).headInFrame == false)
        var dim = Body(); dim.confidence = [.nose: 0.1, .neck: 0.1]
        #expect(assess(dim).headInFrame == false)
    }

    @Test func topMarginIsConfigurable() {
        var c = config; c.topMargin = 0.2
        var b = Body(); b.noseY = 0.85
        #expect(assess([b.keypoints], configuration: c).headInFrame == false)
        b.noseY = 0.75
        #expect(assess([b.keypoints], configuration: c).headInFrame == true)
    }
}

@Suite("C2 FramingAssessor: feet")
struct FramingAssessorFeetTests {
    @Test func bothAnklesAboveMarginAreInFrame() {
        #expect(assess(Body()).feetInFrame == true)
    }

    @Test func oneAnkleInBottomMarginIsCutOff() {
        var b = Body(); b.override = [.leftAnkle: kp(0.48, 0.02)]
        #expect(assess(b).feetInFrame == false)
        var r = Body(); r.override = [.rightAnkle: kp(0.48, 0.01)]
        #expect(assess(r).feetInFrame == false)
    }

    @Test func noAnkleMeansCutOffNotUnknown() {
        var b = Body(); b.omit = [.leftAnkle, .rightAnkle]
        #expect(assess(b).feetInFrame == false)
    }

    @Test func lowConfidenceAnklesCountAsMissing() {
        var b = Body(); b.confidence = [.leftAnkle: vc.nextDown, .rightAnkle: 0.05]
        #expect(assess(b).feetInFrame == false)
    }

    @Test func bottomMarginIsStrict() {
        let m = config.bottomMargin
        var at = Body(); at.override = [.leftAnkle: kp(0.48, m)]
        #expect(assess(at).feetInFrame == false)
        var above = Body(); above.override = [.leftAnkle: kp(0.48, m.nextUp)]
        #expect(assess(above).feetInFrame == true)
    }
}

@Suite("C2 FramingAssessor: sides")
struct FramingAssessorSidesTests {
    @Test func jointPastRightEdgeIsOut() {
        var b = Body(); b.override = [.leftKnee: kp(0.98, 0.3)]
        #expect(assess(b).sidesInFrame == false)
    }

    @Test func jointPastLeftEdgeIsOut() {
        var b = Body(); b.override = [.nose: kp(0.02, 0.85)]
        #expect(assess(b).sidesInFrame == false)
    }

    @Test func rangeIsClosed() {
        let m = config.sideMargin
        var lo = Body(); lo.override = [.nose: kp(m, 0.85)]
        #expect(assess(lo).sidesInFrame == true)
        lo.override = [.nose: kp(m.nextDown, 0.85)]
        #expect(assess(lo).sidesInFrame == false)
        var hi = Body(); hi.override = [.leftKnee: kp(1 - m, 0.3)]
        #expect(assess(hi).sidesInFrame == true)
        hi.override = [.leftKnee: kp((1 - m).nextUp, 0.3)]
        #expect(assess(hi).sidesInFrame == false)
    }

    @Test func lowConfidenceJointOutsideIsIgnored() {
        var b = Body(); b.override = [.leftShoulder: kp(0.99, 0.75, 0.1)]
        #expect(assess(b).sidesInFrame == true)
    }
}

@Suite("C2 FramingAssessor: body height")
struct FramingAssessorBodyHeightTests {
    @Test func noseToLowestAnkle() {
        var b = Body(); b.noseY = 0.8
        b.override = [.leftAnkle: kp(0.48, 0.15), .rightAnkle: kp(0.48, 0.1)]
        #expect(near(assess(b).bodyHeightFraction, 0.7))
    }

    @Test func neckWhenNoseMissing() {
        var b = Body(); b.omit = [.nose]; b.neckY = 0.75
        #expect(near(assess(b).bodyHeightFraction, 0.65))
    }

    @Test func lowConfidenceAnkleIsNotTheLowest() {
        var b = Body(); b.noseY = 0.8
        b.override = [.leftAnkle: kp(0.48, 0.15), .rightAnkle: kp(0.48, 0.05, 0.1)]
        #expect(near(assess(b).bodyHeightFraction, 0.65))
    }

    @Test func nilWithoutHeadOrAnkle() {
        var noHead = Body(); noHead.omit = [.nose, .neck]
        #expect(assess(noHead).bodyHeightFraction == nil)
        var noFeet = Body(); noFeet.omit = [.leftAnkle, .rightAnkle]
        #expect(assess(noFeet).bodyHeightFraction == nil)
    }
}

@Suite("C2 FramingAssessor: subject and competing person")
struct FramingAssessorSubjectTests {
    // Subject box 0.25 x 0.5 = 0.125 (all exact binary fractions, so area ratios are exact).
    private let subject = boxPerson(minX: 0.25, maxX: 0.5, minY: 0.125, maxY: 0.625, noseY: 0.875)

    @Test func subjectIsTheLargestLowerBodyBoxInAnyOrder() {
        let small = boxPerson(minX: 0.75, maxX: 0.8125, minY: 0.25, maxY: 0.375, noseY: 0.5)
        for people in [[small, subject], [subject, small]] {
            let o = assess(people)
            #expect(o.personCount == 2)
            #expect(near(o.bodyHeightFraction, 0.875 - 0.125))
        }
    }

    @Test func headJointsDoNotInflateTheBox() {
        // A small lower body with a very high nose loses to a bigger lower body with a lower nose.
        let tallHead = boxPerson(minX: 0.75, maxX: 0.8125, minY: 0.25, maxY: 0.375, noseY: 0.93)
        let o = assess([tallHead, subject])
        #expect(near(o.bodyHeightFraction, 0.75))
    }

    @Test func otherAtExactlyHalfIsCompeting() {
        let other = boxPerson(minX: 0.75, maxX: 0.875, minY: 0.125, maxY: 0.625)  // 0.125 x 0.5 = 0.0625
        #expect(assess([subject, other]).competingPerson == true)
        #expect(assess([other, subject]).competingPerson == true)
    }

    @Test func otherAboveHalfIsCompeting() {
        let other = boxPerson(minX: 0.625, maxX: 0.8125, minY: 0.125, maxY: 0.625)  // 0.1875 x 0.5 = 0.09375 (0.75x)
        #expect(assess([subject, other]).competingPerson == true)
    }

    @Test func smallBystanderIsNotCompeting() {
        let other = boxPerson(minX: 0.75, maxX: 0.875, minY: 0.25, maxY: 0.5)  // 0.125 x 0.25 = 0.03125 (0.25x)
        let o = assess([subject, other])
        #expect(o.personCount == 2)
        #expect(o.competingPerson == false)
    }

    /// 3(c): a zero-area other person never competes, even against a zero-area subject (0 >= 0.5 x 0 must not count).
    @Test func zeroAreaOtherNeverCompetes() {
        let line = boxPerson(minX: 0.75, maxX: 0.75, minY: 0.125, maxY: 0.625)       // width 0
        let point: [Joint: Keypoint] = [.leftHip: kp(0.8, 0.4)]                         // one joint
        #expect(assess([subject, line]).competingPerson == false)
        #expect(assess([subject, point]).competingPerson == false)
        let zeroSubject = boxPerson(minX: 0.25, maxX: 0.25, minY: 0.125, maxY: 0.625)  // width 0
        let o = assess([zeroSubject, line])
        #expect(o.personCount == 2)
        #expect(o.competingPerson == false)
        #expect(assess([line, zeroSubject]).competingPerson == false)
        #expect(assess([zeroSubject, point]).competingPerson == false)
    }

    @Test func singlePersonIsNotCompeting() {
        #expect(assess([subject]).competingPerson == false)
    }

    @Test func anyOneOfSeveralOthersCanCompete() {
        let tiny = boxPerson(minX: 0.75, maxX: 0.8125, minY: 0.25, maxY: 0.375)
        let big = boxPerson(minX: 0.625, maxX: 0.8125, minY: 0.125, maxY: 0.625)
        let a = assess([tiny, subject, tiny])
        #expect(a.personCount == 3)
        #expect(a.competingPerson == false)
        #expect(assess([tiny, subject, big]).competingPerson == true)
    }

    @Test func fractionIsConfigurable() {
        var c = config; c.competingPersonBoxFraction = 0.8
        let other = boxPerson(minX: 0.625, maxX: 0.8125, minY: 0.125, maxY: 0.625)  // 0.75x
        #expect(assess([subject, other], configuration: c).competingPerson == false)
    }

    @Test func checksAreAboutTheSubjectNotTheOthers() {
        // A bystander cut off at the bottom-left does not make the subject's feet or sides bad.
        let cutOff: [Joint: Keypoint] = [.leftHip: kp(0.01, 0.2), .leftKnee: kp(0.04, 0.1), .leftAnkle: kp(0.02, 0.0)]
        let o = assess([Body().keypoints, cutOff])
        #expect(o.feetInFrame == true)
        #expect(o.sidesInFrame == true)
        #expect(o.headInFrame == true)
    }
}

@Suite("C2 FramingAssessor: thigh sample and front ratio")
struct FramingAssessorThighTests {
    private func thighBody(hip: (Double, Double), knee: (Double, Double)) -> Body {
        var b = Body()
        b.override = [.leftHip: kp(hip.0, hip.1), .rightHip: kp(hip.0, hip.1),
                      .leftKnee: kp(knee.0, knee.1), .rightKnee: kp(knee.0, knee.1)]
        return b
    }

    @Test(arguments: [0.5, 9.0 / 16.0, 1.0, 2.0])
    func horizontalThighIsScaledByAspect(aspect: Double) {
        let o = assess(thighBody(hip: (0.5, 0.5), knee: (0.6, 0.5)), aspect: aspect)
        #expect(near(o.thighSample, 0.1 * aspect))
    }

    @Test(arguments: [9.0 / 16.0, 16.0 / 9.0])
    func verticalThighIsNotScaled(aspect: Double) {
        let o = assess(thighBody(hip: (0.5, 0.5), knee: (0.5, 0.25)), aspect: aspect)
        #expect(near(o.thighSample, 0.25))
    }

    @Test func diagonalThighUsesAspectCorrectedDistance() {
        let aspect = 9.0 / 16.0
        let o = assess(thighBody(hip: (0.4, 0.5), knee: (0.6, 0.3)), aspect: aspect)
        #expect(near(o.thighSample, ((0.2 * aspect) * (0.2 * aspect) + 0.2 * 0.2).squareRoot()))
    }

    @Test func oneValidSideIsEnough() {
        var b = thighBody(hip: (0.5, 0.5), knee: (0.5, 0.25))
        b.omit = [.rightKnee]
        #expect(near(assess(b).thighSample, 0.25))
        // Left hip below validConfidence: the right side is used.
        var dim = thighBody(hip: (0.5, 0.5), knee: (0.5, 0.25))
        dim.override[.leftHip] = kp(0.5, 0.5, 0.1)
        #expect(near(assess(dim).thighSample, 0.25))
    }

    /// 3(d): with both sides valid, the side with the higher hip + knee confidence wins; a tie goes to the left.
    @Test func higherHipKneeConfidenceSideWins() {
        // Left thigh 0.2, right thigh 0.3 (vertical, aspect 1).
        func body(left: Double, right: Double) -> Body {
            var b = Body()
            b.override = [.leftHip: kp(0.45, 0.5, left), .leftKnee: kp(0.45, 0.3, left),
                          .rightHip: kp(0.55, 0.6, right), .rightKnee: kp(0.55, 0.3, right)]
            return b
        }
        #expect(near(assess(body(left: 0.8, right: 0.9)).thighSample, 0.3))
        #expect(near(assess(body(left: 0.9, right: 0.8)).thighSample, 0.2))
        #expect(near(assess(body(left: 0.9, right: 0.9)).thighSample, 0.2), "tie -> left")
        // Hip + knee sum decides, not either joint alone: left 0.95 + 0.5 = 1.45 < right 0.75 + 0.75 = 1.5.
        var mixed = body(left: 0.95, right: 0.75)
        mixed.override[.leftKnee] = kp(0.45, 0.3, 0.5)
        #expect(near(assess(mixed).thighSample, 0.3))
        // Ankles and upper body do not take part.
        var ankles = body(left: 0.9, right: 0.9)
        ankles.confidence = [.leftAnkle: 0.31, .rightAnkle: 1.0]
        #expect(near(assess(ankles).thighSample, 0.2))
    }

    @Test func noValidSideGivesNilThighAndRatio() {
        var b = Body(); b.omit = [.leftKnee, .rightHip]
        let o = assess(b)
        #expect(o.thighSample == nil)
        #expect(o.frontRatio == nil)
        #expect(o.personCount == 1)
    }

    @Test(arguments: [Double.nan, .infinity, 0, -1])
    func badAspectGivesNilThighAndRatio(aspect: Double) {
        let o = assess(Body(), aspect: aspect)
        #expect(o.thighSample == nil)
        #expect(o.frontRatio == nil)
        #expect(o.personCount == 1)
    }

    @Test func frontOnBodyRatioUsesThisFramesThigh() {
        // Shoulders 0.2 apart, hips 0.1 apart, thigh 0.2 on both sides (aspect 1): (1.0 + 0.5) / 2 = 0.75.
        var b = Body(); b.shoulderSep = 0.2; b.hipSep = 0.1; b.kneeSep = 0.1; b.kneeDX = 0
        b.hipY = 0.5; b.kneeY = 0.3
        let o = assess(b)
        #expect(near(o.thighSample, 0.2))
        #expect(near(o.frontRatio, 0.75))
    }

    @Test(arguments: [9.0 / 16.0, 1.0, 16.0 / 9.0])
    func frontRatioIsTheSharedRule(aspect: Double) throws {
        var b = Body(); b.shoulderSep = 0.12; b.hipSep = 0.08; b.kneeSep = 0.06
        let o = assess(b, aspect: aspect)
        let thigh = try #require(o.thighSample)
        let expected = FrontViewRule.separationRatio(keypoints: b.keypoints, aspect: aspect, thigh: thigh,
                                                     configuration: SquatAnalyzer.Configuration())
        #expect(o.frontRatio != nil)
        #expect(o.frontRatio == expected)
    }

    @Test func frontRatioNilWithoutShoulderOrHipPair() {
        // Right hip dim -> no hip pair; right shoulder missing -> no shoulder pair; left thigh still valid.
        var b = Body()
        b.omit = [.rightShoulder]
        b.confidence = [.rightHip: 0.1]
        let o = assess(b)
        #expect(o.thighSample != nil)
        #expect(o.frontRatio == nil)
    }
}

@Suite("C2 FramingAssessor: lower-body confidence")
struct FramingAssessorConfidenceTests {
    @Test func meanOfSixLowerBodyJoints() {
        #expect(near(assess(Body()).lowerBodyConfidence, 0.9))
        var b = Body(); b.confidence = [.leftAnkle: 0.3, .rightAnkle: 0.3]
        #expect(near(assess(b).lowerBodyConfidence, (4 * 0.9 + 2 * 0.3) / 6))
    }

    @Test func missingJointsCountAsZero() {
        var b = Body(); b.omit = [.leftAnkle, .rightAnkle]
        #expect(near(assess(b).lowerBodyConfidence, 4 * 0.9 / 6))
    }

    @Test func upperBodyIsIgnored() {
        var b = Body(); b.confidence = [.nose: 0.1, .neck: 0.1, .leftShoulder: 0.1, .rightShoulder: 0.1]
        #expect(near(assess(b).lowerBodyConfidence, 0.9))
    }
}

@Suite("C2 FramingAssessor: tilt from gravity")
struct FramingAssessorTiltTests {
    private func rad(_ d: Double) -> Double { d * .pi / 180 }

    @Test func uprightIsZeroZero() throws {
        let t = try #require(FramingAssessor.tilt(gravity: GravityVector(x: 0, y: -1, z: 0)))
        #expect(abs(t.rollDegrees) < 1e-9)
        #expect(abs(t.pitchDegrees) < 1e-9)
    }

    @Test(arguments: [5.0, -5.0, 3.0, 30.0])
    func rollAboutTheCameraAxis(deg: Double) throws {
        let t = try #require(FramingAssessor.tilt(gravity: GravityVector(x: sin(rad(deg)), y: -cos(rad(deg)), z: 0)))
        #expect(abs(t.rollDegrees - deg) <= 0.1)
        #expect(abs(t.pitchDegrees) <= 0.1)
    }

    @Test(arguments: [20.0, -20.0, 10.0])
    func pitchTowardOrAway(deg: Double) throws {
        let t = try #require(FramingAssessor.tilt(gravity: GravityVector(x: 0, y: -cos(rad(deg)), z: -sin(rad(deg)))))
        #expect(abs(t.pitchDegrees - deg) <= 0.1)
        #expect(abs(t.rollDegrees) <= 0.1)
    }

    @Test func magnitudeDoesNotMatter() throws {
        let g = 0.97
        let t = try #require(FramingAssessor.tilt(gravity: GravityVector(x: g * sin(rad(5)), y: -g * cos(rad(5)), z: 0)))
        #expect(abs(t.rollDegrees - 5) <= 0.1)
    }

    @Test func zeroOrNonFiniteGravityIsUnknown() {
        #expect(FramingAssessor.tilt(gravity: GravityVector(x: 0, y: 0, z: 0)) == nil)
        #expect(FramingAssessor.tilt(gravity: GravityVector(x: .nan, y: -1, z: 0)) == nil)
        #expect(FramingAssessor.tilt(gravity: GravityVector(x: 0, y: -.infinity, z: 0)) == nil)
    }

    @Test func assessReportsTilt() {
        let o = assess([Body().keypoints], gravity: GravityVector(x: sin(rad(5)), y: -cos(rad(5)), z: 0))
        #expect(near(o.rollDegrees, 5, 0.1))
        #expect(near(o.pitchDegrees, 0, 0.1))
    }

    @Test func noGravityGivesNilTilt() {
        let o = assess([Body().keypoints], gravity: nil)
        #expect(o.rollDegrees == nil)
        #expect(o.pitchDegrees == nil)
    }
}

@Suite("C2 FrontViewRule.thighLength")
struct ThighLengthHelperTests {
    @Test func aspectCorrectedDistance() {
        #expect(near(FrontViewRule.thighLength(hip: kp(0.5, 0.5), knee: kp(0.5, 0.3), aspect: 9.0 / 16.0), 0.2))
        #expect(near(FrontViewRule.thighLength(hip: kp(0.5, 0.5), knee: kp(0.6, 0.5), aspect: 0.5), 0.05))
        #expect(near(FrontViewRule.thighLength(hip: kp(0.4, 0.5), knee: kp(0.6, 0.35), aspect: 2), (0.4 * 0.4 + 0.15 * 0.15).squareRoot()))
    }

    @Test func confidenceIsTheCallersJob() {
        #expect(near(FrontViewRule.thighLength(hip: kp(0.5, 0.5, 0), knee: kp(0.5, 0.3, 0), aspect: 1), 0.2))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, 0, -1])
    func badAspectIsNil(aspect: Double) {
        #expect(FrontViewRule.thighLength(hip: kp(0.5, 0.5), knee: kp(0.6, 0.3), aspect: aspect) == nil)
    }

    @Test(arguments: [Double.nan, .infinity])
    func nonFiniteCoordinateIsNil(bad: Double) {
        #expect(FrontViewRule.thighLength(hip: kp(bad, 0.5), knee: kp(0.5, 0.3), aspect: 1) == nil)
        #expect(FrontViewRule.thighLength(hip: kp(0.5, 0.5), knee: kp(0.5, bad), aspect: 1) == nil)
    }

    @Test func overflowIsNil() {
        let r = FrontViewRule.thighLength(hip: kp(-Double.greatestFiniteMagnitude, 0.5),
                                          knee: kp(Double.greatestFiniteMagnitude, 0.3), aspect: 2)
        #expect(r == nil)
    }

    /// Same definition as the analyzer: the median of the helper over the chosen side's valid frames is the
    /// analyzer's `trace.thighLength`.
    @Test(arguments: [9.0 / 16.0, 1.0, 16.0 / 9.0])
    func matchesTheAnalyzersThigh(aspect: Double) throws {
        var s = SyntheticSquat()
        s.aspectRatio = aspect
        s.noiseSigma = 0.003
        let frames = s.frames()
        let (result, trace) = SquatAnalyzer().analyzeWithTrace(frames: frames, imageAspectRatio: aspect)
        let side = try #require(result.sideUsed)
        let (hj, kj): (Joint, Joint) = side == .left ? (.leftHip, .leftKnee) : (.rightHip, .rightKnee)
        let samples = SquatAnalyzer.sortedUnique(frames).compactMap { f -> Double? in
            guard let h = f.keypoints[hj], let k = f.keypoints[kj], h.confidence >= vc, k.confidence >= vc else { return nil }
            return FrontViewRule.thighLength(hip: h, knee: k, aspect: aspect)
        }
        let median = try #require(Geometry.median(samples))
        #expect(abs(median - trace.thighLength) <= 1e-12 * max(1, trace.thighLength))
    }
}
