import CoreMedia
import Foundation
import SquatCore

/// One drawn limb segment between two raw joints of the chosen subject (both at/above validConfidence).
struct OverlaySegment: Sendable, Equatable {
    var from: Joint
    var to: Joint
    var a: NormalizedPoint
    var b: NormalizedPoint
    /// True for the analysed (measured) side's chain: drawn prominent; false: thin, ~40% opacity (D7).
    var isMeasuredSide: Bool
}

/// One drawn joint dot (raw keypoint of the chosen subject, confidence >= validConfidence).
struct OverlayJoint: Sendable, Equatable {
    var joint: Joint
    var point: NormalizedPoint
    var isMeasuredSide: Bool
}

/// Everything the overlay draws for ONE analysed frame (1:1 with `AnalysisTrace.frames`).
struct OverlayFrame: Sendable, Equatable {
    /// ANALYSED time (trace timeline, seconds). Player time = `time + OverlayTimeline.timeOffset`.
    var time: TimeInterval
    /// Limb segments (empty on hole frames and frames without a detection).
    var segments: [OverlaySegment]
    /// Joint dots (empty on hole frames and frames without a detection).
    var joints: [OverlayJoint]
    /// Depth (knee) line height, normalized image y (y up); nil = not drawn.
    var kneeLineY: Double?
    /// Smoothed hip height, normalized image y (y up); nil = not drawn.
    var hipLineY: Double?
    /// The trace's `isHole`: draw no skeleton and no lines, show the "No measurement" chip.
    var isHole: Bool
    /// The chosen subject has a detection (non-empty raw keypoints) on this frame.
    var hasDetection: Bool
    /// T3: the frame lies outside every analysis window (`FrameTrace.isTrimmed`): never analysed, so the
    /// builder leaves it empty (no segments, joints or lines) and the full-video view shows "Not analysed".
    var isTrimmed: Bool
    var phase: FrameTrace.Phase
    /// 0-based rep index (== index into `AnalysisResult.reps`), nil outside reps.
    var repIndex: Int?

    init(
        time: TimeInterval, segments: [OverlaySegment] = [], joints: [OverlayJoint] = [],
        kneeLineY: Double? = nil, hipLineY: Double? = nil, isHole: Bool = false, hasDetection: Bool = false,
        isTrimmed: Bool = false, phase: FrameTrace.Phase = .standing, repIndex: Int? = nil
    ) {
        self.time = time
        self.segments = segments
        self.joints = joints
        self.kneeLineY = kneeLineY
        self.hipLineY = hipLineY
        self.isHole = isHole
        self.hasDetection = hasDetection
        self.isTrimmed = isTrimmed
        self.phase = phase
        self.repIndex = repIndex
    }
}

/// A rep marker on the scrubber/strip. All times are on the PLAYER timeline (analysed time + offset).
struct RepMarker: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable, CaseIterable {
        /// verdict .pass.
        case depthMet
        /// verdict .fail.
        case aboveParallel
        /// verdict .uncertain.
        case couldntTell
    }

    /// 1-based, chronological (== the results row's repNumber).
    var repNumber: Int
    var id: Int { repNumber }
    /// `RepResult.bottomTime + timeOffset` (the report's bottom, NOT RepSpan.bottomTime).
    var bottomTime: TimeInterval
    /// First trace frame of the rep + offset (`RepSpan.startTime`); nil when the trace has no span for it.
    var startTime: TimeInterval?
    /// Last trace frame of the rep + offset (`RepSpan.endTime`); nil when the trace has no span for it.
    var endTime: TimeInterval?
    var kind: Kind

    init(repNumber: Int, bottomTime: TimeInterval, startTime: TimeInterval?, endTime: TimeInterval?, kind: Kind) {
        self.repNumber = repNumber
        self.bottomTime = bottomTime
        self.startTime = startTime
        self.endTime = endTime
        self.kind = kind
    }
}

/// The time-sorted overlay model for one session plus the D9 lookup rules (as corrected after T1: NO
/// leading hold). Pure value type, built by `OverlayTimelineBuilder` (or directly in tests).
struct OverlayTimeline: Sendable, Equatable {
    enum Direction: Sendable, Equatable { case previous, next }

    /// Two times closer than this are the same instant for lookups and frame steps (1e-4 s).
    static let matchingMargin: TimeInterval = 1e-4
    /// Lower bound of `holdTolerance` (0.05 s).
    static let minimumHoldTolerance: TimeInterval = 0.05

    /// Strictly increasing in `time` (caller's responsibility; the builder guarantees it).
    var frames: [OverlayFrame]
    /// Chronological, one per reported rep.
    var markers: [RepMarker]
    /// Player time - analysed time (`CandidateSet.originalStartTime`).
    var timeOffset: TimeInterval
    /// How long after an analysed frame it is still shown: `holdTolerance(forFrameTimes:)` of `frames`.
    var holdTolerance: TimeInterval
    /// frontViewSuspected: verdicts, markers and lines are as on a side view; the presentation adds
    /// `Copy.viewCaveat` ("less reliable from this angle").
    var viewCaveat: Bool

    /// `holdTolerance` is derived from the frame times (see `holdTolerance(forFrameTimes:)`).
    init(frames: [OverlayFrame], markers: [RepMarker] = [], timeOffset: TimeInterval = 0, viewCaveat: Bool = false) {
        self.frames = frames
        self.markers = markers
        self.timeOffset = timeOffset
        self.viewCaveat = viewCaveat
        self.holdTolerance = Self.holdTolerance(forFrameTimes: frames.map(\.time))
    }

