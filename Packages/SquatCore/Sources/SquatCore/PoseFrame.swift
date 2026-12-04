import Foundation

/// The detected pose at one instant of the video.
///
/// Keypoints use the bottom-left, y-up convention documented on `Keypoint`.
/// Vision's hip approximates the hip crease.
public struct PoseFrame: Sendable, Equatable {
    /// Presentation time in seconds. Frames may be unevenly spaced (variable frame rate).
    public var time: TimeInterval
    /// Detected joints. A missing key means the joint was not detected.
    public var keypoints: [Joint: Keypoint]

    /// Creates a frame at `time` seconds with the given detections.
    public init(time: TimeInterval, keypoints: [Joint: Keypoint]) {
        self.time = time
        self.keypoints = keypoints
    }
}
