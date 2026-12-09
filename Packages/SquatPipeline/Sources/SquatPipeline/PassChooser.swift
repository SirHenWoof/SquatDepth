import Foundation
import SquatCore

/// Picks, for a whole clip, between the plain and the (already unmirrored) mirrored candidate sets (mirror-pass T3).
///
/// CONTRACT (Tests/SquatPipelineTests/PassChooserTests.swift):
///  * `passScore(of:)` = `validCoverage` of the lifter track: the auto-chosen track, else the pickable track with
///    the highest squatMotion when that is >= `minSquatMotion`, else 0.
///  * Mirrored wins only when its passScore exceeds plain's by more than `margin`, AND it does not turn a plain
///    `.chosen` selection into `.ambiguous` or `.none`. Everything else (ties, small leads) goes to plain.
///  * The result is `plain` untouched when plain wins; when mirrored wins it is the mirrored set with
///    `pass == .mirrored` and `plainCandidates == plain.candidates`.
/// T3 STUB: always returns `plain`.
public enum PassChooser {
    public static let margin = 0.10

    public static func passScore(of selection: SubjectSelection, config: SubjectSelection.Config = .init()) -> Double {
        0
    }

    public static func choose(plain: CandidateSet, mirrored: CandidateSet, margin: Double = PassChooser.margin) -> CandidateSet {
        plain
    }
}
