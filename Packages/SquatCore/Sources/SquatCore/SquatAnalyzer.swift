import Foundation

/// Turns a pose time series into reps and depth verdicts. Pure and deterministic.
///
/// Keypoint coordinates are accepted unvalidated: values outside [0, 1] (e.g. slightly off-frame
/// joints) are used as given; only non-finite values and low confidence mark a point missing.
///
/// Trim to squats (`trimToSquats`, default on): a first pass over the whole clip finds the reps; each
/// set (reps whose `trimPadding`-padded spans overlap or touch) is then re-analysed on its own window,
/// so walking about, racking and long idle stretches between sets no longer feed the side, thigh,
/// baseline or warnings. A clip that is one set from start to end is analysed exactly as untrimmed.
///
/// Limitation: within a slice the standing baseline is global (median of the highest 20% of smoothed
/// hip heights over the slice). A set that starts or ends crouched, or whose standing height drifts
/// (camera moves, lifter walks toward the camera), skews the baseline and can mis-segment reps. The
/// first pass uses the whole-clip baseline, so on a long drifting clip it can still find a spurious rep
/// (adding a window) or miss one (dropping it); the per-set pass only repairs reps inside a window.
///
/// Segmentation runs on the compacted series of frames whose hip is measurable after bounded
/// interpolation; frames with no usable hip are skipped, not treated as standing.
///
/// "Thigh lengths" below means the hip-to-knee distance (aspect-corrected) of the chosen side.
public struct SquatAnalyzer: Sendable {
    /// Tunable thresholds. Defaults are starting points to be validated on real footage.
    public struct Configuration: Sendable, Equatable {
        /// Minimum keypoint confidence for a point to count as valid. Default 0.3.
        public var validConfidence: Double = 0.3
        /// Half-width of the `uncertain` band around the knee line, in thigh lengths. Default 0.03.
        public var depthBand: Double = 0.03
        /// Offset of the depth line above the knee center toward the top of the knee, in thigh lengths. Default 0.
        public var topOfKneeOffset: Double = 0
        /// Temporal smoothing window in seconds. Default 0.15.
        public var smoothingWindow: TimeInterval = 0.15
        /// Longest gap in seconds that may be interpolated; longer gaps stay missing. Default 0.2.
        public var maxInterpolationGap: TimeInterval = 0.2
        /// Minimum hip vertical travel for a rep, in thigh lengths. Default 0.25.
        public var minExcursion: Double = 0.25
        /// Fraction of excursion that defines the top/bottom phases. Default 0.10.
        public var phaseFraction: Double = 0.10
        /// Minimum seconds between reps. Default 0.3.
        public var minRepSeparation: TimeInterval = 0.3
        /// Reps with confidence below this are `uncertain`, unless the depth basis is a sustained pass:
        /// every frame of that dip already had the hip and knee individually detected
        /// (>= `validConfidence`), so a dim window around the lowest point does not override what was
        /// seen. Fail and uncertain bases are still gated. Default 0.5.
        public var minRepConfidence: Double = 0.5
        /// Minimum fraction of frames inside a rep with hip, knee and ankle all valid; below it the rep is `uncertain`. Default 0.7.
        public var minValidFraction: Double = 0.7
        /// Minimum fraction of PRESENT frames (non-empty keypoints) in which a side's hip, knee and ankle
        /// are all valid for that side to be selected. Default 0.6.
        public var minSideCoverage: Double = 0.6
        /// Shoulder-width to thigh-length ratio above which a frame looks front-on. Default 0.5.
        public var frontViewRatio: Double = 0.5
        /// Fraction of frames that must look front-on to warn. Default 0.5.
        public var frontViewFrameFraction: Double = 0.5

        /// Half-width in seconds of the window around the bottom used for confidence. Default 0.15.
        public var bottomWindow: TimeInterval = 0.15
        /// Minimum number of frames, of present frames and of usable-hip frames to analyze at all. Default 5.
        public var minFrames: Int = 5
        /// Mean joint confidence over present frames (a missing joint on a present frame counts as 0) below
        /// which `lowOverallConfidence` is raised. Default 0.5.
        public var minOverallConfidence: Double = 0.5

