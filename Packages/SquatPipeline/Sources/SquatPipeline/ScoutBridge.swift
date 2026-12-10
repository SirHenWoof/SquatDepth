import Foundation
import SquatCore

// P2b: where the scout's sampling may have split a person's track (pure, no Vision). docs/long-clip-perf-plan.md.
//
// Why: the linker lets a track go after `maxGapSeconds` (1 s) without a detection. A person who is barely detected
// (walking in, half out of frame) can be seen on single scattered frames; at full rate those frames keep the track
// alive, at the scout's stride most of them are skipped, so the scout ends the track and starts a new one where a
// whole-clip decode would not (IMG_7327 at 6.7-8.9 s: full-rate gaps up to 0.97 s, scout gaps of 1.2 s). The
// split renumbers the tracks after it (`--track N`) and can turn one lifter into two pickable people.
//
// Rule: select on the scout set (`SubjectSelection.select`, which links it) and cut every track into pieces where
// consecutive detections are more than `maxGapSeconds` apart (where the linker let go: an end, or a stitch).
// Relevant pieces are those of the plan's focus tracks (`ScoutPlan.focusTracks`: auto choice, eligible, or
// squatting). For each relevant piece:
//  * a pair bridge to every piece (any track, at least `minTrackDetections` scout detections, or relevant) that
//    ends at most `pairSpan` before the piece starts, or starts at most `pairSpan` after it ends: the time between
//    them (the frames a full-rate decode may link through);
//  * an edge bridge of `reach = maxGapSeconds + 2 * spacing` before its start (unless at the first scout frame)
//    and after its end (unless at the last), spacing = the scout's median frame interval (a sampled gap can be up
//    to one interval longer at each end), so the full-rate track starts and ends where a whole-clip decode's would.
// Ranges are clamped to the scout's first...last time, sorted, and merged when they overlap or touch. The
// pipeline decodes them at full rate (plain only) and merges them into the scout set before planning.
// Other people's track ends are not bridged: in a busy scene they are everywhere, and they do not decide who the
// lifter is.

public enum ScoutBridge {
    /// Non-relevant pieces with fewer scout detections are not bridged to (stray detections).
    public static let minTrackDetections = 3
    /// Longest scout gap between two pieces that a bridge spans (`scoutStride` x `maxGapSeconds`: at stride 3, a
    /// chain of full-rate detections just under 1 s apart can leave scout gaps of about 3 s).
    public static let pairSpan: TimeInterval = 3

    /// Full-rate bridge ranges for `scout` (see the file header); ascending and disjoint, empty when nothing needs one.
    public static func ranges(
        scout: CandidateSet, selectionConfig: SubjectSelection.Config = .init(),
        linking: SubjectTracking.Config = .init(),
        minTrackDetections: Int = ScoutBridge.minTrackDetections, pairSpan: TimeInterval = ScoutBridge.pairSpan
    ) -> [ClosedRange<TimeInterval>] {
        let times = scout.times
        guard let first = times.first, let last = times.last, first.isFinite, last.isFinite, last > first,
              let spacing = medianSpacing(times) else { return [] }
        let maxGap = linking.maxGapSeconds
        let reach = maxGap + 2 * spacing
        let selection = SubjectSelection.select(from: scout, config: selectionConfig, linking: linking)
        let relevantIDs = Set(ScoutPlan.focusTracks(of: selection, config: selectionConfig))
        guard !relevantIDs.isEmpty else { return [] }

        struct Piece { var start: TimeInterval; var end: TimeInterval; var relevant: Bool }
        var pieces: [Piece] = []
        for track in selection.tracks {
            let relevant = relevantIDs.contains(track.id)
            guard relevant || track.detections.count >= minTrackDetections else { continue }
            let ts = track.frameIndices.compactMap { times.indices.contains($0) ? times[$0] : nil }
            guard var start = ts.first else { continue }
            for k in ts.indices where k == ts.count - 1 || ts[k + 1] - ts[k] > maxGap + 1e-9 {
                pieces.append(Piece(start: start, end: ts[k], relevant: relevant))
                if k + 1 < ts.count { start = ts[k + 1] }
            }
        }

        var raw: [(lo: TimeInterval, hi: TimeInterval)] = []
        for p in pieces where p.relevant {
            if p.start > first + spacing / 2 { raw.append((p.start - reach, p.start)) }
            if p.end < last - spacing / 2 { raw.append((p.end, p.end + reach)) }
            for q in pieces {
                if q.end < p.start, p.start - q.end <= pairSpan { raw.append((q.end, p.start)) }
                if q.start > p.end, q.start - p.end <= pairSpan { raw.append((p.end, q.start)) }
            }
        }
        var clamped = raw.map { (lo: max(first, $0.lo), hi: min(last, $0.hi)) }.filter { $0.lo <= $0.hi }
        clamped.sort { $0.lo != $1.lo ? $0.lo < $1.lo : $0.hi < $1.hi }
        var merged: [(lo: TimeInterval, hi: TimeInterval)] = []
        for r in clamped {
            if let prev = merged.last, r.lo <= prev.hi {
                merged[merged.count - 1].hi = max(prev.hi, r.hi)
            } else {
                merged.append(r)
            }
        }
        return merged.map { $0.lo...$0.hi }
    }

    /// Median positive finite interval between consecutive times, nil when there is none.
    static func medianSpacing(_ times: [TimeInterval]) -> TimeInterval? {
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }.filter { $0.isFinite && $0 > 0 }.sorted()
        return gaps.isEmpty ? nil : gaps[gaps.count / 2]
    }
}
