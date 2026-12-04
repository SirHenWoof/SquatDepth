/// A swappable pose-estimation backend.
public protocol PoseProvider<Frame>: Sendable {
    /// The input type (e.g. a pixel buffer wrapper) defined by the concrete provider.
    associatedtype Frame: Sendable

    /// Detects joints in one frame. Undetected joints are omitted from the result.
    /// Keypoints must use the convention documented on `Keypoint`.
    func detect(in frame: Frame) async throws -> [Joint: Keypoint]
}
