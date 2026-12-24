import Foundation

/// The side is before its first frame's moment (`first`) or past its last (`last`).
enum CompareHold: Sendable, Equatable {
    case first, last
}

/// The shared clock of two clips. `lead = max(anchorA, anchorB)`; each side starts at `lead - anchor`;
/// `duration` is the later of the two ends. Anchors are not clamped to the clip. nil, non-finite or negative
/// durations count as 0; non-finite anchors and times count as 0. No result is ever negative or NaN (a negative
/// display time counts as 0).
struct CompareTimeline: Sendable, Equatable {
    private let startA: TimeInterval
    private let startB: TimeInterval
    private let durationA: TimeInterval
    private let durationB: TimeInterval

    init(durationA: TimeInterval?, durationB: TimeInterval?, anchorA: TimeInterval, anchorB: TimeInterval) {
        let a = Self.finite(anchorA)
        let b = Self.finite(anchorB)
        let lead = max(a, b)
        startA = lead - a
        startB = lead - b
        self.durationA = max(Self.finite(durationA ?? 0), 0)
        self.durationB = max(Self.finite(durationB ?? 0), 0)
    }

    var duration: TimeInterval { max(endTime(.a), endTime(.b)) }

    /// Shared time of the side's first frame.
    func startTime(_ s: CompareSide) -> TimeInterval {
        switch s {
        case .a: startA
        case .b: startB
        }
    }

    /// Shared time of the side's last frame.
    func endTime(_ s: CompareSide) -> TimeInterval {
        startTime(s) + clipDuration(s)
    }

    /// The side's own display time at a shared time, clamped to the clip.
    func displayTime(_ s: CompareSide, at shared: TimeInterval) -> TimeInterval {
        min(max(Self.finite(shared) - startTime(s), 0), clipDuration(s))
    }

    /// nil from `startTime` through `endTime` inclusive.
    func hold(_ s: CompareSide, at shared: TimeInterval) -> CompareHold? {
        let time = Self.finite(shared)
        if time < startTime(s) { return .first }
        if time > endTime(s) { return .last }
        return nil
    }

    /// The shared time of a side's own display time. Not clamped to the end of the clip.
    func sharedTime(_ s: CompareSide, displayTime: TimeInterval) -> TimeInterval {
        startTime(s) + max(Self.finite(displayTime), 0)
    }

    private func clipDuration(_ s: CompareSide) -> TimeInterval {
        switch s {
        case .a: durationA
        case .b: durationB
        }
    }

    private static func finite(_ value: TimeInterval) -> TimeInterval {
        value.isFinite ? value : 0
    }
}
