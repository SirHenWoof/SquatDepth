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

/// Measurements for a single detected rep.
public struct RepResult: Sendable, Equatable {
    public var verdict: DepthVerdict
    /// Minimum hip-knee-ankle angle in degrees at the bottom; nil if not measurable.
    public var minHipKneeAnkleAngleDegrees: Double?
    /// Time of the bottom position, in seconds.
    public var bottomTime: TimeInterval
    /// Rep duration in seconds (start of descent to end of ascent).
    public var duration: TimeInterval
    /// Overall confidence in 0...1.
    public var confidence: Double

    /// Creates a rep result.
    /// - Parameters:
    ///   - verdict: Depth outcome.
    ///   - minHipKneeAnkleAngleDegrees: Hip-knee-ankle angle at the bottom, or nil if not measurable.
    ///   - bottomTime: Time of the bottom position in seconds.
    ///   - duration: Rep duration in seconds.
    ///   - confidence: Overall confidence in 0...1.
    public init(
        verdict: DepthVerdict,
        minHipKneeAnkleAngleDegrees: Double?,
        bottomTime: TimeInterval,
        duration: TimeInterval,
        confidence: Double
    ) {
        self.verdict = verdict
        self.minHipKneeAnkleAngleDegrees = minHipKneeAnkleAngleDegrees
        self.bottomTime = bottomTime
        self.duration = duration
        self.confidence = confidence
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
