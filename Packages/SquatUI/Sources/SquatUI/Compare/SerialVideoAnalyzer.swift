import Foundation
import Synchronization

/// Wraps another analyzer so that at most one inner run is in flight across all callers, in FIFO order.
/// - Cancelling a WAITING caller throws `CancellationError` promptly, finishes its progress stream and never calls
///   the inner analyzer.
/// - Cancelling the RUNNING caller frees the slot only after the inner call has returned. An inner error passes
///   through unchanged and frees the slot.
final class SerialVideoAnalyzer: VideoAnalyzing {
    private let inner: any VideoAnalyzing
    private let slot = SerialSlot()

    init(_ inner: any VideoAnalyzing) {
        self.inner = inner
    }

    func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
        try await run(videoAt: url, progress: progress, onWaiting: nil)
    }

    /// An adapter sharing this analyzer's queue. It calls `onChange(true)` only when a call must queue (its place
    /// in the queue is taken by then), and `onChange(false)` when that call gets the slot, or is cancelled or fails
    /// while waiting; the two are delivered in that order. Both are delivered before the inner run starts, and
    /// before the call returns, so no callback arrives late.
    func reportingWaiting(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) -> any VideoAnalyzing {
        WaitingReporter(serial: self, onChange: onChange)
    }

    private struct WaitingReporter: VideoAnalyzing {
        let serial: SerialVideoAnalyzer
        let onChange: @MainActor @Sendable (Bool) -> Void

        func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
            try await serial.run(videoAt: url, progress: progress, onWaiting: onChange)
        }
    }

    private func run(
        videoAt url: URL, progress: AsyncStream<Double>.Continuation,
        onWaiting: (@MainActor @Sendable (Bool) -> Void)?
    ) async throws -> AnalysisSession {
        // The inner analyzer finishes `progress` itself; this covers the calls that never reach it.
        defer { progress.finish() }
        let ticket = slot.enter()
        if ticket.mustWait {
            await onWaiting?(true)
            do {
                try await slot.waitForTurn(ticket)
            } catch {
                await onWaiting?(false)
                throw error
            }
            await onWaiting?(false)
        }
        // From here this call holds the slot, whatever happens next.
        defer { slot.leave(ticket) }
        // The cancel may have lost the race against the hand-over.
        try Task.checkCancellation()
        return try await inner.analyze(videoAt: url, progress: progress)
    }
}

/// One slot with a FIFO queue. The slot is handed straight to the next in line, so it is never free while anyone
/// waits. Every waiter is resumed exactly once: by the hand-over or by its own cancellation, whichever takes it out
/// of the queue first (both under the same lock).
private final class SerialSlot: Sendable {
    struct Ticket: Sendable {
        let id: Int
        let mustWait: Bool
    }

    private struct Waiter {
        let id: Int
        /// nil until the caller suspends (it takes its place first, then reports that it is waiting).
        var continuation: CheckedContinuation<Void, any Error>?
    }

    private struct State {
        var nextID = 0
        var holder: Int?
        var queue: [Waiter] = []
    }

    private let state = Mutex(State())

    /// Takes the slot, or a place at the end of the queue. A ticket that must wait needs `waitForTurn`; one that
    /// holds the slot needs `leave`.
    func enter() -> Ticket {
        state.withLock { s in
            let id = s.nextID
            s.nextID += 1
            guard s.holder != nil else {
                s.holder = id
                return Ticket(id: id, mustWait: false)
            }
            s.queue.append(Waiter(id: id))
            return Ticket(id: id, mustWait: true)
        }
    }

    /// Returns once the ticket holds the slot. Throws `CancellationError`, with the place given up, when the task is
    /// cancelled before that.
    func waitForTurn(_ ticket: Ticket) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let outcome: Result<Void, any Error>? = state.withLock { s in
                    if s.holder == ticket.id { return .success(()) }
                    // The cancellation handler already took it out of the queue.
                    guard let i = s.queue.firstIndex(where: { $0.id == ticket.id }) else {
                        return .failure(CancellationError())
                    }
                    s.queue[i].continuation = c
                    return nil
                }
                if let outcome { c.resume(with: outcome) }
            }
        } onCancel: {
            let c = state.withLock { s -> CheckedContinuation<Void, any Error>? in
                guard let i = s.queue.firstIndex(where: { $0.id == ticket.id }) else { return nil }
                return s.queue.remove(at: i).continuation
            }
            c?.resume(throwing: CancellationError())
        }
    }

    /// Hands the slot to the next in line, or frees it.
    func leave(_ ticket: Ticket) {
        let next = state.withLock { s -> CheckedContinuation<Void, any Error>? in
            guard s.holder == ticket.id else { return nil }
            guard !s.queue.isEmpty else {
                s.holder = nil
                return nil
            }
            let first = s.queue.removeFirst()
            s.holder = first.id
            return first.continuation
        }
        // Resumed outside the lock, so the woken task never contends with it.
        next?.resume()
    }
}
