import Foundation

/// A candidate rep located on the compacted (valid-hip-only) smoothed series.
struct RepSegment {
    var startTime: TimeInterval
    var endTime: TimeInterval
    /// Index into the compacted series of the smoothed hip minimum (earliest on a plateau).
    var bottom: Int
    /// The series began while the hip was still below the phase boundary (no descent crossing seen).
    var truncatedAtStart: Bool
    /// The series ended while the hip was still below the phase boundary (no ascent crossing seen).
    var truncatedAtEnd: Bool
    /// The series began or ended while the hip was still below the phase boundary.
    var truncated: Bool { truncatedAtStart || truncatedAtEnd }
}

enum Segmentation {
    /// Standing baseline: median of the highest 20% of hip-Y values.
    static func baseline(_ hipY: [Double]) -> Double? {
        guard !hipY.isEmpty else { return nil }
        let top = hipY.sorted(by: >).prefix(max(1, Int((Double(hipY.count) * 0.2).rounded(.up))))
        return Geometry.median(Array(top))
    }

    /// Finds reps in a smoothed hip-Y series (y up). `thigh` is in the same units as `hipY`.
    static func segment(times: [Double], hipY h: [Double], baseline b: Double, thigh: Double,
                        configuration c: SquatAnalyzer.Configuration) -> [RepSegment] {
        let n = h.count
        guard n >= 2, times.count == n else { return [] }
        let enterThreshold = b - c.minExcursion * thigh

        // 1. Maximal runs below the minimum-excursion line.
        var runs: [(lo: Int, hi: Int)] = []
        var k = 0
        while k < n {
            if h[k] < enterThreshold {
                var e = k
                while e + 1 < n, h[e + 1] < enterThreshold { e += 1 }
                runs.append((k, e))
                k = e + 1
            } else { k += 1 }
        }
        func minIndex(_ r: (lo: Int, hi: Int)) -> Int {
            var m = r.lo
            for i in r.lo...r.hi where h[i] < h[m] { m = i } // strict: earliest on a plateau
            return m
        }

        // 2. Merge runs split only by a brief blip. Reps closer than `minRepSeparation` stay
        //    separate when the hip recovered to near standing in between (back-to-back reps with
        //    a short rest); they merge only if the hip never came back up toward the baseline.
        //    The merged tuple caches its minimum index so merging never rescans a run.
        var mergedMin: [Int] = []
        var merged: [(lo: Int, hi: Int)] = []
        for r in runs {
            let rMin = minIndex(r)
            if let last = merged.last {
                let lastMin = mergedMin[mergedMin.count - 1]
                let gapMax = ((last.hi + 1)..<r.lo).map { h[$0] }.max() ?? -.infinity
                let smallerExcursion = min(b - h[lastMin], b - h[rMin])
                if times[r.lo] - times[last.hi] < c.minRepSeparation, gapMax < b - c.phaseFraction * smallerExcursion {
                    merged[merged.count - 1] = (last.lo, r.hi)
                    if h[rMin] < h[lastMin] { mergedMin[mergedMin.count - 1] = rMin } // strict: keep earliest
                    continue
                }
            }
            merged.append(r)
            mergedMin.append(rMin)
        }

        // 3. Walk out from each bottom to the phase boundary (phaseFraction of that rep's
        //    excursion below baseline), limited by the peak between neighbouring reps.
        func peak(between a: (lo: Int, hi: Int), and r: (lo: Int, hi: Int)) -> Int {
            var m = a.hi + 1
            for i in (a.hi + 1)..<r.lo where h[i] > h[m] { m = i }
            return m
        }
        var out: [RepSegment] = []
        for (ri, r) in merged.enumerated() {
            let bottom = mergedMin[ri]
            let excursion = b - h[bottom]
            let boundary = b - c.phaseFraction * excursion
            let left = ri == 0 ? 0 : peak(between: merged[ri - 1], and: r)
            let right = ri == merged.count - 1 ? n - 1 : peak(between: r, and: merged[ri + 1])

            var start = times[left]
            var truncatedAtStart = false, truncatedAtEnd = false
            var found = false
            var i = bottom - 1
            while i >= left {
                if h[i] >= boundary {
                    start = cross(times[i], h[i], times[i + 1], h[i + 1], boundary)
                    found = true
                    break
                }
                i -= 1
            }
            if !found, left == 0 { truncatedAtStart = true }

            var end = times[right]
            found = false
            i = bottom + 1
            while i <= right {
                if h[i] >= boundary {
                    end = cross(times[i - 1], h[i - 1], times[i], h[i], boundary)
                    found = true
                    break
                }
                i += 1
            }
            if !found, right == n - 1 { truncatedAtEnd = true }

            out.append(RepSegment(startTime: start, endTime: end, bottom: bottom,
                                  truncatedAtStart: truncatedAtStart, truncatedAtEnd: truncatedAtEnd))
        }
        return out
    }

    private static func cross(_ t0: Double, _ v0: Double, _ t1: Double, _ v1: Double, _ level: Double) -> Double {
        guard v1 != v0 else { return t0 }
        return t0 + (level - v0) / (v1 - v0) * (t1 - t0)
    }
}
