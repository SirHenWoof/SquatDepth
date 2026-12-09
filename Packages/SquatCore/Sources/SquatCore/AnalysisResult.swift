import Foundation

/// Depth outcome for one rep.
public enum DepthVerdict: Sendable, Equatable {
    /// Hip crease went below the top of the knee, outside the uncertainty band.
    case pass
    /// Hip stayed above the knee line, outside the uncertainty band.
    case fail
    /// Low confidence, missing data, or hip within the band around the knee line.
    case uncertain
}

/// Why a rep is uncertain, when a specific reason is known beyond the generic gates.
public enum RepUncertaintyReason: Sendable, Equatable {
    /// A mirrored-pass fail that the plain pass did not confirm: the hip may have been hidden at the bottom.
    case hipMayBeHidden
}

/// Measurements for a single detected rep.
public struct RepResult: Sendable, Equatable {
    public var verdict: DepthVerdict
    /// Minimum hip-knee-ankle angle in degrees at the bottom; nil if not measurable.
    public var minHipKneeAnkleAngleDegrees: Double?
    /// Time of the bottom position, in seconds.
    public var bottomTime: TimeInterval
    /// Rep duration in seconds (start of descent to end of ascent).
    public var duration: TimeInterval
    /// Overall confidence in 0...1. A sustained-pass rep may carry a confidence below `minRepConfidence`.
    public var confidence: Double
    /// Time (seconds) of the decisive depth frame, chosen by the depth basis BEFORE uncertainty gates:
    /// - depth basis pass (some sustained run of qualifying frames with d >= `depthBand` meets
    ///   `minDepthHoldFrames` and `minDepthHoldSeconds`): the FIRST frame of the earliest such run;
    /// - otherwise: the qualifying frame with the largest d (earliest on ties);
    /// - nil when no frame of the rep qualifies (not a hole, raw hip and knee valid: finite and confidence >= `validConfidence`).
    /// Still set when a gate (confidence or truncation on a non-pass basis, holes near the bottom, low valid fraction...) forces `uncertain`.
    /// May differ from `bottomTime` (the lowest-hip frame).
    public var depthTime: TimeInterval?
    /// Specific reason for an uncertain verdict; nil for every rep the analyzer produces.
    public var uncertaintyReason: RepUncertaintyReason?

    /// Creates a rep result.
    /// - Parameters:
    ///   - verdict: Depth outcome.
    ///   - minHipKneeAnkleAngleDegrees: Hip-knee-ankle angle at the bottom, or nil if not measurable.
    ///   - bottomTime: Time of the bottom position in seconds.
    ///   - duration: Rep duration in seconds.
    ///   - confidence: Overall confidence in 0...1.
    ///   - depthTime: Time of the decisive depth frame, or nil if no frame qualified.
    public init(
        verdict: DepthVerdict,
        minHipKneeAnkleAngleDegrees: Double?,
        bottomTime: TimeInterval,
        duration: TimeInterval,
        confidence: Double,
        depthTime: TimeInterval? = nil,
        uncertaintyReason: RepUncertaintyReason? = nil
    ) {
        self.verdict = verdict
        self.minHipKneeAnkleAngleDegrees = minHipKneeAnkleAngleDegrees
        self.bottomTime = bottomTime
        self.duration = duration
        self.confidence = confidence
        self.depthTime = depthTime
        self.uncertaintyReason = uncertaintyReason
    }
}

/// Set-level caveats surfaced to the user.
public enum AnalysisWarning: Sendable, Equatable {
    /// The camera appears to face the lifter head-on; depth is unreliable.
    case frontViewSuspected
    /// Too few valid frames to analyze.
    case insufficientData
    /// Overall keypoint confidence was low.
    case lowOverallConfidence
}

/// Output of `SquatAnalyzer.analyze`.
public struct AnalysisResult: Sendable, Equatable {
    /// Detected reps in chronological order; empty when the data was insufficient.
    public var reps: [RepResult]
    /// Set-level caveats; may be empty. Order is not significant.
    public var warnings: [AnalysisWarning]
    /// The body side used for measurement; nil if none could be chosen.
    public var sideUsed: Side?

    public init(reps: [RepResult] = [], warnings: [AnalysisWarning] = [], sideUsed: Side? = nil) {
        self.reps = reps
        self.warnings = warnings
        self.sideUsed = sideUsed
    }
}
