import SwiftUI

/// What lines up between the videos, and a frame nudge for Video B (C20).
/// Contract: Tests/SquatUITests/CompareViewTests.swift. COMPILE-ONLY STUB.
///
/// - Choice between "starts" and "chosen reps"; the rep pickers show only in the reps mode, which is offered only
///   when both lists have a rep.
/// - Nudge buttons call `onNudge(-1)` (earlier) and `onNudge(1)` (later); `nudgeText` shows the value.
struct CompareAlignmentControl: View {
    enum Mode: Sendable, Hashable { case starts, reps }

    let alignment: CompareAlignment
    let repsA: [Int]
    let repsB: [Int]
    let nudgeFrames: Int
    var onSetAlignment: (CompareAlignment) -> Void
    var onNudge: (Int) -> Void

    init(
        alignment: CompareAlignment, repsA: [Int], repsB: [Int], nudgeFrames: Int,
        onSetAlignment: @escaping (CompareAlignment) -> Void, onNudge: @escaping (Int) -> Void
    ) {
        self.alignment = alignment
        self.repsA = repsA
        self.repsB = repsB
        self.nudgeFrames = nudgeFrames
        self.onSetAlignment = onSetAlignment
        self.onNudge = onNudge
    }

    var canChooseReps: Bool { false }
    /// `.reps` only when the alignment is `.reps` and reps can be chosen.
    var mode: Mode { .starts }
    /// The rep each picker shows: the alignment's when that side has it, else its first; nil for an empty list.
    var selectedRepA: Int? { nil }
    var selectedRepB: Int? { nil }
    var nudgeText: String { "" }

    /// Picking the mode already shown does nothing. `.reps` starts from each side's `selectedRep`.
    func select(_ mode: Mode) {}
    func selectRepA(_ rep: Int) {}
    func selectRepB(_ rep: Int) {}
    func nudge(_ frames: Int) {}

    var body: some View { EmptyView() }
}
