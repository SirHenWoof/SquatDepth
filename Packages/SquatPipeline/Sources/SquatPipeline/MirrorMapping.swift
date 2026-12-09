import SquatCore
import Vision

// NOTE: imports Vision, so SquatCore's joint type is written `SquatCore.Joint`.

/// Maps detections made on a horizontally mirrored image (Vision `.upMirrored`) back to the original image:
/// x -> 1 - x (normalized, so no image size or aspect ratio is involved), y and confidence unchanged, and
/// every left/right joint swapped (a mirrored person's anatomical left is the real person's right).
public enum MirrorMapping {
    private typealias Name = VNHumanBodyPoseObservation.JointName

    private static let nameSwap: [Name: Name] = {
        let pairs: [(Name, Name)] = [
            (.leftEye, .rightEye), (.leftEar, .rightEar), (.leftShoulder, .rightShoulder),
            (.leftElbow, .rightElbow), (.leftWrist, .rightWrist), (.leftHip, .rightHip),
            (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle),
        ]
        var m: [Name: Name] = [:]
        for (l, r) in pairs { m[l] = r; m[r] = l }
        return m
    }()

    private static func swapped(_ joint: SquatCore.Joint) -> SquatCore.Joint {
        switch joint {
        case .nose: .nose
        case .neck: .neck
        case .leftShoulder: .rightShoulder
        case .rightShoulder: .leftShoulder
        case .leftHip: .rightHip
        case .rightHip: .leftHip
        case .leftKnee: .rightKnee
        case .rightKnee: .leftKnee
        case .leftAnkle: .rightAnkle
        case .rightAnkle: .leftAnkle
        }
    }

    /// Raw Vision person: swaps every left/right joint name (shoulder, elbow, wrist, hip, knee, ankle, eye,
    /// ear) and flips x. Applies NO confidence floor (that stays in `VisionJointMapping.joints(from:)`), and
    /// keeps `neck`, `nose`, `root` (and any unpaired name) under their own names.
    public static func unmirror(_ person: VisionPerson) -> VisionPerson {
        var out: VisionPerson = [:]
        out.reserveCapacity(person.count)
        for (name, p) in person {
            out[nameSwap[name] ?? name] = VisionPoint(x: 1 - p.x, y: p.y, confidence: p.confidence)
        }
        return out
    }

    /// Mapped SquatCore joints: swaps left/right, x -> 1 - x, y and confidence unchanged. Keypoints with
    /// confidence below `VisionJointMapping.confidenceFloor` are dropped (the floor itself is kept).
    public static func unmirror(_ joints: [SquatCore.Joint: Keypoint]) -> [SquatCore.Joint: Keypoint] {
        var out: [SquatCore.Joint: Keypoint] = [:]
        out.reserveCapacity(joints.count)
        for (joint, k) in joints where k.confidence >= VisionJointMapping.confidenceFloor {
            out[swapped(joint)] = Keypoint(x: 1 - k.x, y: k.y, confidence: k.confidence)
        }
        return out
    }
}
