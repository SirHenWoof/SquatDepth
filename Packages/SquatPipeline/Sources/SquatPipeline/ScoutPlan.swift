import Foundation
import SquatCore

// P2a: scout-and-focus planning (pure, no Vision). docs/long-clip-perf-plan.md.
// STUB: compile-only; the logic lands after the tests.

/// Where a long clip needs full-rate detection, decided from a cheap plain "scout" pass (every `scoutStride`-th
/// decoded frame).
public enum ScoutPlan {
    public static let scoutStride = 3
    public static let focusMargin: TimeInterval = 1
    public static let scoutMinDuration: TimeInterval = 45

    public struct Config: Sendable, Equatable {
        public var scoutMinDuration: TimeInterval = ScoutPlan.scoutMinDuration
        public var focusMargin: TimeInterval = ScoutPlan.focusMargin
        /// Padding around each rep; defaults to `SquatAnalyzer.Configuration().trimPadding`.
        public var trimPadding: TimeInterval = 5
        public init() {}
    }

    public enum Outcome: Sendable, Equatable {
        /// Clip shorter than `scoutMinDuration`: today's path (full-rate plain + mirrored over the whole clip).
        case noScout
        /// Scouted, no squat motion found: focus = the whole clip.
        case wholeClip
        /// Scouted: full-rate ranges (ascending, disjoint, clamped to 0...clipDuration, times on the normalized timeline).
        case focus([ClosedRange<TimeInterval>])
    }

    /// Decides from the scout candidate set (see the file header for the rule).
    public static func plan(
        scout: CandidateSet, clipDuration: TimeInterval,
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        selectionConfig: SubjectSelection.Config = .init(),
        config: Config = Config()
    ) -> Outcome {
        .noScout
    }

    /// The pure range step: pads each rep span by `trimPadding + focusMargin`, clamps to 0...clipDuration, sorts and
    /// merges ranges that overlap or touch (next.lower <= previous.upper). Empty input -> empty output.
    public static func ranges(
        forRepSpans spans: [ClosedRange<TimeInterval>], clipDuration: TimeInterval, config: Config = Config()
    ) -> [ClosedRange<TimeInterval>] {
        []
    }

    /// The span of one kept rep on the normalized timeline: bottomTime - duration ... bottomTime + duration
    /// (conservative: the bottom is somewhere inside the rep, the rep lasts `duration`).
    public static func span(of rep: RepResult) -> ClosedRange<TimeInterval> {
        0...0
    }
}
