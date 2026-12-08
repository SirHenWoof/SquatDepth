import Foundation

/// Turns a pose time series into reps and depth verdicts. Pure and deterministic.
///
/// Keypoint coordinates are accepted unvalidated: values outside [0, 1] (e.g. slightly off-frame
/// joints) are used as given; only non-finite values and low confidence mark a point missing.
///
/// Limitation: the standing baseline is global (median of the highest 20% of smoothed hip heights
/// over the whole set). A set that starts or ends crouched, or whose standing height drifts
/// (camera moves, lifter walks toward the camera), skews the baseline and can mis-segment reps.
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
        /// Minimum fraction of frames a side needs to be selected. Default 0.6.
        public var minSideCoverage: Double = 0.6
        /// Shoulder-width to thigh-length ratio above which a frame looks front-on. Default 0.5.
        public var frontViewRatio: Double = 0.5
        /// Fraction of frames that must look front-on to warn. Default 0.5.
        public var frontViewFrameFraction: Double = 0.5

        /// Half-width in seconds of the window around the bottom used for confidence. Default 0.15.
        public var bottomWindow: TimeInterval = 0.15
        /// Minimum number of usable frames to analyze at all. Default 5.
        public var minFrames: Int = 5
        /// Mean joint confidence (missing counts as 0) below which `lowOverallConfidence` is raised. Default 0.5.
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
        /// frames. A frame-count floor guards high-noise low-rate clips where one frame spans 0.1 s. Default 3.
        public var minDepthHoldFrames: Int = 3
        /// Sustained-dip rule: that run must also last at least this long, measured as
        /// (last frame time - first frame time) + the median analysed frame interval of the clip
        /// (3 frames at 30 fps = 0.1 s), compared with a 1e-9 s tolerance. The time floor keeps the hold
        /// frame-rate independent (60 fps needs 6 frames). Default 0.1.
        public var minDepthHoldSeconds: TimeInterval = 0.1

        /// STUB (trim-to-squats): analyse only a window around each set of reps. Default true.
        public var trimToSquats: Bool = true
        /// STUB (trim-to-squats): seconds of standing kept before and after each set's reps. Default 5.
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
    /// - Returns: Reps, warnings and side used. Missing data, holes near the bottom or a low valid fraction always yield `uncertain`; low rep confidence or truncation does so only when the rep has no sustained pass. Never a guess.
    public func analyze(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double) -> AnalysisResult {
        analyzeCore(frames: inputFrames, imageAspectRatio: aspect, recordTrace: false).result
    }

    /// Single implementation behind `analyze` and `analyzeWithTrace`, so the trace can never
    /// change a result. Trace work is skipped entirely unless `recordTrace` is set.
    func analyzeCore(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double, recordTrace: Bool,
                     slice: SliceAnalysis? = nil)
        -> (result: AnalysisResult, trace: AnalysisTrace?) {
        _ = slice  // STUB: the engineer routes every pass-1 and pass-2 slice analysis through this seam.
        let c = configuration
        let insufficientResult = AnalysisResult(reps: [], warnings: [.insufficientData], sideUsed: nil)
        // Bail-out result; its trace still has one (standing, empty) entry per sorted frame.
        var insufficient: (result: AnalysisResult, trace: AnalysisTrace?) {
            (insufficientResult, recordTrace ? AnalysisTrace.empty(frames: Self.sortedUnique(inputFrames)) : nil)
        }
        guard aspect.isFinite, aspect > 0 else { return insufficient }
        let frames = Self.sortedUnique(inputFrames)
        guard frames.count >= c.minFrames else { return insufficient }
        let n = frames.count
        let times = frames.map(\.time)

        // Side selection. Mean confidence counts missing joints as 0, so a side that is
        // occluded part of the time loses to a fully tracked one even if the rest is high.
        func tracks(_ side: Side) -> (hip: JointTrack, knee: JointTrack, ankle: JointTrack) {
            let j: (Joint, Joint, Joint) = side == .left ? (.leftHip, .leftKnee, .leftAnkle) : (.rightHip, .rightKnee, .rightAnkle)
            return (JointTrack(frames: frames, joint: j.0, validConfidence: c.validConfidence, aspect: aspect),
                    JointTrack(frames: frames, joint: j.1, validConfidence: c.validConfidence, aspect: aspect),
                    JointTrack(frames: frames, joint: j.2, validConfidence: c.validConfidence, aspect: aspect))
        }
        func coverage(_ t: (hip: JointTrack, knee: JointTrack, ankle: JointTrack)) -> Double {
            Double((0..<n).filter { t.hip.valid[$0] && t.knee.valid[$0] && t.ankle.valid[$0] }.count) / Double(n)
        }
        func meanConfidence(_ t: (hip: JointTrack, knee: JointTrack, ankle: JointTrack)) -> Double {
            (t.hip.confidence.reduce(0, +) + t.knee.confidence.reduce(0, +) + t.ankle.confidence.reduce(0, +)) / Double(3 * n)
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
        guard recordTrace else { return (result, nil) }
        let trace = AnalysisTrace.build(
            frames: frames, side: side, configuration: c, thigh: thigh, baseline: baseline,
            hipY: hipY, kneeY: kneeY, ankleY: ankleY, hipX: hipX, kneeX: kneeX, ankleX: ankleX,
            usable: usable, segments: keptSegments, front: front)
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

// MARK: - STUB seam for the trim-to-squats tests (replace with the real implementation)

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
    /// STUB: runs today's whole-slice analysis. Real version must report the kept segments.
    func analyzeSlice(frames: [PoseFrame], aspect: Double, recordTrace: Bool) -> SliceOutcome {
        let r = analyzeCore(frames: frames, imageAspectRatio: aspect, recordTrace: recordTrace)
        return SliceOutcome(result: r.result, trace: r.trace, segments: [])
    }
}
