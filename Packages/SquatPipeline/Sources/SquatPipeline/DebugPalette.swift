import Foundation

/// RGB colour (0...1, sRGB) used to draw one subject track in debug images.
public struct DebugColor: Sendable, Equatable {
    public var r: Double
    public var g: Double
    public var b: Double
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
}

/// Pure colour/width rules for drawing every candidate track in debug PNGs.
///
/// Contract (see DebugSelectionOutputTests): ids 0..<`size` map to pairwise-distinct colours; larger ids
/// cycle (id % size). The chosen track gets a highlight colour that differs from EVERY non-chosen colour
/// and is drawn with a thicker line.
/// Non-chosen colours are 12 hues 30 degrees apart (saturation/value 0.9), so any two differ by >0.1 in some
/// channel. The chosen track is pure white: every palette colour has a channel of ~0.09, so white is far from
/// all of them, and white stays readable on both dark and mid-tone video.
public enum DebugPalette {
    /// Number of pairwise-distinct non-chosen colours.
    public static let size = 12

    public static func color(forTrack id: TrackID, chosen: Bool) -> DebugColor {
        if chosen { return DebugColor(r: 1, g: 1, b: 1) }
        let slot = ((id % size) + size) % size
        let h = Double(slot) / Double(size) * 6  // hue sector 0..<6
        let v = 0.9, s = 0.9
        let f = h - h.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch Int(h) {
        case 0: return DebugColor(r: v, g: t, b: p)
        case 1: return DebugColor(r: q, g: v, b: p)
        case 2: return DebugColor(r: p, g: v, b: t)
        case 3: return DebugColor(r: p, g: q, b: v)
        case 4: return DebugColor(r: t, g: p, b: v)
        default: return DebugColor(r: v, g: p, b: q)
        }
    }

    /// Skeleton segment width in pixels for an image `imageHeight` pixels high (chosen is about twice as thick).
    public static func lineWidth(chosen: Bool, imageHeight: Double) -> Double {
        chosen ? max(4, imageHeight / 160) : max(2, imageHeight / 320)
    }
}
