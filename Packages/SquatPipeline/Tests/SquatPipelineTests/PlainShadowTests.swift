import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: `PlainShadow.poseFrames` (plan Finding 3). FAILING FIRST: the stub returns empty frames.
@Suite("PlainShadow")
struct PlainShadowTests {
    private let wide = 16.0 / 9.0

    private func chosen(_ people: [PersonDetection?]) -> [PoseFrame] {
        people.enumerated().map { PoseFrame(time: Double($0.offset) / 30, keypoints: $0.element?.joints ?? [:]) }
    }

    private func times(_ n: Int) -> [TimeInterval] { (0..<n).map { Double($0) / 30 } }

    private func shadow(_ chosenPeople: [PersonDetection?], _ plain: [[PersonDetection]], aspect: Double? = nil,
                        tolerance: Double? = nil) -> [PoseFrame] {
        if let tolerance {
            return PlainShadow.poseFrames(
                chosen: chosen(chosenPeople), plain: plain, times: times(chosenPeople.count),
                imageAspectRatio: aspect ?? wide, tolerance: tolerance)
        }
        return PlainShadow.poseFrames(
            chosen: chosen(chosenPeople), plain: plain, times: times(chosenPeople.count), imageAspectRatio: aspect ?? wide)
    }

    @Test func takesTheNearestPlainDetection() {
        let near = MirrorScene.person(0.62)
        let far = MirrorScene.person(0.9)
        let out = shadow([MirrorScene.person(0.6)], [[far, near]])
        #expect(out.count == 1)
        #expect(out[0].keypoints == near.joints)
        #expect(out[0].time == 0)
    }

    @Test func detectionsBeyondTheToleranceAreIgnored() {
        // dx 0.07 * aspect 1.778 = 0.124 > 0.1
        let out = shadow([MirrorScene.person(0.6)], [[MirrorScene.person(0.67)]])
        #expect(out[0].keypoints.isEmpty)
    }

    @Test func theDistanceIsAspectCorrected() {
        // The same dx 0.07 at aspect 1.0 is 0.07 <= 0.1: inside.
        let d = MirrorScene.person(0.67)
        let out = shadow([MirrorScene.person(0.6)], [[d]], aspect: 1.0)
        #expect(out[0].keypoints == d.joints)
    }

    @Test func aDetectionExactlyOnTheToleranceIsKept() {
        let d = MirrorScene.person(0.7)  // dx 0.1 at aspect 1.0, distance 0.1 (inclusive)
        let out = shadow([MirrorScene.person(0.6)], [[d]], aspect: 1.0, tolerance: 0.1 + 1e-9)
        #expect(out[0].keypoints == d.joints)
    }

    @Test func aChosenFrameWithoutAnAnchorGetsAnEmptyShadowFrame() {
        let out = shadow([nil, MirrorScene.person(0.6)], [[MirrorScene.person(0.6)], [MirrorScene.person(0.6)]])
        #expect(out.count == 2)
        #expect(out[0].keypoints.isEmpty, "no chosen anchor: conservative empty frame")
        #expect(!out[1].keypoints.isEmpty)
        #expect(out.map(\.time) == times(2))
    }

    @Test func missingOrEmptyPlainFramesGiveEmptyShadowFrames() {
        let p = MirrorScene.person(0.6)
        let out = shadow([p, p, p], [[p], []])  // plain shorter than chosen, and one empty frame
        #expect(out.count == 3)
        #expect(!out[0].keypoints.isEmpty)
        #expect(out[1].keypoints.isEmpty)
        #expect(out[2].keypoints.isEmpty)
    }

    @Test func theNearestOfTwoCloseDetectionsWinsAndTheOtherPersonIsNotMixedIn() {
        let a = MirrorScene.person(0.58, joints: [.leftHip, .rightHip, .leftKnee])
        let b = MirrorScene.person(0.64, joints: [.leftHip, .rightHip, .leftAnkle])
        let out = shadow([MirrorScene.person(0.6)], [[b, a]])
        #expect(out[0].keypoints == a.joints, "0.02 away beats 0.04 away; joints are one person's, never merged")
    }

    @Test func noChosenFramesGivesNoShadowFrames() {
        #expect(shadow([], [[MirrorScene.person(0.6)]]).isEmpty)
    }
}
