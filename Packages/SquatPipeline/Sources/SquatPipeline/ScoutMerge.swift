import Foundation
import SquatCore

// P2a: merging the scout set with the full-rate focus sets (pure). docs/long-clip-perf-plan.md.
// CONTRACT: Tests/SquatPipelineTests/ScoutMergeTests.swift.
//
// Ranges are closed and tested exactly (no epsilon), the same in `focusSubset` and `merge`, so a frame is either a
// focus frame in both or in neither. `timeEpsilon` is only for deduplication: two frames closer than it are one
// time (the first one in time order is kept; between a scout frame and a full-rate frame the full-rate one wins).
// Frames with a non-finite time are dropped by `merge` (the decoder never produces them; they cannot be ordered).

public struct ScoutMergeResult: Sendable, Equatable {
    /// Scout frames outside the focus ranges plus the chosen pass's full-rate frames inside them, ascending, one per time.
    public var set: CandidateSet
    /// Indices into `set` of the frames inside the focus ranges (ascending).
    public var focusIndices: [Int]
    /// Pass decision scored on the focus frames only; nil when no mirrored set was given.
    public var decision: PassDecision?
}

public enum ScoutMerge {
    /// Times closer than this are the same time.
    public static let timeEpsilon: TimeInterval = 1e-6

    /// The frames of `set` whose time lies in any of `ranges` (closed), in order, same aspect/start/pass;
    /// `plainCandidates` is subset the same way. Use this for `PassChooser` scoring on the focus frames only.
    /// A frame index without a candidate (or companion) entry gets an empty one.
    public static func focusSubset(of set: CandidateSet, ranges: [ClosedRange<TimeInterval>]) -> CandidateSet {
        let focus = Focus(ranges)
        let kept = set.times.indices.filter { focus.contains(set.times[$0]) }
        var out = set
        out.times = kept.map { set.times[$0] }
        out.candidates = kept.map { set.candidates.indices.contains($0) ? set.candidates[$0] : [] }
        out.plainCandidates = set.plainCandidates.map { plain in
            kept.map { plain.indices.contains($0) ? plain[$0] : [] }
        }
        return out
    }