        /// A rep whose measured minimum hip-knee-ankle angle (the reported `minHipKneeAnkleAngleDegrees`,
        /// at the bottom frame of the smoothed series) is strictly greater than this is not reported:
        /// legs-straight bobs such as walking the bar back are not squats. Real side-view squats measured
        /// 62-64 degrees; false reps 175-176. An unmeasurable (nil) angle is kept (never guess), as is an
        /// angle exactly at the cut-off. Default 120.
        public var maxRepKneeAngleDegrees: Double = 120

        /// Depth-ever-below rule ("if the hip ever drops below the knee joint, that is depth"), sustained to
        /// reject single-frame noise: a rep passes only if some run of CONSECUTIVE qualifying frames (in the
        /// rep, not a hole, raw hip and knee valid) all with depth d >= `depthBand` has at least this many
        /// frames. A frame-count floor guards high-noise low-rate clips where one frame spans 0.1 s. The rule is
        /// applied within the rep's own set window when trimming; a rep counts as cut off (`truncated`) only
        /// at a real data edge (clip start/end, or the person's first/last usable frame), never at a trim
        /// edge. Default 3.
        public var minDepthHoldFrames: Int = 3
        /// Sustained-dip rule: that run must also last at least this long, measured as
        /// (last frame time - first frame time) + the median analysed frame interval of the clip
        /// (3 frames at 30 fps = 0.1 s), compared with a 1e-9 s tolerance. The time floor keeps the hold
        /// frame-rate independent (60 fps needs 6 frames). Default 0.1.
        public var minDepthHoldSeconds: TimeInterval = 0.1

        /// Analyse only a window around each set of reps (see `analyzeCore`): frames outside every
        /// window are trimmed and each set gets its own side, thigh, baseline and gates. Off analyses
        /// the whole clip as one slice (kept for A/B checks and tests). Default true.
        public var trimToSquats: Bool = true
        /// Seconds kept before the first and after the last rep of each set; padded reps that overlap
        /// or touch form one set. A negative or non-finite value disables trimming. Default 5.
        public var trimPadding: TimeInterval = 5

        public init() {}
    }

    /// Thresholds used by `analyze`. Mutate before analyzing; the analyzer itself is stateless.
    public var configuration: Configuration

    /// Creates an analyzer.
    /// - Parameter configuration: Thresholds to use; defaults are starting points to validate on real footage.
    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Analyzes a set. Input is sorted by time and de-duplicated internally.
    ///
    /// - Parameters:
    ///   - frames: Pose frames (any order; may be variable-rate).
    ///   - imageAspectRatio: Image width / height; x is scaled by this in all angle/length math.
    /// - Returns: Reps, warnings and side used. Missing data, holes near the bottom or a low valid fraction always yield `uncertain`; low rep confidence or truncation (at a real data edge, never a trim edge) does so only when the rep has no sustained pass. Never a guess.
    public func analyze(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double) -> AnalysisResult {
        analyzeCore(frames: inputFrames, imageAspectRatio: aspect, recordTrace: false).result
    }

