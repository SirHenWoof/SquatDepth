import CoreGraphics
import Foundation
import SquatPipeline

/// Crop rectangle for a person card (picker cards, T3). Pure. STUB: returns nil until implemented.
/// Contract: Tests/SquatUITests/PersonCardCropTests.swift.
public enum PersonCardCrop {
    /// Padding on each side, as a fraction of the box width (x) and height (y).
    public static let cardPadFraction = 0.15
    /// Card width / height.
    public static let cardAspect = 3.0 / 4.0
    /// Minimum crop height as a fraction of the image height.
    public static let minHeightFraction = 0.25

    /// Integer pixel rect, top-left origin, inside the image; nil for unusable input.
    public static func rect(forBox box: NormalizedBox, imageSize: CGSize) -> CGRect? {
        nil
    }
}
