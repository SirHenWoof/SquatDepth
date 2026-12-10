import Foundation
import SquatCore

// P2a: merging the scout set with the full-rate focus sets (pure). STUB: compile-only.

public struct ScoutMergeResult: Sendable, Equatable {
    /// Scout frames outside the focus ranges plus the chosen pass's full-rate frames inside them, ascending, one per time.
    public var set: CandidateSet
    /// Indices into `set` of the frames inside the focus ranges (ascending).
    public var focusIndices: [Int]
    /// Pass decision scored on the focus frames only; nil when no mirrored set was given.
    public var decision: PassDecision?
}

public enum ScoutMerge {
    /// Times closer than this are the same time.
    public static let timeEpsilon: TimeInterval = 1e-6

    /// The frames of `set` whose time lies in any of `ranges` (closed), in order, same aspect/start/pass;
    /// `plainCandidates` is subset the same way. Use this for `PassChooser` scoring on the focus frames only.
    public static func focusSubset(of set: CandidateSet, ranges: [ClosedRange<TimeInterval>]) -> CandidateSet {
        set
    }

    /// Merge. `focusPlain`/`focusMirrored` are full-rate sets (mirrored already unmirrored, same times as plain).
    /// Full-rate frames outside `ranges` are ignored; scout frames inside `ranges` are replaced by full-rate ones.
    /// The pass is chosen by `PassChooser.chooseWithDecision` on `focusSubset` of each. If mirrored wins, `set.pass`
    /// is `.mirrored` and `set.plainCandidates` holds plain candidates for every merged frame (scout frames outside
    /// the ranges are plain only, so they appear in both arrays).
    public static func merge(
        scout: CandidateSet, ranges: [ClosedRange<TimeInterval>],
        focusPlain: CandidateSet, focusMirrored: CandidateSet?,
        margin: Double = PassChooser.margin, selectionConfig: SubjectSelection.Config = .init()
    ) -> ScoutMergeResult {
        ScoutMergeResult(set: scout, focusIndices: [], decision: nil)
    }
}
