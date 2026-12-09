import Foundation
import SquatCore

/// "Plain shadow frames" for reconciling a mirrored subject (mirror-pass T3, plan Finding 3).
///
/// CONTRACT (Tests/SquatPipelineTests/PlainShadowTests.swift): one `PoseFrame` per entry of `chosen`, with
/// `time` from `times`. For frame i the keypoints are the joints of the detection in `plain[i]` whose anchor
/// (`PersonDetection.anchor`) is nearest, aspect-corrected (`hypot(dx * aspect, dy)`), to the anchor of
/// `chosen[i].keypoints`, provided that distance is <= `tolerance`. Empty keypoints when the chosen frame has no
/// anchor, `plain[i]` is missing/empty, or nothing is within tolerance. Ties go to the earlier detection.
/// T3 STUB: returns frames with empty keypoints.
public enum PlainShadow {
    public static func poseFrames(
        chosen: [PoseFrame], plain: [[PersonDetection]], times: [TimeInterval],
        imageAspectRatio: Double, tolerance: Double = SubjectSelection.Config().pointTolerance
    ) -> [PoseFrame] {
        times.map { PoseFrame(time: $0, keypoints: [:]) }
    }
}