    /// `max(1.5 * median interval, minimumHoldTolerance)`. Median of the POSITIVE consecutive intervals,
    /// upper median (`sorted[count / 2]`, the rule SubjectSelection uses); fewer than two frames -> 0.05.
    static func holdTolerance(forFrameTimes times: [TimeInterval]) -> TimeInterval {
        guard times.count >= 2 else { return minimumHoldTolerance }
        let intervals = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0 && $0.isFinite }.sorted()
        guard !intervals.isEmpty else { return minimumHoldTolerance }
        return max(1.5 * intervals[intervals.count / 2], minimumHoldTolerance)
    }

    /// Index of the frame to draw at `playerTime` (D9 as corrected): with `t = playerTime - timeOffset`,
    /// the LAST frame whose time is `<= t + matchingMargin` (binary search, O(log n)), provided
    /// `t - frame.time <= holdTolerance`; otherwise nil. nil before the first frame, in any gap longer
    /// than the tolerance, after `last + holdTolerance`, for an empty timeline and for a non-finite time.
    /// There is NO leading hold: a time inside a long leading gap after a frame-0 at 0.0 is nil (or
    /// frame 0 itself within the tolerance), never a later frame and never a held skeleton.
    func frameIndex(atPlayerTime playerTime: TimeInterval) -> Int? {
        let t = playerTime - timeOffset
        guard t.isFinite, let i = lastIndex(atOrBefore: t + Self.matchingMargin) else { return nil }
        return t - frames[i].time <= holdTolerance ? i : nil
    }

    /// `frames[frameIndex(atPlayerTime:)]`, or nil.
    func frame(atPlayerTime playerTime: TimeInterval) -> OverlayFrame? {
        frameIndex(atPlayerTime: playerTime).map { frames[$0] }
    }

    /// `frames[index].time + timeOffset`; nil when `index` is out of range.
    func playerTime(forFrameAt index: Int) -> TimeInterval? {
        frames.indices.contains(index) ? frames[index].time + timeOffset : nil
    }

    /// Player time of the adjacent analysed frame for frame stepping (never AVPlayerItem.step):
    /// `.next` = first frame whose player time is `> playerTime + matchingMargin`; `.previous` = last frame
    /// whose player time is `< playerTime - matchingMargin`. nil past either end and for an empty timeline.
    /// So from a seek target of frame i (up to 1e-6 s after it) the steps are i-1 / i+1; from inside a gap
    /// between i and i+1 they are i / i+1. Ignores `holdTolerance`.
    func adjacentFrameTime(from playerTime: TimeInterval, direction: Direction) -> TimeInterval? {
        let t = playerTime - timeOffset
        guard !t.isNaN else { return nil }
        let index: Int?
        switch direction {
        case .next:
            // First frame with time > t + margin = one past the last frame with time <= t + margin.
            let candidate = (lastIndex(atOrBefore: t + Self.matchingMargin) ?? -1) + 1
            index = candidate < frames.count ? candidate : nil
        case .previous:
            index = lastIndex(before: t - Self.matchingMargin)
        }
        return index.flatMap(playerTime(forFrameAt:))
    }

    /// Zero-tolerance seek target for frame `index`: `seekTime(forPlayerTime: playerTime(forFrameAt: index))`.
    func seekTime(forFrameAt index: Int) -> CMTime? {
        playerTime(forFrameAt: index).map(Self.seekTime(forPlayerTime:))
    }

    /// Seek target for a player time (D9 correction): `CMTime(value: ceil(t * 1e6), timescale: 1_000_000)`,
    /// i.e. microsecond precision rounded up. The result in seconds is `>= t - 1e-9` and `< t + 1e-5`; it can
    /// sit up to 1 ulp below the Double `t` because `t * 1e6` may round to an integer when the exact product is
    /// just below it (measured: 56 of 18,000 frame times came out about 5e-13 s low). That shortfall is only
    /// relative to the Double, not the sample's real rational PTS: for the usual timescales (600, 30000, 90000)
    /// the microsecond ceil still lands at or after the sample. With very fine timescales (around 1e9) it could
    /// land up to ~1 ns before the sample; this is flagged for the device check.
    /// Use with zero tolerance before/after. Negative or non-finite `t` -> `CMTime.zero`.
    /// A finite time too large for an Int64 microsecond count (about 292,000 years) also gives `.zero`.
    static func seekTime(forPlayerTime t: TimeInterval) -> CMTime {
        guard t.isFinite, t >= 0 else { return .zero }
        let micros = (t * 1_000_000).rounded(.up)
        guard micros < 9.0e18 else { return .zero }
        return CMTime(value: Int64(micros), timescale: 1_000_000)
    }

    // MARK: - Binary search (O(log n); `frames` is strictly increasing in time)

    /// Index of the last frame with `time <= limit`, nil when there is none.
    private func lastIndex(atOrBefore limit: TimeInterval) -> Int? {
        // Invariant: frames[..<lo] are <= limit, frames[hi...] are > limit.
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if frames[mid].time <= limit { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : nil
    }

    /// Index of the last frame with `time < limit`, nil when there is none.
    private func lastIndex(before limit: TimeInterval) -> Int? {
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if frames[mid].time < limit { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : nil
    }
}