    /// Merge. `focusPlain`/`focusMirrored` are full-rate sets (mirrored already unmirrored, same times as plain).
    /// Full-rate frames outside `ranges` are ignored; scout frames inside `ranges` are replaced by full-rate ones.
    /// The pass is chosen by `PassChooser.chooseWithDecision` on `focusSubset` of each. If mirrored wins, `set.pass`
    /// is `.mirrored` and `set.plainCandidates` holds plain candidates for every merged frame (scout frames outside
    /// the ranges are plain only, so they appear in both arrays).
    ///
    /// The full-rate sets are first cut to the ranges, sorted by time (stable) and deduplicated, so the pass is
    /// scored on exactly the focus frames that are merged (for well-formed input, ascending with unique times, this
    /// is `focusSubset` itself). Aspect ratio and `originalStartTime` come from `scout`. Scout frames inside the
    /// ranges are dropped even where the full-rate sets have no frame (a full-rate decode covers every scout time).
    /// Cost: O(n log n) in the frame count (the sort), O(log r) per frame for the range test.
    public static func merge(
        scout: CandidateSet, ranges: [ClosedRange<TimeInterval>],
        focusPlain: CandidateSet, focusMirrored: CandidateSet?,
        margin: Double = PassChooser.margin, selectionConfig: SubjectSelection.Config = .init()
    ) -> ScoutMergeResult {
        let focus = Focus(ranges)
        let plain = normalized(focusSubset(of: focusPlain, ranges: ranges))
        var chosen = plain
        var decision: PassDecision?
        if let focusMirrored {
            let mirrored = normalized(focusSubset(of: focusMirrored, ranges: ranges))
            let d = PassChooser.decide(plain: plain, mirrored: mirrored, margin: margin, config: selectionConfig)
            decision = d
            // `.mirroredLeads` implies identical times and counts (else the reason is `.mismatchedFrames`), so the
            // mirrored frames and the plain companion share one index.
            if d.chosen == .mirrored { chosen = mirrored }
        }
        let mirroredWins = decision?.chosen == .mirrored

        // Scout frames outside the ranges, ascending, deduplicated.
        let outside = normalized(scout, keep: { !focus.contains($0) })

        var times: [TimeInterval] = []
        var candidates: [[PersonDetection]] = []
        var companion: [[PersonDetection]] = []
        var focusIndices: [Int] = []
        let capacity = outside.times.count + chosen.times.count
        times.reserveCapacity(capacity)
        candidates.reserveCapacity(capacity)
        if mirroredWins { companion.reserveCapacity(capacity) }
        focusIndices.reserveCapacity(chosen.times.count)

        var i = 0, j = 0   // i: outside scout frames, j: full-rate focus frames
        while i < outside.times.count || j < chosen.times.count {
            let takeFull: Bool
            if i == outside.times.count {
                takeFull = true
            } else if j == chosen.times.count {
                takeFull = false
            } else if abs(outside.times[i] - chosen.times[j]) <= timeEpsilon {
                i += 1          // the same time: the full-rate frame wins
                continue
            } else {
                takeFull = chosen.times[j] < outside.times[i]
            }
            let t = takeFull ? chosen.times[j] : outside.times[i]
            if let last = times.last, t - last <= timeEpsilon {
                // Within epsilon of the previous merged frame (a scout/full pair straddling a range edge).
                if takeFull, focusIndices.last != times.count - 1 {
                    // Previous is a scout frame: the full-rate one wins, replace it in place.
                    times[times.count - 1] = t
                    candidates[candidates.count - 1] = chosen.candidates[j]
                    if mirroredWins { companion[companion.count - 1] = plain.candidates[j] }
                    focusIndices.append(times.count - 1)
                }
                if takeFull { j += 1 } else { i += 1 }
                continue
            }
            times.append(t)
            if takeFull {
                candidates.append(chosen.candidates[j])
                if mirroredWins { companion.append(plain.candidates[j]) }
                focusIndices.append(times.count - 1)
                j += 1
            } else {
                candidates.append(outside.candidates[i])
                if mirroredWins { companion.append(outside.candidates[i]) }
                i += 1
            }
        }

        let set = CandidateSet(
            times: times, candidates: candidates, imageAspectRatio: scout.imageAspectRatio,
            originalStartTime: scout.originalStartTime, pass: mirroredWins ? .mirrored : .plain,
            plainCandidates: mirroredWins ? companion : nil)
        return ScoutMergeResult(set: set, focusIndices: focusIndices, decision: decision)
    }

    /// `set`'s frames whose time is finite and passes `keep`, stably sorted by time, then deduplicated (a frame
    /// within `timeEpsilon` of the previously kept one is dropped). `plainCandidates` follows the same indices.
    private static func normalized(
        _ set: CandidateSet, keep: (TimeInterval) -> Bool = { _ in true }
    ) -> CandidateSet {
        let order = set.times.indices
            .filter { set.times[$0].isFinite && keep(set.times[$0]) }
            .sorted { a, b in set.times[a] != set.times[b] ? set.times[a] < set.times[b] : a < b }
        var kept: [Int] = []
        kept.reserveCapacity(order.count)
        for k in order {
            if let last = kept.last, set.times[k] - set.times[last] <= timeEpsilon { continue }
            kept.append(k)
        }
        var out = set
        out.times = kept.map { set.times[$0] }
        out.candidates = kept.map { set.candidates.indices.contains($0) ? set.candidates[$0] : [] }
        out.plainCandidates = set.plainCandidates.map { plain in
            kept.map { plain.indices.contains($0) ? plain[$0] : [] }
        }
        return out
    }

    /// Closed ranges, sorted and merged, with a binary-search membership test.
    private struct Focus {
        private let ranges: [ClosedRange<TimeInterval>]

        init(_ input: [ClosedRange<TimeInterval>]) {
            var merged: [ClosedRange<TimeInterval>] = []
            for r in input.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = merged.last, r.lowerBound <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
                } else {
                    merged.append(r)
                }
            }
            ranges = merged
        }

        func contains(_ t: TimeInterval) -> Bool {
            // Last range whose lower bound is <= t.
            var lo = 0, hi = ranges.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if ranges[mid].lowerBound <= t { lo = mid + 1 } else { hi = mid }
            }
            return lo > 0 && ranges[lo - 1].contains(t)
        }
    }
}
