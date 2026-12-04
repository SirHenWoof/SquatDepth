import Foundation
import SquatCore

// Pure track scoring and subject choice (stage 2 -> 3). No Vision / CoreVideo imports.

/// Why and how strongly a track was ranked.
public struct TrackScore: Sendable, Equatable {
    /// Frames with an anchor detection.
    public var frames: Int
    /// Fraction of clip frames in which the track has hip and knee at/above the valid confidence.
    public var validCoverage: Double
    /// Robust hip-knee separation excursion in median thigh lengths (down-then-up only), else 0.
    public var squatMotion: Double
    /// Final ranking value (squatMotion first, then coverage; tie-breaks last).
    public var score: Double
    /// Meets the frame-count and valid-seconds minimums.
    public var eligible: Bool

    public init(frames: Int, validCoverage: Double, squatMotion: Double, score: Double, eligible: Bool) {
        self.frames = frames
        self.validCoverage = validCoverage
        self.squatMotion = squatMotion
        self.score = score
        self.eligible = eligible
    }
}

/// Stage 2: tracks, scores and the automatic choice derived from a `CandidateSet`.
public struct SubjectSelection: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// A track was selected automatically.
        case chosen
        /// Two or more tracks, none (or no clear winner) with squat motion: nothing is guessed.
        case ambiguous
        /// No usable track at all.
        case none
    }

    /// Tunable scoring parameters (defaults are the approved values).
    public struct Config: Sendable, Equatable {
        /// Eligibility: anchor detections >= max(minFrames, minFrameFraction * clip frames) ...
        public var minFrames = 15
        public var minFrameFraction = 0.10
        /// ... AND at least this many seconds of frames with hip and knee at/above `validConfidence`.
        public var minValidSeconds = 1.0
        /// Same value as the analyzer's validConfidence (not lowered; [0.1, 0.3) still feeds linking and squatMotion).
        public var validConfidence = 0.3
        /// Winner needs at least this squatMotion (thigh lengths; the analyzer's minExcursion) ...
        public var minSquatMotion = 0.25
        /// ... and at least this multiple of the runner-up's.
        ///
        /// The same two constants drive the lone-eligible guard: when exactly one track is eligible but some
        /// INELIGIBLE track has squatMotion >= minSquatMotion and >= dominanceRatio * the eligible track's
        /// squatMotion (both inclusive), the result is `.ambiguous` instead of choosing the lone track.
        /// Rationale: a lifter seen too briefly to be eligible must not lose to an eligible bystander.
        /// `.track` / `.point` overrides still resolve.
        public var dominanceRatio = 1.5
        /// Robust excursion = percentile(hi) - percentile(lo) of the hip-knee separation series.
        public var lowPercentile = 0.05
        public var highPercentile = 0.95
        /// Need this many hip+knee samples before a motion estimate means anything.
        public var minMotionSamples = 10
        /// Down-then-up: the deepest dip must fall this fraction of the robust range below the running max
        /// both before and after it. Monotonic drift (walkers, perspective) has no "up" side and scores 0.
        public var downUpFraction = 0.5
        /// `.point` accepts a track whose anchor is within this aspect-corrected distance (image-height units).
        public var pointTolerance = 0.1
        public init() {}
    }

    public var tracks: [SubjectTrack]
    public var scores: [TrackID: TrackScore]
    public var autoChoice: TrackID?
    public var status: Status
    public var imageAspectRatio: Double

    public init(
        tracks: [SubjectTrack], scores: [TrackID: TrackScore], autoChoice: TrackID?,
        status: Status, imageAspectRatio: Double
    ) {
        self.tracks = tracks
        self.scores = scores
        self.autoChoice = autoChoice
        self.status = status
        self.imageAspectRatio = imageAspectRatio
    }

    /// True iff the status is `.chosen`, exactly one track is eligible and there is more than one track in
    /// total, i.e. the choice was made from a lone eligible track while others existed.
    public var loneEligibleOfMany: Bool {
        status == .chosen && tracks.count > 1 && tracks.filter { scores[$0.id]?.eligible == true }.count == 1
    }

    /// No tracks, status `.none`.
    public static let empty = SubjectSelection(
        tracks: [], scores: [:], autoChoice: nil, status: .none, imageAspectRatio: 1)

    /// Links and scores. Deterministic and independent of candidate order.
    public static func select(
        from set: CandidateSet, config: Config = Config(), linking: SubjectTracking.Config = .init()
    ) -> SubjectSelection {
        let tracks = SubjectTracking.link(set, config: linking)
        let aspect = set.imageAspectRatio > 0 && set.imageAspectRatio.isFinite ? set.imageAspectRatio : 1
        let clipFrames = max(set.times.count, set.candidates.count)
        let interval = medianInterval(set.times)
        var scores: [TrackID: TrackScore] = [:]
        var tieBreak: [TrackID: Double] = [:]
        for t in tracks {
            let m = metrics(t, aspect: aspect, clipFrames: clipFrames, interval: interval, config: config)
            scores[t.id] = m.score
            tieBreak[t.id] = m.sizeCentrality
        }
        let eligible = tracks.filter { scores[$0.id]?.eligible == true }
        func status(_ s: SubjectSelection.Status, _ choice: TrackID? = nil) -> SubjectSelection {
            SubjectSelection(tracks: tracks, scores: scores, autoChoice: choice, status: s, imageAspectRatio: aspect)
        }
        switch eligible.count {
        case 0:
            return status(.none)
        case 1:
            // A lone usable track is the subject whether or not it squats (single-person clips must work),
            // unless an ineligible track squats clearly more (see Config.dominanceRatio): then don't guess.
            let loneMotion = scores[eligible[0].id]?.squatMotion ?? 0
            let overshadowed = tracks.contains { t in
                guard t.id != eligible[0].id, let m = scores[t.id]?.squatMotion else { return false }
                return m >= config.minSquatMotion && m >= config.dominanceRatio * loneMotion
            }
            return overshadowed ? status(.ambiguous) : status(.chosen, eligible[0].id)
        default:
            // Rank: squatMotion, then valid coverage, then size/centrality (tie-breaks only), then id.
            // Pair each eligible track with its score up front (eligible implies a score exists).
            let paired = eligible.compactMap { t in scores[t.id].map { (track: t, score: $0) } }
            let ranked = paired.sorted { pa, pb in
                let a = pa.track, b = pb.track, sa = pa.score, sb = pb.score
                if sa.squatMotion != sb.squatMotion { return sa.squatMotion > sb.squatMotion }
                if sa.validCoverage != sb.validCoverage { return sa.validCoverage > sb.validCoverage }
                let ta = tieBreak[a.id] ?? 0, tb = tieBreak[b.id] ?? 0
                if ta != tb { return ta > tb }
                return a.id < b.id
            }
            let win = ranked[0].score.squatMotion, second = ranked[1].score.squatMotion
            // Mean confidence is deliberately not a term: the lifter's hips (0.2-0.8) lose to a confident bystander.
            if win >= config.minSquatMotion && win >= config.dominanceRatio * second {
                return status(.chosen, ranked[0].track.id)
            }
            return status(.ambiguous)  // never guess a bystander
        }
    }

    /// Track a choice refers to, or nil (`.automatic` with no auto choice, unknown id, `.point` near no track).
    ///
    /// `.point` only looks at the detections IN `frameIndex` (no search through time): the track whose
    /// anchor (same anchor rule as linking) is nearest, aspect-corrected, within `Config().pointTolerance`.
    public func resolve(_ choice: SubjectChoice) -> TrackID? {
        resolve(choice, config: Config())
    }

    public func resolve(_ choice: SubjectChoice, config: Config) -> TrackID? {
        switch choice {
        case .automatic:
            return autoChoice
        case let .track(id):
            return tracks.contains { $0.id == id } ? id : nil
        case let .point(x, y, frameIndex):
            guard x.isFinite, y.isFinite else { return nil }
            var best: (id: TrackID, d: Double)?
            for t in tracks {
                guard let det = t.detections[frameIndex], let a = SubjectTracking.anchor(of: det.joints) else { continue }
                let d = hypot((a.x - x) * imageAspectRatio, a.y - y)
                guard d <= config.pointTolerance else { continue }
                if let cur = best {
                    if d < cur.d || (d == cur.d && t.id < cur.id) { best = (t.id, d) }
                } else {
                    best = (t.id, d)
                }
            }
            return best?.id
        }
    }

    /// One PoseFrame per input frame: the resolved track's detection joints verbatim, EMPTY keypoints
    /// on gaps or when nothing resolves. Times come from `set.times`.
    public func poseFrames(for choice: SubjectChoice = .automatic, in set: CandidateSet) -> [PoseFrame] {
        let track = resolve(choice).flatMap { id in tracks.first { $0.id == id } }
        return set.times.enumerated().map { i, t in
            PoseFrame(time: t, keypoints: track?.detections[i]?.joints ?? [:])
        }
    }

    // MARK: Metrics

    private static func medianInterval(_ times: [TimeInterval]) -> Double {
        let d = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0 }.sorted()
        return d.isEmpty ? 1.0 / 30 : d[d.count / 2]
    }

    private static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }

    /// Linear-interpolated percentile of an ascending array.
    private static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let pos = min(max(q, 0), 1) * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(lo + 1, sorted.count - 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }

    private static func metrics(
        _ t: SubjectTrack, aspect: Double, clipFrames: Int, interval: Double, config: Config
    ) -> (score: TrackScore, sizeCentrality: Double) {
        var validFrames = 0
        var seps: [Double] = []     // hip y - knee y, in image heights, per frame with both
        var thighs: [Double] = []   // aspect-corrected thigh length per such frame
        for f in t.frameIndices {
            guard let j = t.detections[f]?.joints else { continue }
            let hips = [j[.leftHip], j[.rightHip]].compactMap { $0 }
            let knees = [j[.leftKnee], j[.rightKnee]].compactMap { $0 }
            if hips.contains(where: { $0.confidence >= config.validConfidence })
                && knees.contains(where: { $0.confidence >= config.validConfidence }) { validFrames += 1 }
            guard !hips.isEmpty, !knees.isEmpty else { continue }
            let hy = hips.map(\.y).reduce(0, +) / Double(hips.count)
            let ky = knees.map(\.y).reduce(0, +) / Double(knees.count)
            seps.append(hy - ky)
            var sides: [Double] = []
            for (h, k) in [(SquatCore.Joint.leftHip, SquatCore.Joint.leftKnee), (.rightHip, .rightKnee)] {
                if let a = j[h], let b = j[k] { sides.append(hypot((a.x - b.x) * aspect, a.y - b.y)) }
            }
            if sides.isEmpty {
                let hx = hips.map(\.x).reduce(0, +) / Double(hips.count)
                let kx = knees.map(\.x).reduce(0, +) / Double(knees.count)
                sides = [hypot((hx - kx) * aspect, hy - ky)]
            }
            thighs.append(sides.reduce(0, +) / Double(sides.count))
        }

        let frames = t.detections.count
        let needed = max(config.minFrames, Int((config.minFrameFraction * Double(clipFrames)).rounded(.up)))
        let eligible = frames >= needed && Double(validFrames) * interval >= config.minValidSeconds - 1e-6
        let coverage = clipFrames > 0 ? Double(validFrames) / Double(clipFrames) : 0

        var motion = 0.0
        let thigh = median(thighs)
        if seps.count >= config.minMotionSamples, thigh > 1e-6 {
            // Median-of-5 smoothing removes single-frame keypoint spikes before taking extremes.
            let norm = seps.map { $0 / thigh }
            let smooth = norm.indices.map { i in
                median(Array(norm[max(0, i - 2)...min(norm.count - 1, i + 2)]))
            }
            let sorted = smooth.sorted()
            let range = percentile(sorted, config.highPercentile) - percentile(sorted, config.lowPercentile)
            // Down-then-up: some sample sits well below the running max on BOTH sides of it.
            var prefix = smooth, suffix = smooth
            for i in 1..<smooth.count { prefix[i] = max(prefix[i - 1], smooth[i]) }
            for i in stride(from: smooth.count - 2, through: 0, by: -1) { suffix[i] = max(suffix[i + 1], smooth[i]) }
            let shape = smooth.indices.map { min(prefix[$0] - smooth[$0], suffix[$0] - smooth[$0]) }.max() ?? 0
            if range > 0, shape >= config.downUpFraction * range { motion = range }
        }

        // Size / centrality: tie-break only.
        let heights = t.frameIndices.compactMap { t.boxes[$0].map { $0.person.maxY - $0.person.minY } }
        let xs = t.frameIndices.compactMap { t.detections[$0].flatMap { SubjectTracking.anchor(of: $0.joints)?.x } }
        let meanX = xs.isEmpty ? 0.5 : xs.reduce(0, +) / Double(xs.count)
        let sizeCentrality = median(heights) * (1 - 0.5 * min(1, 2 * abs(meanX - 0.5)))

        // Composite for display; ranking itself is lexicographic in select().
        let score = motion + 1e-3 * coverage + 1e-6 * sizeCentrality
        return (TrackScore(frames: frames, validCoverage: coverage, squatMotion: motion, score: score, eligible: eligible), sizeCentrality)
    }
}
