import Foundation
import SquatCore

// Pure person-picker logic (milestone 5, P1). No Vision / CoreVideo imports.
// Contract: Tests/SquatPipelineTests/SubjectPickingTests.swift.

/// The single frame the person picker shows, plus where to find anyone not in it.
/// Why the picker frame was chosen (T4.3). Shown in the debug summary.
public enum PickerFrameBasis: Sendable, Equatable {
    /// Today's rule only: most pickable people present, then box height, then clip midpoint.
    case mostPeople
    /// Among the frames with the most people present, the frame lies inside `window` (inclusive frame
    /// indices of the deepest down-up movement) of `track`, the pickable track with the highest squatMotion.
    case strongestRep(track: TrackID, window: ClosedRange<Int>)
}

public struct PickerFrame: Sendable, Equatable {
    /// TODO(engineer): T4.3. Set to `.strongestRep` when the frame was chosen from the strongest squatter's rep.
    public var basis: PickerFrameBasis = .mostPeople

    /// Frame index (index into `CandidateSet.times` / track detections) to display.
    public var frameIndex: Int
    /// Pickable tracks detected in `frameIndex`, in the order of the `pickable` argument.
    public var present: [TrackID]
    /// Each pickable track NOT detected in `frameIndex` -> its own frame with the largest person box
    /// (earliest on ties).
    public var missing: [TrackID: Int]

    public init(frameIndex: Int, present: [TrackID], missing: [TrackID: Int]) {
        self.frameIndex = frameIndex
        self.present = present
        self.missing = missing
    }
}

extension SubjectSelection {
    /// Maximum number of people offered in the picker.
    public static let maxPickableTracks = 6

    /// Tracks offered to the user (approved D13).
    ///
    /// - Pickable: `eligible`, OR `squatMotion >= config.minSquatMotion` (inclusive). Tracks without a score
    ///   are not pickable. Brief passers-by (ineligible and below minSquatMotion) are excluded.
    /// - Keep the top `maxPickableTracks` by `score` (descending), ties to the lower id.
    /// - Order left to right by the median anchor x (`SubjectTracking.anchor`) over the track's detections,
    ///   ties to the lower id.
    /// - Fewer than 2 pickable => `[]` (no choice to make). Independent of `status`, and, for well-formed
    ///   selections with unique track ids, of `tracks` order. If an id is duplicated, the first copy in
    ///   `tracks` wins (later copies are ignored), so the result can then depend on `tracks` order.
    /// - A track whose detections have no anchor at all sorts after every anchored track (ties by id).
    ///
    /// Cost: O(D log D) over all detections D (one sort per track for its median).
    public func pickableTracks(config: Config = Config()) -> [TrackID] {
        // Deduplicate by id (first occurrence wins) so a malformed `tracks` array cannot offer a person twice.
        var seen = Set<TrackID>()
        var candidates: [(track: SubjectTrack, score: Double)] = []
        for track in tracks where !seen.contains(track.id) {
            seen.insert(track.id)
            guard let s = scores[track.id], s.eligible || s.squatMotion >= config.minSquatMotion else { continue }
            // NaN would break the sort's strict weak ordering; rank it lowest instead.
            candidates.append((track, s.score.isNaN ? -.infinity : s.score))
        }
        guard candidates.count >= 2 else { return [] }

        // Top N by score, ties to the lower id (total order, so independent of `tracks` order).
        candidates.sort { a, b in a.score != b.score ? a.score > b.score : a.track.id < b.track.id }
        let kept = candidates.prefix(Self.maxPickableTracks)
        guard kept.count >= 2 else { return [] }

        let placed = kept.map { (id: $0.track.id, x: Self.medianAnchorX($0.track) ?? .infinity) }
        return placed.sorted { a, b in a.x != b.x ? a.x < b.x : a.id < b.id }.map(\.id)
    }

    /// Median `SubjectTracking.anchor` x over the track's detections (mean of the two middle values for an
    /// even count); nil if no detection has an anchor. Median, not mean, so a few stray frames (a mislinked
    /// detection, a step sideways) do not reorder the people.
    static func medianAnchorX(_ track: SubjectTrack) -> Double? {
        let xs = track.detections.values.compactMap { SubjectTracking.anchor(of: $0.joints)?.x }
            .filter(\.isFinite).sorted()
        guard !xs.isEmpty else { return nil }
        let mid = xs.count / 2
        return xs.count % 2 == 1 ? xs[mid] : (xs[mid - 1] + xs[mid]) / 2
    }

