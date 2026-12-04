import Foundation

/// Time-based series helpers. Missing samples are represented by `.nan`.
enum Smoothing {
    /// Linearly fills runs of missing samples, but only when the gap between the valid samples
    /// bracketing the run is at most `maxGap` seconds. Longer gaps (and leading/trailing gaps)
    /// stay missing so we never invent data for an occlusion.
    static func interpolateGaps(times: [Double], values: [Double], maxGap: Double) -> [Double] {
        var out = values
        var lastValid: Int?
        for i in values.indices where values[i].isFinite {
            if let a = lastValid, i - a > 1, times[i] - times[a] <= maxGap + 1e-9 {
                let span = times[i] - times[a]
                for k in (a + 1)..<i {
                    let f = span > 0 ? (times[k] - times[a]) / span : 0
                    out[k] = values[a] + (values[i] - values[a]) * f
                }
            }
            lastValid = i
        }
        return out
    }

    /// Centered moving average over `window` seconds (plain mean of the samples inside it, so it
    /// is correct for variable frame rate). Missing centers stay missing; missing neighbours are
    /// skipped. Edges use the one-sided samples available.
    static func movingAverage(times: [Double], values: [Double], window: Double) -> [Double] {
        let half = window / 2 + 1e-9
        var out = [Double](repeating: .nan, count: values.count)
        var lo = 0
        for i in values.indices {
            guard values[i].isFinite else { continue }
            while lo < i, times[lo] < times[i] - half { lo += 1 }
            var sum = 0.0
            var count = 0
            var j = lo
            while j < values.count, times[j] <= times[i] + half {
                if values[j].isFinite { sum += values[j]; count += 1 }
                j += 1
            }
            if count > 0 { out[i] = sum / Double(count) }
        }
        return out
    }
}
