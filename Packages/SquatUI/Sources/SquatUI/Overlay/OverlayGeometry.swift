import CoreGraphics
import Foundation

/// A point in normalized IMAGE coordinates, Vision convention: x and y in 0...1, origin BOTTOM-LEFT,
/// y increases UPWARD (same as `Keypoint`).
struct NormalizedPoint: Sendable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Pure geometry mapping the analysed image onto the player view (no UIKit/AppKit, no AVFoundation).
enum OverlayGeometry {
    /// The rect the video occupies inside a view of size `bounds` under aspect-fit (AVPlayerLayer
    /// `.resizeAspect`): as large as possible, centred, letterbox/pillarbox bars on the other axis.
    /// In view coordinates (top-left origin, y down; origin of the view at (0, 0)).
    ///
    /// - Parameters:
    ///   - contentAspect: Upright video width / height (see `uprightAspect(naturalSize:transform:)`).
    ///   - bounds: The view size.
    /// - Returns: nil when `contentAspect` or either bounds dimension is zero, negative, NaN or infinite.
    static func videoRect(contentAspect: Double, in bounds: CGSize) -> CGRect? {
        let w = Double(bounds.width), h = Double(bounds.height)
        guard isPositiveFinite(contentAspect), isPositiveFinite(w), isPositiveFinite(h) else { return nil }
        let width: Double, height: Double
        if contentAspect > w / h {
            // Wider than the view: full width, bars above and below.
            width = w
            height = w / contentAspect
        } else {
            // Taller than (or exactly) the view: full height, bars at the sides.
            height = h
            width = h * contentAspect
        }
        return CGRect(x: (w - width) / 2, y: (h - height) / 2, width: width, height: height)
    }

    /// Maps a normalized image point into view space inside `videoRect` (top-left origin, y down):
    /// `x_view = videoRect.minX + x * width`, `y_view = videoRect.minY + (1 - y) * height`.
    /// So (0, 0) -> bottom-left corner of the video rect, (1, 1) -> top-right, (0.5, 0.5) -> centre.
    ///
    /// - Returns: nil when `point.x` or `point.y` is outside the CLOSED range 0...1 or not finite (such
    ///   points are omitted, never clamped), or when `videoRect` is empty or not finite.
    static func viewPoint(normalized point: NormalizedPoint, in videoRect: CGRect) -> CGPoint? {
        guard isUnit(point.x), let y = viewY(normalizedY: point.y, in: videoRect) else { return nil }
        return CGPoint(x: videoRect.minX + CGFloat(point.x) * videoRect.width, y: y)
    }

    /// The view-space y of a horizontal line at normalized image height `y` (y up), for the knee/hip lines:
    /// `videoRect.minY + (1 - y) * height`. nil under the same rules as `viewPoint(normalized:in:)`.
    static func viewY(normalizedY y: Double, in videoRect: CGRect) -> CGFloat? {
        guard isUnit(y), isUsable(videoRect) else { return nil }
        return videoRect.minY + CGFloat(1 - y) * videoRect.height
    }

    /// Upright display aspect (width / height) of a video track: the bounding box of
    /// `CGRect(origin: .zero, size: naturalSize).applying(transform)`, i.e. |w| / |h| after rotation.
    /// 0 and 180 degree transforms keep the natural aspect, 90 and 270 invert it; mirroring (a negative
    /// scale) does not change it.
    ///
    /// - Returns: nil when either natural dimension is zero, negative or not finite, or the transformed
    ///   box is degenerate/not finite.
    static func uprightAspect(naturalSize: CGSize, transform: CGAffineTransform) -> Double? {
        guard isPositiveFinite(Double(naturalSize.width)), isPositiveFinite(Double(naturalSize.height)) else { return nil }
        let box = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let w = abs(Double(box.width)), h = abs(Double(box.height))
        guard isPositiveFinite(w), isPositiveFinite(h) else { return nil }
        let aspect = w / h
        return isPositiveFinite(aspect) ? aspect : nil
    }

    // MARK: - Validation

    private static func isPositiveFinite(_ v: Double) -> Bool { v.isFinite && v > 0 }

    /// In the CLOSED unit range and finite (NaN fails both comparisons).
    private static func isUnit(_ v: Double) -> Bool { v >= 0 && v <= 1 }

    private static func isUsable(_ r: CGRect) -> Bool {
        r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
    }
}