    /// Single implementation behind `analyze` and `analyzeWithTrace`, so the trace can never
    /// change a result. Trace work is skipped entirely unless `recordTrace` is set.
    ///
    /// Trim to squats (`trimToSquats`): pass 1 analyses the whole clip only to find the kept reps.
    /// Their spans, each padded by `trimPadding`, are merged where they overlap or touch into one
    /// cluster per set, clamped to the clip. Each cluster's frames (lower <= time <= upper) are then
    /// analysed as their own slice (own side, thigh, baseline and gates), and the results combined:
    /// reps in time order, `sideUsed` of the cluster with the most reps (ties to the earliest),
    /// warnings a de-duplicated union in first-appearance order. One cluster that covers every frame
    /// returns pass 1 unchanged. No kept reps, trimming off or a pass-1 bail-out return pass 1.
    ///
    /// A rep is truncated only by a real data edge, never by a trim edge: if a cluster's slice reports
    /// a rep cut off at an edge that was trimmed, that edge is widened to the cluster's territory bound
    /// (the previous cluster's final window, the next cluster's start, or the clip edge) and the
    /// cluster is re-run ONCE; that result is accepted as is. If any cluster slice comes back
    /// `insufficientData` (it should not: it holds a rep), the whole pass-1 answer is used instead.
    ///
    /// - Parameter slice: Test seam. When set, EVERY slice analysis (pass 1, each cluster, each
    ///   widened re-run) goes through it instead of `analyzeSlice`.
    func analyzeCore(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double, recordTrace: Bool,
                     slice: SliceAnalysis? = nil)
        -> (result: AnalysisResult, trace: AnalysisTrace?) {
        let analyse: SliceAnalysis = slice ?? { f, a, r in self.analyzeSlice(frames: f, aspect: a, recordTrace: r) }
        let c = configuration
        let frames = Self.sortedUnique(inputFrames)
        // Pass 1 records the trace too when one is wanted: it is O(n), and it is the answer whenever
        // nothing gets trimmed (or as the fallback), which avoids a third decode of the same frames.
        let pass1 = analyse(frames, aspect, recordTrace)
        let pad = c.trimPadding
        guard c.trimToSquats, pad.isFinite, pad >= 0, !pass1.segments.isEmpty,
              !pass1.result.warnings.contains(.insufficientData),
              let clipStart = frames.first?.time, let clipEnd = frames.last?.time else {
            return (pass1.result, pass1.trace)
        }
        let n = frames.count
        let times = frames.map(\.time)

        // Clusters: padded spans merged where they overlap or touch, clamped to the clip.
        var spans: [(lo: TimeInterval, hi: TimeInterval)] = []
        for seg in pass1.segments.sorted(by: { $0.startTime < $1.startTime }) {
            let lo = max(clipStart, seg.startTime - pad), hi = min(clipEnd, seg.endTime + pad)
            if let last = spans.last, lo <= last.hi { spans[spans.count - 1].hi = max(last.hi, hi) }
            else { spans.append((lo, hi)) }
        }
        /// First index with times[idx] >= value (or > value when `strict`).
        func bound(_ value: Double, strict: Bool = false) -> Int {
            var lo = 0, hi = n
            while lo < hi {
                let mid = (lo + hi) / 2
                if strict ? times[mid] <= value : times[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        // Frame index ranges; a span holding no frame (cannot happen for a kept rep) is dropped.
        let initial: [Range<Int>] = spans.map { bound($0.lo)..<bound($0.hi, strict: true) }.filter { !$0.isEmpty }
        guard !initial.isEmpty else { return (pass1.result, pass1.trace) }
        if initial.count == 1, initial[0] == 0..<n { return (pass1.result, pass1.trace) }

        var finals: [(range: Range<Int>, outcome: SliceOutcome)] = []
        for (k, r) in initial.enumerated() {
            // Territory: up to the previous cluster's FINAL window, and up to the next cluster's start.
            let floor = finals.last.map(\.range.upperBound) ?? 0
            let ceiling = k + 1 < initial.count ? initial[k + 1].lowerBound : n
            var range = r
            var outcome = analyse(Array(frames[range]), aspect, recordTrace)
            if outcome.result.warnings.contains(.insufficientData) { return (pass1.result, pass1.trace) }
            let widenStart = range.lowerBound > floor && outcome.segments.contains(where: \.truncatedAtStart)
            let widenEnd = range.upperBound < ceiling && outcome.segments.contains(where: \.truncatedAtEnd)
            if widenStart || widenEnd {
                range = (widenStart ? floor : range.lowerBound)..<(widenEnd ? ceiling : range.upperBound)
                outcome = analyse(Array(frames[range]), aspect, recordTrace)
                if outcome.result.warnings.contains(.insufficientData) { return (pass1.result, pass1.trace) }
            }
            finals.append((range, outcome))
        }

        // Combine. `max(by:)` keeps the LAST maximum, so scan for the first one explicitly.
        var reps: [RepResult] = []
        var warnings: [AnalysisWarning] = []
        var lead = 0
        for (k, f) in finals.enumerated() {
            reps += f.outcome.result.reps
            for w in f.outcome.result.warnings where !warnings.contains(w) { warnings.append(w) }
            if f.outcome.result.reps.count > finals[lead].outcome.result.reps.count { lead = k }
        }
        let side = finals[lead].outcome.result.sideUsed
        let result = AnalysisResult(reps: reps, warnings: warnings, sideUsed: side)
        guard recordTrace else { return (result, nil) }

        // Full-length trace: trimmed frames are neutral standing entries that echo the raw keypoints of
        // the combined side; analysed frames come from their cluster's trace with `repIndex` shifted
        // into the combined rep list. Header values (thigh, baseline, front view) are the lead cluster's.
        let joints: (Joint, Joint, Joint)? = side.map {
            $0 == .left ? (.leftHip, .leftKnee, .leftAnkle) : (.rightHip, .rightKnee, .rightAnkle)
        }
        var out = frames.map { f in
            FrameTrace(time: f.time, hip: joints.flatMap { f.keypoints[$0.0] },
                       knee: joints.flatMap { f.keypoints[$0.1] }, ankle: joints.flatMap { f.keypoints[$0.2] },
                       isTrimmed: true)
        }
        var repOffset = 0
        for f in finals {
            if let t = f.outcome.trace {
                for (j, ft) in t.frames.prefix(f.range.count).enumerated() {
                    var e = ft
                    e.repIndex = ft.repIndex.map { $0 + repOffset }
                    e.isTrimmed = false
                    out[f.range.lowerBound + j] = e
                }
            }
            repOffset += f.outcome.result.reps.count
        }
        let header = finals[lead].outcome.trace
        var trace = AnalysisTrace(sideUsed: side, thighLength: header?.thighLength ?? 0,
                                  baselineY: header?.baselineY ?? 0, minExcursion: header?.minExcursion ?? 0,
                                  frames: out)
        trace.frontViewOverFraction = header?.frontViewOverFraction
        trace.frontViewMedianRatio = header?.frontViewMedianRatio
        let covered = finals.reduce(0) { $0 + $1.range.count }
        trace.analysisWindows = covered == n ? [] : finals.map { times[$0.range.lowerBound]...times[$0.range.upperBound - 1] }
        return (result, trace)
    }

    /// Depth verdict of one rep from its frames alone, before any uncertainty gate. Single linear pass.
    ///
    /// d > 0 means the hip is below the depth line (y up). `depthAt` returns d for a qualifying frame and
    /// nil otherwise. A sustained run is a maximal stretch of consecutive frames that all qualify with
    /// d >= `depthBand`; pass iff some run has >= `minDepthHoldFrames` frames and lasts
    /// (last - first) + `medianInterval` >= `minDepthHoldSeconds`. Otherwise fail iff the largest
    /// qualifying d is <= -`depthBand`, else uncertain (including when nothing qualifies).
    /// - Returns: The verdict and the decisive time: the first frame of the earliest qualifying run on
    ///   pass, else the deepest qualifying frame (earliest on ties); nil when no frame qualifies.
    func depthBasis(_ span: Range<Int>, times: [Double], medianInterval: Double, depthAt: (Int) -> Double?)
        -> (verdict: DepthVerdict, time: TimeInterval?) {
        let c = configuration
        var best: (d: Double, index: Int)?
        var runStart: Int?
        for i in span {
            guard let d = depthAt(i) else { runStart = nil; continue }
            if best.map({ d > $0.d }) ?? true { best = (d, i) }
            guard d >= c.depthBand else { runStart = nil; continue }
            let s = runStart ?? i
            runStart = s
            // Checked as the run grows, so the first frame to satisfy both thresholds ends the scan
            // with the earliest run; a run's length and duration only grow, so this equals checking at its end.
            if i - s + 1 >= c.minDepthHoldFrames, times[i] - times[s] + medianInterval >= c.minDepthHoldSeconds - 1e-9 {
                return (.pass, times[s])
            }
        }
        guard let best else { return (.uncertain, nil) }
        return (best.d <= -c.depthBand ? .fail : .uncertain, times[best.index])
    }

    /// Sorts by time, drops non-finite times, and collapses duplicate timestamps (keeping the
    /// frame with the most total confidence so the result does not depend on input order).
    static func sortedUnique(_ frames: [PoseFrame]) -> [PoseFrame] {
        // Fixed joint order: float addition is not associative, so Dictionary order would make ties nondeterministic.
        func score(_ f: PoseFrame) -> Double { Joint.allCases.reduce(0) { $0 + (f.keypoints[$1]?.confidence ?? 0) } }
        let sorted = frames.filter { $0.time.isFinite }.enumerated().sorted {
            $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset
        }.map(\.element)
        var out: [PoseFrame] = []
        for f in sorted {
            if let last = out.last, last.time == f.time {
                if score(f) > score(last) { out[out.count - 1] = f }
            } else { out.append(f) }
        }
        return out
    }

    /// Front-view statistics. Advisory: left/right shoulder (and hip) separation, aspect-corrected and in
    /// thigh lengths, above `frontViewRatio` in more than `frontViewFrameFraction` of measurable frames.
    /// `ratios` (per-frame separation, for the debug trace) is only collected on request.
    func frontViewStats(frames: [PoseFrame], aspect: Double, thigh: Double, collectRatios: Bool)
        -> (suspected: Bool, overFraction: Double?, medianRatio: Double?) {
        let c = configuration
        var measurable = 0, front = 0
        var ratios: [Double] = []
        for f in frames {
            guard let ratio = FrontViewRule.separationRatio(
                keypoints: f.keypoints, aspect: aspect, thigh: thigh, validConfidence: c.validConfidence) else { continue }
            measurable += 1
            if collectRatios { ratios.append(ratio) }
            if FrontViewRule.isFrontOn(ratio: ratio, configuration: c) { front += 1 }
        }
        let suspected = measurable >= c.minFrames && Double(front) / Double(measurable) > c.frontViewFrameFraction
        return (suspected, measurable > 0 ? Double(front) / Double(measurable) : nil, Geometry.median(ratios))
    }
}

// MARK: - Slice analysis (one pass over one window)

/// One kept rep of a slice analysis, with which side(s) of the slice it was cut off at.
struct SliceSegment: Equatable {
    var startTime: TimeInterval
    var endTime: TimeInterval
    var truncatedAtStart: Bool
    var truncatedAtEnd: Bool
}

/// What analysing one slice (the whole clip in pass 1, a cluster window in pass 2) returns.
struct SliceOutcome {
    var result: AnalysisResult
    var trace: AnalysisTrace?
    var segments: [SliceSegment]
}

/// Test seam: when passed to `analyzeCore`, EVERY slice analysis (pass 1, each cluster, each widened re-run)
/// goes through this closure instead of calling `analyzeSlice` directly.
typealias SliceAnalysis = (_ frames: [PoseFrame], _ aspect: Double, _ recordTrace: Bool) -> SliceOutcome

extension SquatAnalyzer {
    /// Analyses one slice of frames as a whole: the entire clip in pass 1, one set's window in pass 2.
    /// Every statistic (side, thigh, baseline, warnings, gates) comes from this slice alone. Input is
    /// sorted and de-duplicated here (a no-op for the orchestrator's already sorted slices).
    ///
    /// Coverage and mean confidence are measured over PRESENT frames (non-empty keypoints), so a
    /// person who is absent for most of a long clip is not penalised for the frames they are not in;
    /// a present but weakly detected frame still counts against both. Fewer than `minFrames` present
    /// frames is `insufficientData`, so a handful of detections cannot count as full coverage.
    func analyzeSlice(frames inputFrames: [PoseFrame], aspect: Double, recordTrace: Bool) -> SliceOutcome {
        let c = configuration
        let insufficientResult = AnalysisResult(reps: [], warnings: [.insufficientData], sideUsed: nil)
        // Bail-out result; its trace still has one (standing, empty) entry per sorted frame.
        var insufficient: SliceOutcome {
            SliceOutcome(result: insufficientResult,
                         trace: recordTrace ? AnalysisTrace.empty(frames: Self.sortedUnique(inputFrames)) : nil,
                         segments: [])
        }
        guard aspect.isFinite, aspect > 0 else { return insufficient }
        let frames = Self.sortedUnique(inputFrames)
        guard frames.count >= c.minFrames else { return insufficient }
        let n = frames.count
        let present = frames.reduce(0) { $0 + ($1.keypoints.isEmpty ? 0 : 1) }
        guard present >= c.minFrames else { return insufficient }
        let times = frames.map(\.time)

        // Side selection. Mean confidence counts missing joints on present frames as 0, so a side that
        // is occluded part of the time loses to a fully tracked one even if the rest is high. Absent
        // frames (no keypoints at all) are in neither numerator nor denominator.
        func tracks(_ side: Side) -> (hip: JointTrack, knee: JointTrack, ankle: JointTrack) {
            let j: (Joint, Joint, Joint) = side == .left ? (.leftHip, .leftKnee, .leftAnkle) : (.rightHip, .rightKnee, .rightAnkle)
            return (JointTrack(frames: frames, joint: j.0, validConfidence: c.validConfidence, aspect: aspect),
                    JointTrack(frames: frames, joint: j.1, validConfidence: c.validConfidence, aspect: aspect),
                    JointTrack(frames: frames, joint: j.2, validConfidence: c.validConfidence, aspect: aspect))
        }
        func coverage(_ t: (hip: JointTrack, knee: JointTrack, ankle: JointTrack)) -> Double {
            Double((0..<n).filter { t.hip.valid[$0] && t.knee.valid[$0] && t.ankle.valid[$0] }.count) / Double(present)
        }
        func meanConfidence(_ t: (hip: JointTrack, knee: JointTrack, ankle: JointTrack)) -> Double {
            (t.hip.confidence.reduce(0, +) + t.knee.confidence.reduce(0, +) + t.ankle.confidence.reduce(0, +)) / Double(3 * present)
        }
        let left = tracks(.left), right = tracks(.right)
        let leftOK = coverage(left) >= c.minSideCoverage
        let rightOK = coverage(right) >= c.minSideCoverage
        guard leftOK || rightOK else { return insufficient }
        let side: Side
        if leftOK, rightOK { side = meanConfidence(right) > meanConfidence(left) + 1e-12 ? .right : .left }
        else { side = leftOK ? .left : .right }
        let t = side == .left ? left : right

        var warnings: [AnalysisWarning] = []

        // Thigh length (aspect-corrected hip-knee distance): median over the set. A median is
        // robust to noise and to foreshortening at the bottom, so depth is scale-stable.
        // Per-frame samples come from `FrontViewRule.thighLength`, the definition shared with the live framing
        // guide. It scales x per point exactly as `JointTrack` does, so samples are bit-identical to the former
        // inline distance; the only difference is that a sample whose distance overflows to infinity (possible
        // only for aspect ratios near Double's limit) is now dropped instead of entering the median.
        let (hipJoint, kneeJoint): (Joint, Joint) = side == .left ? (.leftHip, .leftKnee) : (.rightHip, .rightKnee)
        var thighs: [Double] = []
        for i in 0..<n where t.hip.valid[i] && t.knee.valid[i] {
            if let hip = frames[i].keypoints[hipJoint], let knee = frames[i].keypoints[kneeJoint],
               let s = FrontViewRule.thighLength(hip: hip, knee: knee, aspect: aspect) {
                thighs.append(s)
            }
        }
        guard let thigh = Geometry.median(thighs), thigh.isFinite, thigh > 1e-6 else { return insufficient }

        // Smooth (after bounded gap interpolation) every coordinate we measure from.
        func smooth(_ v: [Double]) -> [Double] {
            Smoothing.movingAverage(
                times: times,
                values: Smoothing.interpolateGaps(times: times, values: v, maxGap: c.maxInterpolationGap),
                window: c.smoothingWindow)
        }
        let hipX = smooth(t.hip.x), hipY = smooth(t.hip.y)
        let kneeX = smooth(t.knee.x), kneeY = smooth(t.knee.y)
        let ankleX = smooth(t.ankle.x), ankleY = smooth(t.ankle.y)

        let usable = (0..<n).filter { hipY[$0].isFinite }
        guard usable.count >= c.minFrames, let baseline = Segmentation.baseline(usable.map { hipY[$0] }) else {
            return insufficient
        }

        if meanConfidence(t) < c.minOverallConfidence { warnings.append(.lowOverallConfidence) }
        let front = frontViewStats(frames: frames, aspect: aspect, thigh: thigh, collectRatios: recordTrace)
        if front.suspected { warnings.append(.frontViewSuspected) }

        let segments = Segmentation.segment(
            times: usable.map { times[$0] }, hipY: usable.map { hipY[$0] },
            baseline: baseline, thigh: thigh, configuration: c)

        // Prefix sums over the (sorted) frames let each rep be scored with two binary searches
        // instead of a scan, keeping the whole analysis O(n log n).
        var confPrefix = [Double](repeating: 0, count: n + 1)
        var validPrefix = [Int](repeating: 0, count: n + 1)
        var holePrefix = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            confPrefix[i + 1] = confPrefix[i] + t.hip.confidence[i] + t.knee.confidence[i] + t.ankle.confidence[i]
            validPrefix[i + 1] = validPrefix[i] + (t.hip.valid[i] && t.knee.valid[i] && t.ankle.valid[i] ? 1 : 0)
            // A hole is a frame still unmeasurable after bounded interpolation.
            let finite = hipX[i].isFinite && hipY[i].isFinite && kneeX[i].isFinite && kneeY[i].isFinite
                && ankleX[i].isFinite && ankleY[i].isFinite
            holePrefix[i + 1] = holePrefix[i] + (finite ? 0 : 1)
        }
        /// First index with times[idx] >= value (or > value when `strict`).
        func bound(_ value: Double, strict: Bool = false) -> Int {
            var lo = 0, hi = n
            while lo < hi {
                let mid = (lo + hi) / 2
                if strict ? times[mid] <= value : times[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        // Reach of a hole that could hide the true bottom: the smoothing kernel and the bottom window.
        let holeReach = max(c.bottomWindow, c.smoothingWindow) + 1e-9
        // Median gap between analysed frames, once per clip: one frame's worth of duration in the
        // sustained-dip rule (so N frames at rate r last N / r), robust to variable frame rate.
        let medianInterval = Geometry.median(zip(times, times.dropFirst()).map { $1 - $0 }) ?? 0
        // Per-frame depth d on frames that may decide depth; nil otherwise. A frame qualifies only if it
        // is not a hole and its RAW hip and knee were validly detected, so gap-filled or weak frames
        // (whose smoothed values are partly invented) never decide.
        func qualifyingDepth(_ i: Int) -> Double? {
            guard t.hip.valid[i], t.knee.valid[i], holePrefix[i + 1] == holePrefix[i] else { return nil }
            return (Self.kneeReferenceY(smoothedKneeY: kneeY[i], thighLength: thigh, configuration: c) - hipY[i]) / thigh
        }

        var reps: [RepResult] = []
        // Segments that survive the knee-bend rule; only these reach the trace, so dropped reps
        // leave their frames `.standing` and the survivors are numbered 0..<n contiguously.
        var keptSegments: [RepSegment] = []
        for seg in segments {
            let b = usable[seg.bottom]
            let bt = times[b]

            // Confidence: mean hip/knee/ankle confidence around the bottom (missing = 0) and the
            // fraction of frames in the rep where all three joints were validly detected.
            let cLo = bound(bt - c.bottomWindow - 1e-9), cHi = bound(bt + c.bottomWindow + 1e-9, strict: true)
            let confCount = 3 * (cHi - cLo)
            let windowConfidence = confCount > 0 ? (confPrefix[cHi] - confPrefix[cLo]) / Double(confCount) : 0

            let rLo = bound(seg.startTime - 1e-9), rHi = bound(seg.endTime + 1e-9, strict: true)
            let inRep = rHi - rLo
            let allValid = validPrefix[rHi] - validPrefix[rLo]
            let validFraction = inRep > 0 ? Double(allValid) / Double(inRep) : 0
            let confidence = min(windowConfidence, validFraction)

            // Never guess: if un-interpolated missing data lies near the chosen bottom, the true
            // bottom could be inside the hole, so the measured frame is just the nearest edge.
            let hLo = bound(bt - holeReach), hHi = bound(bt + holeReach, strict: true)
            let nearHole = holePrefix[hHi] - holePrefix[hLo] > 0

            let measurable = [hipX[b], hipY[b], kneeX[b], kneeY[b], ankleX[b], ankleY[b]].allSatisfy(\.isFinite)
            var angle: Double?
            if measurable {
                angle = Geometry.angleDegrees(vertex: (kneeX[b], kneeY[b]), a: (hipX[b], hipY[b]), b: (ankleX[b], ankleY[b]))
            }
            if let a = angle, a > c.maxRepKneeAngleDegrees { continue }
            let depth = depthBasis(rLo..<rHi, times: times, medianInterval: medianInterval, depthAt: qualifyingDepth)
            var verdict = depth.verdict
            // A cut-off clip may have missed the deepest part, so it cannot support a fail or an
            // uncertain basis. A sustained hip-below-knee dip that WAS seen is depth however the clip
            // starts or ends, so truncation does not block a pass. Likewise the rep-confidence gate
            // (mean joint confidence around the lowest point) only blocks a non-pass basis: each frame
            // of a sustained dip was individually seen. Holes, measurability and valid fraction still
            // gate every verdict.
            let passSeen = depth.verdict == .pass
            let cutOff = seg.truncated && !passSeen
            let lowConfidence = !passSeen && confidence < c.minRepConfidence
            if !measurable || nearHole || cutOff || validFraction < c.minValidFraction || lowConfidence {
                verdict = .uncertain
            }
            keptSegments.append(seg)
            reps.append(RepResult(
                verdict: verdict, minHipKneeAnkleAngleDegrees: angle, bottomTime: bt,
                duration: max(0, seg.endTime - seg.startTime), confidence: confidence, depthTime: depth.time))
        }
        let result = AnalysisResult(reps: reps, warnings: warnings, sideUsed: side)
        let sliceSegments = keptSegments.map {
            SliceSegment(startTime: $0.startTime, endTime: $0.endTime,
                         truncatedAtStart: $0.truncatedAtStart, truncatedAtEnd: $0.truncatedAtEnd)
        }
        guard recordTrace else { return SliceOutcome(result: result, trace: nil, segments: sliceSegments) }
        let trace = AnalysisTrace.build(
            frames: frames, side: side, configuration: c, thigh: thigh, baseline: baseline,
            hipY: hipY, kneeY: kneeY, ankleY: ankleY, hipX: hipX, kneeX: kneeX, ankleX: ankleX,
            usable: usable, segments: keptSegments, front: front)
        return SliceOutcome(result: result, trace: trace, segments: sliceSegments)
    }
}
