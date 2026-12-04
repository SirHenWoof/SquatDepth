import Foundation

/// Small numeric helpers. All x values are scaled by the image aspect ratio before use so that
/// lengths and angles are isotropic (normalized x and y units differ on non-square images).
enum Geometry {
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    static func distance(dx: Double, dy: Double) -> Double { (dx * dx + dy * dy).squareRoot() }

    /// Angle in degrees at `vertex` between rays to `a` and `b`; nil for degenerate input.
    static func angleDegrees(vertex: (x: Double, y: Double), a: (x: Double, y: Double), b: (x: Double, y: Double)) -> Double? {
        let ax = a.x - vertex.x, ay = a.y - vertex.y
        let bx = b.x - vertex.x, by = b.y - vertex.y
        let denom = distance(dx: ax, dy: ay) * distance(dx: bx, dy: by)
        guard denom > 1e-12 else { return nil }
        let c = min(1, max(-1, (ax * bx + ay * by) / denom))
        return acos(c) * 180 / .pi
    }
}

/// One joint's raw track over the (sorted) frames. Missing/invalid samples have NaN coordinates.
struct JointTrack {
    var x: [Double]
    var y: [Double]
    /// Reported confidence; 0 where the joint was not detected at all.
    var confidence: [Double]
    /// Detected, finite, and at least `validConfidence`.
    var valid: [Bool]

    init(frames: [PoseFrame], joint: Joint, validConfidence: Double, aspect: Double) {
        let n = frames.count
        x = [Double](repeating: .nan, count: n)
        y = x
        confidence = [Double](repeating: 0, count: n)
        valid = [Bool](repeating: false, count: n)
        for (i, f) in frames.enumerated() {
            guard let k = f.keypoints[joint], k.x.isFinite, k.y.isFinite, k.confidence.isFinite else { continue }
            confidence[i] = min(1, max(0, k.confidence))
            // x * aspect can overflow for extreme aspect ratios; such a point is not measurable.
            if k.confidence >= validConfidence, (k.x * aspect).isFinite {
                valid[i] = true
                x[i] = k.x * aspect
                y[i] = k.y
            }
        }
    }
}
