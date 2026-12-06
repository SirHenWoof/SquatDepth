import Foundation
import Synchronization

/// Admits at most one live frame at a time into the (slow) pose detector, and no more often than
/// `minInterval`. Frames that are refused are DROPPED by the caller, never queued.
///
/// - `tryAcquire(now:)` succeeds only when no request is in flight AND `now - lastAcquire >= minInterval`
///   (or nothing was ever acquired). A refused call changes nothing.
/// - A clock that jumps BACKWARDS (now < last acquire, e.g. a capture restart) counts as elapsed, so the
///   guide can never get stuck.
/// - `release()` ends the in-flight request; calling it with nothing in flight is harmless.
/// - `minInterval` can change at runtime and applies from the next `tryAcquire`. Negative or non-finite values
///   are treated as 0 (single flight still applies).
public final class LiveFrameGate: Sendable {
    /// While previewing (not recording): 8 detections per second at most.
    public static let previewInterval: TimeInterval = 1.0 / 8
    /// While recording, leave headroom for the encoder: 4 per second.
    public static let recordingInterval: TimeInterval = 1.0 / 4
    /// Under thermal `.serious` (and `.critical`): 2 per second.
    public static let thermalSeriousInterval: TimeInterval = 1.0 / 2

    /// The interval for the current state: thermal `.serious`/`.critical` wins over recording/previewing.
    /// `.critical` uses the serious rate too: the capture controller is expected to react to `.critical`
    /// on its own (that state is about to throttle the whole device), so slowing detection further buys little.
    public static func interval(isRecording: Bool, thermalState: ProcessInfo.ThermalState) -> TimeInterval {
        switch thermalState {
        case .serious, .critical: return thermalSeriousInterval
        default: return isRecording ? recordingInterval : previewInterval
        }
    }

    private struct State {
        var inFlight = false
        /// Timestamp of the last SUCCESSFUL acquire; nil until the first.
        var lastAcquire: TimeInterval?
        var minInterval: TimeInterval
    }

    private let state: Mutex<State>

    public init(minInterval: TimeInterval = LiveFrameGate.previewInterval) {
        state = Mutex(State(minInterval: Self.sanitized(minInterval)))
    }

    /// Negative, NaN or infinite -> 0 (+infinity would otherwise freeze the guide forever).
    private static func sanitized(_ value: TimeInterval) -> TimeInterval {
        value.isFinite && value > 0 ? value : 0
    }

    public var minInterval: TimeInterval {
        get { state.withLock { $0.minInterval } }
        set {
            let value = Self.sanitized(newValue)
            state.withLock { $0.minInterval = value }
        }
    }

    /// A non-finite `now` is refused (and changes nothing): storing it would poison every later comparison.
    public func tryAcquire(now: TimeInterval) -> Bool {
        guard now.isFinite else { return false }
        return state.withLock { s in
            guard !s.inFlight else { return false }
            if let last = s.lastAcquire, now >= last, now - last < s.minInterval { return false }
            s.inFlight = true
            s.lastAcquire = now
            return true
        }
    }

    public func release() {
        state.withLock { $0.inFlight = false }
    }
}
