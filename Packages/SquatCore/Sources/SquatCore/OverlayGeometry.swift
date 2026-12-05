import Foundation

// Shared pure overlay geometry (Milestone 4): used by the debug PNGs (SquatPipeline) and the playback
// overlay (SquatUI), so both draw exactly what the analyzer measured.

extension SquatAnalyzer {
    /// THE knee (depth) reference line formula, in image y units (bottom-left origin, y up):
    /// `smoothedKneeY + configuration.topOfKneeOffset * thighLength`.
    ///
    /// Every consumer uses this one function: the rep verdict and `FrameTrace.depthD`
    /// (`d = (kneeReferenceY - smoothedHipY) / thighLength`, d > 0 = hip below the line),
    /// `AnalysisTrace.depthLineY(at:configuration:)` (adds the hole/missing-knee rule) and the debug PNGs.
    /// No validation: callers decide what to do with missing or non-finite inputs.
    public static func kneeReferenceY(smoothedKneeY: Double, thighLength: Double, configuration: Configuration) -> Double {
        smoothedKneeY + configuration.topOfKneeOffset * thighLength
    }
}

/// Frame span of one reported rep on the trace timeline (analysed-frame times, seconds).
public struct RepSpan: Sendable, Equatable {
    /// Time of the FIRST trace frame whose `repIndex` is this rep.
    public var startTime: TimeInterval
    /// Time of the rep's `.bottom` key frame (lowest smoothed hip among non-hole bottom-phase frames of
    /// the rep, earliest on ties; same rule as `AnalysisTrace.keyFrames()`); nil when every bottom-phase
    /// frame of the rep is a hole.
    public var bottomTime: TimeInterval?
    /// Time of the LAST trace frame whose `repIndex` is this rep.
    public var endTime: TimeInterval
    /// Index into `AnalysisTrace.frames` of the first frame of the rep.
    public var startFrameIndex: Int
    /// Index into `AnalysisTrace.frames` of the `.bottom` key frame; nil exactly when `bottomTime` is nil.
    public var bottomFrameIndex: Int?
    /// Index into `AnalysisTrace.frames` of the last frame of the rep.
    public var endFrameIndex: Int

    public init(startTime: TimeInterval, bottomTime: TimeInterval?, endTime: TimeInterval,
                startFrameIndex: Int, bottomFrameIndex: Int?, endFrameIndex: Int) {
        self.startTime = startTime
        self.bottomTime = bottomTime
        self.endTime = endTime
        self.startFrameIndex = startFrameIndex
        self.bottomFrameIndex = bottomFrameIndex
        self.endFrameIndex = endFrameIndex
    }
}

extension AnalysisTrace {
    /// Height (y, image units, bottom-left origin, y up) of the depth (knee) line on one trace frame:
    /// `smoothedKneeY + configuration.topOfKneeOffset * thighLength`, the same line the verdict and
    /// `depthD` use, so `(depthLineY - smoothedHipY) / thighLength == depthD`.
    ///
    /// Returns nil when `frameIndex` is out of range, the frame is a hole (`isHole`), or the frame has
    /// no smoothed knee. Pass the configuration the trace was analysed with.
    public func depthLineY(at frameIndex: Int, configuration: SquatAnalyzer.Configuration) -> Double? {
        guard frames.indices.contains(frameIndex) else { return nil }
        let f = frames[frameIndex]
        // A hole frame may still carry a smoothed knee (another joint is missing); never draw a line
        // the analyzer could not use there.
        guard !f.isHole, let knee = f.smoothedKneeY else { return nil }
        return SquatAnalyzer.kneeReferenceY(smoothedKneeY: knee, thighLength: thighLength, configuration: configuration)
    }

    /// One span per reported rep, keyed by rep index (the trace's `repIndex`, which equals the index
    /// into `AnalysisResult.reps`: reps dropped by the knee-bend rule are absent and the survivors are
    /// keyed `0..<reps.count`). Empty when there are no reps.
    public func repSpans() -> [Int: RepSpan] {
        // One O(n) pass for the frame ranges, then the key-frame bottom rule within each range.
        var range: [Int: (lo: Int, hi: Int)] = [:]
        for (i, f) in frames.enumerated() {
            guard let r = f.repIndex else { continue }
            range[r] = (range[r]?.lo ?? i, i)
        }
        var out: [Int: RepSpan] = [:]
        out.reserveCapacity(range.count)
        for (r, span) in range {
            let bottom = bottomFrame(rep: r, from: span.lo, through: span.hi).best
            out[r] = RepSpan(
                startTime: frames[span.lo].time, bottomTime: bottom.map { frames[$0].time }, endTime: frames[span.hi].time,
                startFrameIndex: span.lo, bottomFrameIndex: bottom, endFrameIndex: span.hi)
        }
        return out
    }
}

/// Fixed skeleton connectivity shared by the debug PNGs and the playback overlay.
public enum SkeletonTopology {
    /// The limb chain of one side, top to bottom: shoulder, hip, knee, ankle.
    public static func chain(side: Side) -> [Joint] {
        switch side {
        case .left: [.leftShoulder, .leftHip, .leftKnee, .leftAnkle]
        case .right: [.rightShoulder, .rightHip, .rightKnee, .rightAnkle]
        }
    }
}
