import Foundation

/// Stub (tests first).
///
/// Wraps another analyzer so that at most one inner run is in flight across all callers, in FIFO order.
/// - Cancelling a WAITING caller throws `CancellationError` promptly, finishes its progress stream and never calls
///   the inner analyzer.
/// - Cancelling the RUNNING caller frees the slot only after the inner call has returned. An inner error passes
///   through unchanged and frees the slot.
final class SerialVideoAnalyzer: VideoAnalyzing {
    private struct NotImplemented: Error {}

    init(_ inner: any VideoAnalyzing) {}

    func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
        progress.finish()
        throw NotImplemented()
    }

    /// An adapter sharing this analyzer's queue. It calls `onChange(true)` only when a call must queue (its place
    /// in the queue is taken by then), and `onChange(false)` when that call gets the slot, or is cancelled or fails
    /// while waiting; the two are delivered in that order.
    func reportingWaiting(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) -> any VideoAnalyzing {
        self
    }
}
