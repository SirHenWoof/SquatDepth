import Foundation

public enum DebugSampling {
    /// Evenly spaced frame indices at bin centers (i + 0.5) / samples of the frame range, sorted, unique,
    /// clamped to 0..<frameCount. samples <= 0 or frameCount <= 0 gives []; samples >= frameCount gives every index once.
    ///
    /// floor((i + 0.5) * n / s) never collides when s <= n: consecutive bin centers are n/s >= 1 apart,
    /// and floor of values >= 1 apart is strictly increasing.
    public static func indices(frameCount: Int, samples: Int) -> [Int] {
        guard frameCount > 0, samples > 0 else { return [] }
        if samples >= frameCount { return Array(0..<frameCount) }
        return (0..<samples).map { i in
            min(frameCount - 1, Int((Double(i) + 0.5) * Double(frameCount) / Double(samples)))
        }
    }
}
