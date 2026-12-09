import SquatCore
import Vision

// NOTE: imports Vision, so SquatCore's joint type is written `SquatCore.Joint`.

/// Maps detections made on a horizontally mirrored image (Vision `.upMirrored`) back to the original image.
///
/// STUB (T1 tests): the functions below return their input unchanged so the tests fail. The engineer
/// implements: x -> 1 - x, y and confidence unchanged, left/right swapped (every paired joint), no change to
/// anything else.
public enum MirrorMapping {
    /// Raw Vision person: swaps every left/right joint name (shoulder, elbow, wrist, hip, knee, ankle, eye,
    /// ear) and flips x. Applies NO confidence floor (that stays in `VisionJointMapping.joints(from:)`), and
    /// keeps `neck`, `nose`, `root` under their own names.
    public static func unmirror(_ person: VisionPerson) -> VisionPerson {
        person
    }

    /// Mapped SquatCore joints: swaps left/right, x -> 1 - x, y and confidence unchanged. Keypoints with
    /// confidence below `VisionJointMapping.confidenceFloor` are dropped (the floor itself is kept).
    public static func unmirror(_ joints: [SquatCore.Joint: Keypoint]) -> [SquatCore.Joint: Keypoint] {
        joints
    }
}
