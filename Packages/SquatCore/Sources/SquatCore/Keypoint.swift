import Foundation

/// A detected landmark position and its detection confidence.
///
/// COORDINATE CONVENTION (same as Apple Vision, so the Vision adapter does not flip):
/// - `x` and `y` are normalized to [0, 1] relative to the image.
/// - Origin is the BOTTOM-LEFT; `y` increases UPWARD.
/// - "Below" therefore means a SMALLER `y` (a hip below the knee has `hip.y < knee.y`).
/// - Because the image is not square, distances and angles must scale `x` by the
///   aspect ratio (width / height); see `SquatAnalyzer.analyze(frames:imageAspectRatio:)`.
/// - Overlay UI must flip `y` when drawing in top-left-origin coordinates.
///
/// Vision's hip approximates the hip crease, not the bony hip point.
public struct Keypoint: Sendable, Equatable {
    /// Normalized horizontal position, 0 = left edge.
    public var x: Double
    /// Normalized vertical position, 0 = bottom edge, increasing upward.
    public var y: Double
    /// Detection confidence in 0...1.
    public var confidence: Double

    /// Creates a keypoint in bottom-left-origin normalized coordinates.
    public init(x: Double, y: Double, confidence: Double) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}
