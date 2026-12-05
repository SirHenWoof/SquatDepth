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
        /// Reps with confidence below this are `uncertain`. Default 0.5.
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
    /// - Returns: Reps, warnings and side used. Low-confidence or missing data yields `uncertain`, never a guess.
    public func analyze(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double) -> AnalysisResult {
        analyzeCore(frames: inputFrames, imageAspectRatio: aspect, recordTrace: false).result
    }

    /// Single implementation behind `analyze` and `analyzeWithTrace`, so the trace can never
    /// change a result. Trace work is skipped entirely unless `recordTrace` is set.
    func analyzeCore(frames inputFrames: [PoseFrame], imageAspectRatio aspect: Double, recordTrace: Bool)
        -> (result: AnalysisResult, trace: AnalysisTrace?) {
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
        var thighs: [Double] = []
        for i in 0..<n where t.hip.valid[i] && t.knee.valid[i] {
            thighs.append(Geometry.distance(dx: t.hip.x[i] - t.knee.x[i], dy: t.hip.y[i] - t.knee.y[i]))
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
            var verdict = DepthVerdict.uncertain
            if measurable {
                angle = Geometry.angleDegrees(vertex: (kneeX[b], kneeY[b]), a: (hipX[b], hipY[b]), b: (ankleX[b], ankleY[b]))
                // d > 0: hip below the depth line (y up, so below = smaller y).
                let d = (Self.kneeReferenceY(smoothedKneeY: kneeY[b], thighLength: thigh, configuration: c) - hipY[b]) / thigh
                if d >= c.depthBand { verdict = .pass } else if d <= -c.depthBand { verdict = .fail }
            }
            if let a = angle, a > c.maxRepKneeAngleDegrees { continue }
            if !measurable || nearHole || seg.truncated || validFraction < c.minValidFraction || confidence < c.minRepConfidence {
                verdict = .uncertain
            }
            keptSegments.append(seg)
            reps.append(RepResult(
                verdict: verdict, minHipKneeAnkleAngleDegrees: angle, bottomTime: bt,
                duration: max(0, seg.endTime - seg.startTime), confidence: confidence))
        }
        let result = AnalysisResult(reps: reps, warnings: warnings, sideUsed: side)
        guard recordTrace else { return (result, nil) }
        let trace = AnalysisTrace.build(
            frames: frames, side: side, configuration: c, thigh: thigh, baseline: baseline,
            hipY: hipY, kneeY: kneeY, ankleY: ankleY, hipX: hipX, kneeX: kneeX, ankleX: ankleX,
            usable: usable, segments: keptSegments, front: front)
        return (result, trace)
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
            var seps: [Double] = []
            for (l, r) in [(Joint.leftShoulder, Joint.rightShoulder), (.leftHip, .rightHip)] {
                if let a = f.keypoints[l], let b = f.keypoints[r],
                   a.confidence >= c.validConfidence, b.confidence >= c.validConfidence,
                   a.x.isFinite, b.x.isFinite {
                    seps.append(abs(a.x - b.x) * aspect / thigh)
                }
            }
            guard !seps.isEmpty else { continue }
            measurable += 1
            let ratio = seps.reduce(0, +) / Double(seps.count)
            if collectRatios { ratios.append(ratio) }
            if ratio > c.frontViewRatio { front += 1 }
        }
        let suspected = measurable >= c.minFrames && Double(front) / Double(measurable) > c.frontViewFrameFraction
        return (suspected, measurable > 0 ? Double(front) / Double(measurable) : nil, Geometry.median(ratios))
    }
}
