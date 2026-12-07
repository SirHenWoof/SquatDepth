import Foundation
import SquatCore

// Pure person-picker logic (milestone 5, P1). No Vision / CoreVideo imports.
// Contract: Tests/SquatPipelineTests/SubjectPickingTests.swift.

/// Why the picker frame was chosen (T4.3). Shown in the debug summary.
public enum PickerFrameBasis: Sendable, Equatable {
    /// Today's rule only: most pickable people present, then box height, then clip midpoint.
    case mostPeople
    /// Among the frames with the most people present, the frame lies inside `window` (inclusive frame
    /// indices of the deepest down-up movement) of `track`, the pickable track with the highest squatMotion.
    case strongestRep(track: TrackID, window: ClosedRange<Int>)
}

/// The single frame the person picker shows, plus where to find anyone not in it.
public struct PickerFrame: Sendable, Equatable {
    /// Why this frame was chosen. `.strongestRep` when it lies inside the strongest squatter's deepest rep.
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
    /// - T4.3 rep preference: if the pickable track with the highest squatMotion (ties to the lower id) has
    ///   squatMotion >= `config.minSquatMotion` and a deepest down-up window (`repWindow`), and some
    ///   max-count frame lies inside that window, only those frames compete (basis `.strongestRep`); ties:
    ///   largest smallest person-box height, then nearest the window's deepest frame, then the lowest index.
    /// - Otherwise (basis `.mostPeople`), ties: largest smallest person-box height (`boxes[f].person`) among
    ///   the present tracks, then nearest the clip midpoint `Double(clipFrameCount - 1) / 2`, then the lowest
    ///   index.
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
    public func pickerFrame(for pickable: [TrackID], clipFrameCount: Int, config: Config = Config()) -> PickerFrame? {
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

        // T4.3: restrict to the max-count frames inside the strongest squatter's deepest rep, if any.
        let maxCount = perFrame.values.map(\.count).max() ?? 0
        var candidates = perFrame
        var basis = PickerFrameBasis.mostPeople
        var anchor = Double(clipFrameCount - 1) / 2
        if let strongest = Self.strongestSquatter(ordered, scores: scores, config: config),
           let rep = Self.repWindow(strongest) {
            let inside = perFrame.filter { $0.value.count == maxCount && rep.window.contains($0.key) }
            if !inside.isEmpty {
                candidates = inside
                basis = .strongestRep(track: strongest.id, window: rep.window)
                anchor = Double(rep.bottom)
            }
        }

        var best: (frame: Int, count: Int, minHeight: Double, distance: Double)?
        for (f, v) in candidates {
            let d = abs(Double(f) - anchor)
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
        var result = PickerFrame(frameIndex: chosen, present: present, missing: missing)
        result.basis = basis
        return result
    }

    /// The pickable track with the highest squatMotion (ties to the lower id), if it is actually squatting
    /// (squatMotion >= `config.minSquatMotion`). Below that, any "deepest dip" would be keypoint noise.
    private static func strongestSquatter(_ ordered: [SubjectTrack], scores: [TrackID: TrackScore], config: Config) -> SubjectTrack? {
        var best: (track: SubjectTrack, motion: Double)?
        for track in ordered {
            guard let m = scores[track.id]?.squatMotion, m.isFinite else { continue }
            if let b = best, m < b.motion || (m == b.motion && track.id > b.track.id) { continue }
            best = (track, m)
        }
        guard let b = best, b.motion >= config.minSquatMotion else { return nil }
        return b.track
    }

    /// The track's deepest down-up movement. Signal: median-of-5 smoothed hip-knee separation over the
    /// track's frames with hips and knees (same signal and smoothing as squatMotion). The bottom is the sample
    /// lying furthest below the highest point on both sides (earliest on ties); the window is the inclusive
    /// frame range around it where the separation stays below half that depth. Half depth keeps the window
    /// well inside the rep, so a shown frame is clearly mid-squat, and both window edges are bounded by
    /// higher samples. Nil without >= 5 hip+knee samples or without any down-up movement.
    static func repWindow(_ track: SubjectTrack) -> (window: ClosedRange<Int>, bottom: Int)? {
        var frames: [Int] = []
        var seps: [Double] = []
        for f in track.detections.keys.sorted() {
            guard let j = track.detections[f]?.joints else { continue }
            let hips = [j[.leftHip], j[.rightHip]].compactMap { $0 }.map(\.y).filter(\.isFinite)
            let knees = [j[.leftKnee], j[.rightKnee]].compactMap { $0 }.map(\.y).filter(\.isFinite)
            guard !hips.isEmpty, !knees.isEmpty else { continue }
            frames.append(f)
            seps.append(hips.reduce(0, +) / Double(hips.count) - knees.reduce(0, +) / Double(knees.count))
        }
        guard seps.count >= 5 else { return nil }
        let smooth = seps.indices.map { i -> Double in
            let w = seps[max(0, i - 2)...min(seps.count - 1, i + 2)].sorted()
            return w.count % 2 == 1 ? w[w.count / 2] : (w[w.count / 2 - 1] + w[w.count / 2]) / 2
        }
        // Down-up depth of each sample: how far it sits below the highest point on BOTH sides (the
        // squatMotion shape test). A monotonic drop (step back, perspective, track ends mid-squat) scores 0.
        var prefix = smooth, suffix = smooth
        for i in 1..<smooth.count { prefix[i] = max(prefix[i - 1], smooth[i]) }
        for i in stride(from: smooth.count - 2, through: 0, by: -1) { suffix[i] = max(suffix[i + 1], smooth[i]) }
        var lo = 0, depth = 0.0
        for i in smooth.indices {
            let d = min(prefix[i], suffix[i]) - smooth[i]
            if d > depth { lo = i; depth = d }
        }
        guard depth > 1e-9 else { return nil }
        let threshold = smooth[lo] + 0.5 * depth
        var start = lo, end = lo
        while start > 0, smooth[start - 1] < threshold { start -= 1 }
        while end < smooth.count - 1, smooth[end + 1] < threshold { end += 1 }
        return (frames[start]...frames[end], frames[lo])
    }

    /// Same as `pickerFrame(for:clipFrameCount: candidates.candidates.count, config:)`; the preferred call,
    /// because the clip length then comes from the same index space as the track frame indices and cannot be
    /// passed wrong. Pass the same `config` as to `pickableTracks(config:)` so the strongest-squatter gate
    /// uses the same `minSquatMotion` as the pickable rule.
    public func pickerFrame(for pickable: [TrackID], in candidates: CandidateSet, config: Config = Config()) -> PickerFrame? {
        pickerFrame(for: pickable, clipFrameCount: candidates.candidates.count, config: config)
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
