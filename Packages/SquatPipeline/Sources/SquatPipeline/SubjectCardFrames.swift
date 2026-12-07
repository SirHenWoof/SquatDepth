import Foundation

/// Why a person's card shows the frame it does.
public enum CardFrameBasis: Sendable, Equatable {
    /// The bottom frame of the person's own deepest down-up movement; `window` is `repWindow`'s range.
    case deepestRep(window: ClosedRange<Int>)
    /// No usable rep: the frame where the person is seen most clearly.
    case clearest
}

/// The frame a person's picker card is cut from.
public struct CardFrame: Sendable, Equatable {
    public var frameIndex: Int
    public var basis: CardFrameBasis

    public init(frameIndex: Int, basis: CardFrameBasis) {
        self.frameIndex = frameIndex
        self.basis = basis
    }
}

extension SubjectSelection {
    /// Each pickable person's own best frame for a picker card (unlike `pickerFrame`, which picks ONE shared
    /// frame; here two squatters each get their own bottom).
    ///
    /// Rule, per id:
    /// - Squatting: `scores[id].squatMotion` finite and >= `config.minSquatMotion` (inclusive) AND
    ///   `repWindow(track)` non-nil -> the rep's bottom frame, basis `.deepestRep(window)`.
    /// - Otherwise `.clearest`: among the track's detected frames, the largest person-box height (a missing
    ///   or non-finite box counts as 0, as in `pickerFrame`); then the higher mean joint confidence of the
    ///   detection (finite confidences only; `PersonDetection` has no single confidence field, so the mean
    ///   over `joints` stands in); then nearest the midpoint `Double(clipFrameCount - 1) / 2`; then lowest index.
    /// - Ids not in `tracks`, repeated ids, and tracks with no detections are dropped. The first track with
    ///   an id wins (as `track(id:)`); the result does not depend on any dictionary iteration order.
    ///
    /// - Parameter clipFrameCount: `CandidateSet.candidates.count` (the detection index space). Prefer
    ///   `cardFrames(for:in:)`. Pass the same `config` as to `pickableTracks(config:)`.
    ///
    /// Cost: O(D) over the pickable tracks' detections, plus `repWindow`'s sort for squatting tracks.
    public func cardFrames(for pickable: [TrackID], clipFrameCount: Int, config: Config = Config()) -> [TrackID: CardFrame] {
        guard !pickable.isEmpty else { return [:] }
        var byID: [TrackID: SubjectTrack] = [:]
        for track in tracks where byID[track.id] == nil { byID[track.id] = track }
        let midpoint = Double(clipFrameCount - 1) / 2

        var result: [TrackID: CardFrame] = [:]
        for id in pickable where result[id] == nil {
            guard let track = byID[id], !track.detections.isEmpty else { continue }
            if let m = scores[id]?.squatMotion, m.isFinite, m >= config.minSquatMotion,
               let rep = Self.repWindow(track) {
                result[id] = CardFrame(frameIndex: rep.bottom, basis: .deepestRep(window: rep.window))
            } else if let f = Self.clearestFrame(track, midpoint: midpoint) {
                result[id] = CardFrame(frameIndex: f, basis: .clearest)
            }
        }
        return result
    }

    /// Same as `cardFrames(for:clipFrameCount: candidates.candidates.count, config:)`; the preferred call,
    /// because the clip length then comes from the same index space as the track frame indices.
    public func cardFrames(for pickable: [TrackID], in candidates: CandidateSet, config: Config = Config()) -> [TrackID: CardFrame] {
        cardFrames(for: pickable, clipFrameCount: candidates.candidates.count, config: config)
    }

    /// Tallest box, then higher mean joint confidence, then nearest `midpoint`, then lowest index.
    /// A strict total order, so the result is independent of dictionary iteration order.
    private static func clearestFrame(_ track: SubjectTrack, midpoint: Double) -> Int? {
        var best: (frame: Int, height: Double, conf: Double, distance: Double)?
        for (f, detection) in track.detections {
            let h = personHeight(track, frame: f)
            let c = meanConfidence(detection)
            let d = abs(Double(f) - midpoint)
            if let b = best {
                let better: Bool
                if h != b.height { better = h > b.height }
                else if c != b.conf { better = c > b.conf }
                else if d != b.distance { better = d < b.distance }
                else { better = f < b.frame }
                guard better else { continue }
            }
            best = (f, h, c, d)
        }
        return best?.frame
    }

    /// Mean of the finite joint confidences; 0 when there are none (ranks last, never NaN).
    private static func meanConfidence(_ detection: PersonDetection) -> Double {
        var sum = 0.0, n = 0
        for k in detection.joints.values where k.confidence.isFinite {
            sum += k.confidence
            n += 1
        }
        return n > 0 ? sum / Double(n) : 0
    }
}
