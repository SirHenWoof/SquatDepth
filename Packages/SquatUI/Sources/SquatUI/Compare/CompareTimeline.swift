import Foundation

/// The side is before its first frame's moment (`first`) or past its last (`last`).
enum CompareHold: Sendable, Equatable {
    case first, last
}

/// The shared clock of two clips. `lead = max(anchorA, anchorB)`; each side starts at `lead - anchor`;
/// `duration` is the later of the two ends. Anchors are not clamped to the clip. nil, NaN or negative durations
/// count as 0; non-finite anchors and times count as 0. No result is ever negative or NaN (a negative display
/// time counts as 0).
struct CompareTimeline: Sendable, Equatable {
    /// Stub (tests first).
    init(durationA: TimeInterval?, durationB: TimeInterval?, anchorA: TimeInterval, anchorB: TimeInterval) {}

    var duration: TimeInterval { -1 }

    /// Shared time of the side's first frame.
    func startTime(_ s: CompareSide) -> TimeInterval { -1 }

    /// Shared time of the side's last frame.
    func endTime(_ s: CompareSide) -> TimeInterval { -1 }

    /// The side's own display time at a shared time, clamped to the clip.
    func displayTime(_ s: CompareSide, at shared: TimeInterval) -> TimeInterval { -1 }

    /// nil from `startTime` through `endTime` inclusive.
    func hold(_ s: CompareSide, at shared: TimeInterval) -> CompareHold? { nil }

    func sharedTime(_ s: CompareSide, displayTime: TimeInterval) -> TimeInterval { -1 }
}
