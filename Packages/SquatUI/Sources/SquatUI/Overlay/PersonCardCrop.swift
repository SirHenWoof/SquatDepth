import CoreGraphics
import Foundation
import SquatPipeline

/// Crop rectangle for a person card (picker cards, T3). Pure.
/// Contract: Tests/SquatUITests/PersonCardCropTests.swift.
public enum PersonCardCrop {
    /// Padding on each side, as a fraction of the box width (x) and height (y).
    public static let cardPadFraction = 0.15
    /// Card width / height.
    public static let cardAspect = 3.0 / 4.0
    /// Minimum crop height as a fraction of the image height.
    public static let minHeightFraction = 0.25

    /// Integer pixel rect, top-left origin, inside the image; nil for unusable input.
    ///
    /// The box (Vision-style, y up) is mapped to pixels, padded by `cardPadFraction` on each side plus
    /// `PersonPickerLayout.headroomFraction` extra on top (unclamped), grown on its short axis to `cardAspect` around
    /// the padded centre, given a minimum height of `minHeightFraction` of the image, scaled down about its centre if
    /// larger than the image, shifted the minimum amount into the image, then rounded outward and clamped.
    public static func rect(forBox box: NormalizedBox, imageSize: CGSize) -> CGRect? {
        let W = Double(imageSize.width), H = Double(imageSize.height)
        guard W.isFinite, H.isFinite, W > 0, H > 0 else { return nil }
        guard box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite,
              box.minX < box.maxX, box.minY < box.maxY
        else { return nil }
        // Fully outside the unit square (touching an edge from outside counts as outside).
        guard box.maxX > 0, box.minX < 1, box.maxY > 0, box.minY < 1 else { return nil }

        // Pixel box, top-left origin (y flipped).
        let left = box.minX * W, right = box.maxX * W
        let top = (1 - box.maxY) * H, bottom = (1 - box.minY) * H
        let bw = right - left, bh = bottom - top
        guard bw.isFinite, bh.isFinite, bw > 0, bh > 0 else { return nil }

        // Padded box, not clamped.
        let pLeft = left - cardPadFraction * bw, pRight = right + cardPadFraction * bw
        let pTop = top - (cardPadFraction + PersonPickerLayout.headroomFraction) * bh
        let pBottom = bottom + cardPadFraction * bh
        let pw = pRight - pLeft, ph = pBottom - pTop
        let cx = (pLeft + pRight) / 2, cy = (pTop + pBottom) / 2

        // Grow the short axis to the card aspect, then apply the minimum height (width follows).
        var w: Double, h: Double
        if pw / ph < cardAspect {
            h = ph
            w = cardAspect * ph
        } else {
            w = pw
            h = pw / cardAspect
        }
        let minH = minHeightFraction * H
        if h < minH {
            h = minH
            w = cardAspect * minH
        }

        // Fit: scale down about the centre when larger than the image on either axis.
        if w > W || h > H {
            let s = min(W / w, H / h)
            w *= s
            h *= s
        }

        // Shift the minimum amount into the image.
        var x = cx - w / 2, y = cy - h / 2
        x = max(0, min(x, W - w))
        y = max(0, min(y, H - h))

        // Round outward, clamp to the image.
        let x0 = max(0, (x).rounded(.down)), y0 = max(0, (y).rounded(.down))
        let x1 = min(W, (x + w).rounded(.up)), y1 = min(H, (y + h).rounded(.up))
        guard x1 > x0, y1 > y0 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
