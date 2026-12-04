import Foundation
import SquatCore
import Testing
import Vision
@testable import SquatPipeline

// NOTE: this file imports Vision, which also exports a `Joint`; SquatCore's type is written `SquatCore.Joint`.
private typealias Name = VNHumanBodyPoseObservation.JointName
typealias CoreJoint = SquatCore.Joint

private let pairs: [(Name, CoreJoint)] = [
    (.nose, .nose), (.neck, .neck),
    (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
    (.leftHip, .leftHip), (.rightHip, .rightHip),
    (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
    (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
]

private func pt(_ x: Double, _ y: Double, _ c: Double = 0.9) -> VisionPoint { VisionPoint(x: x, y: y, confidence: c) }

// MARK: - Mapping

@Suite("Vision joint mapping")
struct VisionJointMappingTests {
    @Test func allTenJointsMapWithDistinctValues() {
        var person: VisionPerson = [:]
        for (i, (name, _)) in pairs.enumerated() {
            person[name] = pt(0.05 + Double(i) * 0.09, 0.95 - Double(i) * 0.08, 0.5 + Double(i) * 0.04)
        }
        let out = VisionJointMapping.joints(from: person)
        #expect(out.count == 10)
        for (i, (_, joint)) in pairs.enumerated() {
            let k = out[joint]
            #expect(k?.x == 0.05 + Double(i) * 0.09, "\(joint) x")
            #expect(k?.y == 0.95 - Double(i) * 0.08, "\(joint) y")
            #expect(k?.confidence == 0.5 + Double(i) * 0.04, "\(joint) confidence")
        }
    }

    @Test(arguments: pairs.map { $0.1 })
    func eachJointMapsAloneToItself(joint: CoreJoint) throws {
        let name = try #require(pairs.first { $0.1 == joint }?.0)
        let out = VisionJointMapping.joints(from: [name: pt(0.3, 0.6, 0.77)])
        #expect(out == [joint: Keypoint(x: 0.3, y: 0.6, confidence: 0.77)])
    }

    @Test func leftAndRightAreNotSwapped() {
        let person: VisionPerson = [
            .leftHip: pt(0.2, 0.5), .rightHip: pt(0.8, 0.5),
            .leftKnee: pt(0.25, 0.3), .rightKnee: pt(0.75, 0.3),
            .leftAnkle: pt(0.3, 0.1), .rightAnkle: pt(0.7, 0.1),
            .leftShoulder: pt(0.1, 0.8), .rightShoulder: pt(0.9, 0.8),
        ]
        let out = VisionJointMapping.joints(from: person)
        #expect(out[.leftHip]?.x == 0.2 && out[.rightHip]?.x == 0.8)
        #expect(out[.leftKnee]?.x == 0.25 && out[.rightKnee]?.x == 0.75)
        #expect(out[.leftAnkle]?.x == 0.3 && out[.rightAnkle]?.x == 0.7)
        #expect(out[.leftShoulder]?.x == 0.1 && out[.rightShoulder]?.x == 0.9)
    }

    @Test func coordinatesPassThroughUnchangedNoYFlip() {
        let out = VisionJointMapping.joints(from: [.leftHip: pt(0.2, 0.9)])
        #expect(out[.leftHip]?.x == 0.2)
        #expect(out[.leftHip]?.y == 0.9, "Vision is already bottom-left y-up; y must NOT become 0.1")
    }

    @Test func confidencePassesThroughUnchanged() {
        let out = VisionJointMapping.joints(from: [.nose: pt(0.5, 0.5, 0.3737)])
        #expect(out[.nose]?.confidence == 0.3737)
    }

    @Test func floorIsOnePointOne() {
        #expect(VisionJointMapping.confidenceFloor == 0.1)
    }

    @Test func jointsBelowConfidenceFloorAreOmitted() {
        let out = VisionJointMapping.joints(from: [
            .leftHip: pt(0.2, 0.5, 0.0),
            .rightHip: pt(0.3, 0.5, 0.05),
            .leftKnee: pt(0.4, 0.5, 0.0999),
            .rightKnee: pt(0.5, 0.5, 0.11),
        ])
        #expect(out[.leftHip] == nil)
        #expect(out[.rightHip] == nil)
        #expect(out[.leftKnee] == nil)
        #expect(out[.rightKnee] != nil)
    }

    @Test func confidenceExactlyAtFloorIsKept() {
        // Interpretation of "below the floor is omitted": the floor itself is kept.
        let out = VisionJointMapping.joints(from: [.leftHip: pt(0.2, 0.5, 0.1)])
        #expect(out[.leftHip] != nil)
    }

    @Test func lowConfidenceJointDoesNotAffectOthers() {
        let out = VisionJointMapping.joints(from: [.leftHip: pt(0.2, 0.5, 0.02), .leftKnee: pt(0.3, 0.3, 0.9)])
        #expect(out.keys.sorted { "\($0)" < "\($1)" } == [.leftKnee])
    }

    @Test func emptyPersonGivesEmptyDictionary() {
        #expect(VisionJointMapping.joints(from: [:]).isEmpty)
    }

    @Test func jointsSquatCoreDoesNotModelAreIgnored() {
        let out = VisionJointMapping.joints(from: [
            .leftEye: pt(0.4, 0.9), .rightEar: pt(0.6, 0.9), .root: pt(0.5, 0.5),
            .leftWrist: pt(0.2, 0.6), .rightElbow: pt(0.8, 0.7),
        ])
        #expect(out.isEmpty)
    }
}

// MARK: - Subject selection

/// A standing person: hips at hipY, knees/ankles below, scaled around x = cx.
private func body(cx: Double, scale s: Double, hipY: Double = 0.55, conf: Double = 0.9) -> [CoreJoint: Keypoint] {
    [
        .leftHip: Keypoint(x: cx - 0.02 * s, y: hipY, confidence: conf),
        .rightHip: Keypoint(x: cx + 0.02 * s, y: hipY, confidence: conf),
        .leftKnee: Keypoint(x: cx - 0.03 * s, y: hipY - 0.2 * s, confidence: conf),
        .rightKnee: Keypoint(x: cx + 0.03 * s, y: hipY - 0.2 * s, confidence: conf),
        .leftAnkle: Keypoint(x: cx - 0.03 * s, y: hipY - 0.4 * s, confidence: conf),
        .rightAnkle: Keypoint(x: cx + 0.03 * s, y: hipY - 0.4 * s, confidence: conf),
    ]
}

@Suite("Subject selection")
struct SubjectSelectorTests {
    @Test func noPeopleGivesEmptyKeypoints() {
        var sel = SubjectSelector()
        #expect(sel.select(from: []).isEmpty)
    }

    @Test func singlePersonIsReturnedUnchanged() {
        var sel = SubjectSelector()
        let a = body(cx: 0.5, scale: 1)
        #expect(sel.select(from: [a]) == a)
    }

    @Test func picksLargestByHipKneeAnkleBoundingBox() {
        var sel = SubjectSelector()
        let small = body(cx: 0.2, scale: 0.5)
        let large = body(cx: 0.7, scale: 1.2)
        let mid = body(cx: 0.45, scale: 0.8)
        #expect(sel.select(from: [small, large, mid]) == large)
    }

    @Test func largestIsNotFooledByShouldersAndFaceOutsideTheLowerBody() {
        var sel = SubjectSelector()
        var tallUpper = body(cx: 0.2, scale: 0.5)  // small legs...
        tallUpper[.nose] = Keypoint(x: 0.2, y: 0.99, confidence: 0.9)  // ...but a very high nose
        tallUpper[.leftShoulder] = Keypoint(x: 0.0, y: 0.95, confidence: 0.9)
        let largerLegs = body(cx: 0.7, scale: 1.0)
        #expect(sel.select(from: [tallUpper, largerLegs]) == largerLegs)
    }

    @Test func choiceIsIndependentOfInputOrder() {
        let a = body(cx: 0.3, scale: 0.7)
        let b = body(cx: 0.7, scale: 1.1)
        let c = body(cx: 0.5, scale: 0.9)
        for order in [[a, b, c], [c, b, a], [b, a, c], [b, c, a], [a, c, b], [c, a, b]] {
            var sel = SubjectSelector()
            #expect(sel.select(from: order) == b)
        }
    }

    @Test func doesNotSwitchSubjectWhenAnotherBecomesLarger() {
        var sel = SubjectSelector()
        // Frame 1: A is larger and gets chosen.
        let a1 = body(cx: 0.3, scale: 1.0)
        let b1 = body(cx: 0.75, scale: 0.9)
        #expect(sel.select(from: [a1, b1]) == a1)
        // Frame 2: A moved slightly; B is now larger (and listed first). Continuity keeps A.
        let a2 = body(cx: 0.31, scale: 0.85)
        let b2 = body(cx: 0.75, scale: 1.1)
        #expect(sel.select(from: [b2, a2]) == a2)
        // Frame 3: order flips again, still A.
        let a3 = body(cx: 0.32, scale: 0.8)
        let b3 = body(cx: 0.74, scale: 1.2)
        #expect(sel.select(from: [a3, b3]) == a3)
    }

    @Test func followsTheSubjectAsItMovesAcrossTheFrame() {
        var sel = SubjectSelector()
        let first = body(cx: 0.2, scale: 1.0)
        #expect(sel.select(from: [body(cx: 0.9, scale: 0.9), first]) == first)
        var cx = 0.2
        for _ in 0..<9 {
            cx += 0.05
            let subject = body(cx: cx, scale: 1.0)
            let biggerBystander = body(cx: 0.9, scale: 1.3)
            #expect(sel.select(from: [biggerBystander, subject]) == subject)
        }
    }

    @Test func subjectWithMissingFramesIsReacquiredByContinuity() {
        var sel = SubjectSelector()
        let a = body(cx: 0.3, scale: 1.0)
        let b = body(cx: 0.8, scale: 1.0)
        #expect(sel.select(from: [a, b]) == a)
        #expect(sel.select(from: []).isEmpty)  // nobody detected this frame
        let a2 = body(cx: 0.31, scale: 0.9)
        let b2 = body(cx: 0.8, scale: 1.3)
        #expect(sel.select(from: [b2, a2]) == a2, "after a gap the previous subject (nearest hip) should be re-picked")
    }
}

// MARK: - Integration

@Suite("VisionPoseProvider integration", .avExclusive, .timeLimit(.minutes(5)))
struct VisionPoseProviderIntegrationTests {
    @Test(.enabled(if: FixturePaths.firstVideo != nil,
                   "SKIPPED: no video in Fixtures/videos (fixtures are local-only; drop a squat clip there)"))
    func realVideoProducesPlausibleKeypoints() async throws {
        let url = try #require(FixturePaths.firstVideo)
        let provider = VisionPoseProvider()
        let result = try await VideoProcessor().process(url: url) { frame in
            try await provider.detect(in: frame)
        }
        #expect(result.poseFrames.count > 10)
        let detected = result.poseFrames.filter { $0.keypoints.count >= 4 }
        #expect(detected.count * 2 >= result.poseFrames.count, "person should be found in most frames")
        for pf in result.poseFrames {
            for (_, k) in pf.keypoints {
                #expect((0.0...1.0).contains(k.x) && (0.0...1.0).contains(k.y))
                #expect(k.confidence >= VisionJointMapping.confidenceFloor && k.confidence <= 1)
            }
        }
    }

    @Test func providerOnFrameWithoutPersonReturnsEmpty() async throws {
        // A generated frame of flat color has no person: expect [:] (not an error).
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 2, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let provider = VisionPoseProvider()
        let result = try await VideoProcessor().process(url: url) { try await provider.detect(in: $0) }
        #expect(result.poseFrames.count == 2)
        #expect(result.poseFrames.allSatisfy { $0.keypoints.isEmpty })
    }
}