    /// The frame to show in the picker for `pickable` (typically `pickableTracks(config:)`).
    ///
    /// - The frame with the most `pickable` tracks detected (a detection exists in that frame).
    /// - Ties: largest smallest person-box height (`boxes[f].person`) among the present tracks, then nearest
    ///   the clip midpoint `Double(clipFrameCount - 1) / 2`, then the lowest index.
    /// - `present`: detected pickable tracks in `pickable` order; `missing`: every other pickable track ->
    ///   its own frame with the largest person box, earliest on ties.
    /// - Empty `pickable` => nil. Also nil when none of the `pickable` ids has a detection (nothing to show).
    /// - `present` + `missing.keys` can be a STRICT SUBSET of `pickable`: ids not in `tracks`, repeats after
    ///   their first occurrence, and tracks with no detections are silently dropped.
    ///
    /// - Parameter clipFrameCount: pass exactly `CandidateSet.candidates.count` (the number of kept frames, in
    ///   the same index space as `SubjectTrack.detections` keys). Prefer `pickerFrame(for:in:)`, which does
    ///   this for you. Do NOT pass the `PoseReport` diagnostics `frameCount` (`PipelineDiagnostics`, a
    ///   separate counter not guaranteed to match), duration x fps, or the source file's frame count before
    ///   the ~30 fps cap: those are not this index space and shift the midpoint tie-break.
    ///
    /// Cost: O(D) expected over the detections D of the pickable tracks: each detection is indexed into its
    /// frame once, then the frame choice and each missing track's tallest frame are single linear scans.
    public func pickerFrame(for pickable: [TrackID], clipFrameCount: Int) -> PickerFrame? {
        guard !pickable.isEmpty else { return nil }
        var byID: [TrackID: SubjectTrack] = [:]
        for track in tracks where byID[track.id] == nil { byID[track.id] = track }
        var seen = Set<TrackID>()
        let ordered = pickable.compactMap { id -> SubjectTrack? in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }

        // Per-frame index: how many pickable tracks are detected, and the smallest person height among them.
        var perFrame: [Int: (count: Int, minHeight: Double)] = [:]
        for track in ordered {
            for f in track.detections.keys {
                let h = Self.personHeight(track, frame: f)
                if let cur = perFrame[f] {
                    perFrame[f] = (cur.count + 1, min(cur.minHeight, h))
                } else {
                    perFrame[f] = (1, h)
                }
            }
        }

        let midpoint = Double(clipFrameCount - 1) / 2
        var best: (frame: Int, count: Int, minHeight: Double, distance: Double)?
        for (f, v) in perFrame {
            let d = abs(Double(f) - midpoint)
            guard let b = best else { best = (f, v.count, v.minHeight, d); continue }
            let better: Bool
            if v.count != b.count {
                better = v.count > b.count
            } else if v.minHeight != b.minHeight {
                better = v.minHeight > b.minHeight
            } else if d != b.distance {
                better = d < b.distance
            } else {
                better = f < b.frame
            }
            if better { best = (f, v.count, v.minHeight, d) }
        }
        guard let chosen = best?.frame else { return nil }

        var present: [TrackID] = []
        var missing: [TrackID: Int] = [:]
        for track in ordered {
            if track.detections[chosen] != nil {
                present.append(track.id)
            } else if let own = Self.tallestFrame(track) {
                missing[track.id] = own
            }
        }
        return PickerFrame(frameIndex: chosen, present: present, missing: missing)
    }

    /// Same as `pickerFrame(for:clipFrameCount: candidates.candidates.count)`; the preferred call, because the
    /// clip length then comes from the same index space as the track frame indices and cannot be passed wrong.
    public func pickerFrame(for pickable: [TrackID], in candidates: CandidateSet) -> PickerFrame? {
        pickerFrame(for: pickable, clipFrameCount: candidates.candidates.count)
    }

    /// The first track in `tracks` with this id, or nil for an unknown id.
    public func track(id: TrackID) -> SubjectTrack? {
        tracks.first { $0.id == id }
    }

    /// Person-box height in frame `f`; 0 when the box is missing or not finite (ranks last, never crashes).
    private static func personHeight(_ track: SubjectTrack, frame f: Int) -> Double {
        guard let box = track.boxes[f]?.person else { return 0 }
        let h = box.maxY - box.minY
        return h.isFinite ? h : 0
    }

    /// The track's detected frame with the tallest person box, earliest on ties; nil without detections.
    private static func tallestFrame(_ track: SubjectTrack) -> Int? {
        var best: (frame: Int, height: Double)?
        for f in track.detections.keys {
            let h = personHeight(track, frame: f)
            if let b = best, h < b.height || (h == b.height && f > b.frame) { continue }
            best = (f, h)
        }
        return best?.frame
    }
}
