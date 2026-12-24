import SwiftUI

/// What lines up between the videos, and a frame nudge for Video B (C20).
/// Contract: Tests/SquatUITests/CompareViewTests.swift.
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

    var canChooseReps: Bool { !repsA.isEmpty && !repsB.isEmpty }

    /// `.reps` only when the alignment is `.reps` and reps can be chosen.
    var mode: Mode {
        if case .reps = alignment, canChooseReps { .reps } else { .starts }
    }

    /// The rep each picker shows: the alignment's when that side has it, else its first; nil for an empty list.
    var selectedRepA: Int? {
        if case let .reps(rep, _) = alignment, repsA.contains(rep) { rep } else { repsA.first }
    }
    var selectedRepB: Int? {
        if case let .reps(_, rep) = alignment, repsB.contains(rep) { rep } else { repsB.first }
    }
    var nudgeText: String { Copy.compareNudgeValue(nudgeFrames) }

    /// Picking the mode already shown does nothing. `.reps` starts from each side's `selectedRep`.
    func select(_ mode: Mode) {
        guard mode != self.mode else { return }
        switch mode {
        case .starts: onSetAlignment(.starts)
        case .reps: setReps(selectedRepA, selectedRepB)
        }
    }
    func selectRepA(_ rep: Int) { setReps(rep, selectedRepB) }
    func selectRepB(_ rep: Int) { setReps(selectedRepA, rep) }
    func nudge(_ frames: Int) { onNudge(frames) }

    /// Reports nothing when a side has no rep or the pair is already the alignment.
    private func setReps(_ a: Int?, _ b: Int?) {
        guard let a, let b, alignment != .reps(a: a, b: b) else { return }
        onSetAlignment(.reps(a: a, b: b))
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if canChooseReps {
                choice(Copy.compareAlignLabel, options: [Mode.starts, .reps], selected: mode, title: title, onSelect: select)
                if mode == .reps, let repA = selectedRepA, let repB = selectedRepB {
                    choice(Copy.compareRepPickerA, options: repsA, selected: repA, title: Copy.repLabel, onSelect: selectRepA)
                    choice(Copy.compareRepPickerB, options: repsB, selected: repB, title: Copy.repLabel, onSelect: selectRepB)
                }
            } else {
                line(Copy.compareAlignLabel) { Text(title(.starts)) }
                    .accessibilityElement(children: .combine)
            }
            HStack(spacing: 8) {
                nudgeButton(Copy.compareNudgeEarlier, systemImage: "minus.circle", frames: -1)
                Text(nudgeText)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                nudgeButton(Copy.compareNudgeLater, systemImage: "plus.circle", frames: 1)
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func title(_ mode: Mode) -> String {
        switch mode {
        case .starts: Copy.compareAlignStarts
        case .reps: Copy.compareAlignReps
        }
    }

    /// Words beside the control when both fit on one line, else above it.
    private func line(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        let control = control().frame(minHeight: CompareLayout.minimumTarget)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(label)
                Spacer(minLength: 0)
                control
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                control
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A menu rather than a menu-style picker: its label wraps at large text sizes.
    private func choice<Value: Hashable>(
        _ label: String, options: [Value], selected: Value, title: @escaping (Value) -> String,
        onSelect: @escaping (Value) -> Void
    ) -> some View {
        line(label) {
            Menu {
                Picker(label, selection: Binding(get: { selected }, set: { onSelect($0) })) {
                    ForEach(options, id: \.self) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(title(selected)).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .frame(minHeight: CompareLayout.minimumTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(label)
            .accessibilityValue(title(selected))
        }
    }

    private func nudgeButton(_ label: String, systemImage: String, frames: Int) -> some View {
        Button { nudge(frames) } label: {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(minWidth: CompareLayout.minimumTarget, minHeight: CompareLayout.minimumTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityValue(nudgeText)
    }
}
