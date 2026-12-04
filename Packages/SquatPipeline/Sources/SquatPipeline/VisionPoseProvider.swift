import CoreGraphics
import Foundation
import SquatCore
import Vision

// NOTE: newer SDKs export a `Vision.Joint`, so SquatCore's type must be written `SquatCore.Joint` in files that import Vision.

// STUB (tester): declarations only. The cv-engineer implements; tests define the contract.

/// A raw Vision recognized point (already bottom-left origin, y up).
public struct VisionPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var confidence: Double

    public init(x: Double, y: Double, confidence: Double) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}

/// One person's joints as Vision reports them. Pure data so mapping is testable without images.
public typealias VisionPerson = [VNHumanBodyPoseObservation.JointName: VisionPoint]

public enum VisionJointMapping {
    /// Joints with confidence strictly below this are omitted.
    public static let confidenceFloor: Double = 0.1

    /// Maps Vision joints to SquatCore joints. Coordinates pass through UNCHANGED (no flip), confidence
    /// passes through unchanged, left/right are not swapped, joints below the floor and joints
    /// SquatCore does not model are omitted.
    public static func joints(from person: VisionPerson) -> [SquatCore.Joint: Keypoint] {
        [:]  // stub
    }
}

/// Chooses which person to analyze when Vision reports several. Stateful so the choice is stable.
///
/// Rule: first call with any candidates picks the LARGEST by bounding-box area over the
/// hip/knee/ankle joints present. Later calls pick the candidate whose hip is NEAREST to the
/// previously chosen subject's hip (continuity), regardless of size or order. No candidates => [:].
public struct SubjectSelector: Sendable {
    public init() {}

    public mutating func select(from people: [[SquatCore.Joint: Keypoint]]) -> [SquatCore.Joint: Keypoint] {
        [:]  // stub
    }
}

/// Vision-backed pose provider (VNDetectHumanBodyPoseRequest). Frame = decoded video frame.
public final class VisionPoseProvider: PoseProvider, @unchecked Sendable {
    public init() {}

    public func detect(in frame: VideoFrame) async throws -> [SquatCore.Joint: Keypoint] {
        throw PipelineStubError.notImplemented
    }
}
