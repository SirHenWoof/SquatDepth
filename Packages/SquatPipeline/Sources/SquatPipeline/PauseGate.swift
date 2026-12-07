import Foundation
import Synchronization

/// A closed/open gate the candidate source awaits before each Vision call (D1: the app closes it in the
/// background and opens it when active again). New gates start open.
///
/// `waitUntilOpen()` returns immediately (one lock, no suspension) when open; otherwise it suspends until
/// `open()`, and throws `CancellationError` promptly if the waiting task is cancelled. Every waiter is
/// resumed exactly once: either by `open()` or by its own cancellation handler, whichever removes it from
/// the waiter table first (both run under the same lock). Cancelling a waiter never opens the gate.
public final class PauseGate: Sendable {
    private struct State {
        var isOpen: Bool
        var nextID = 0
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state: Mutex<State>

    public init(isOpen: Bool = true) {
        state = Mutex(State(isOpen: isOpen))
    }

    public var isOpen: Bool { state.withLock { $0.isOpen } }

    public func close() { state.withLock { $0.isOpen = false } }

    public func open() {
        let resumed = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            s.isOpen = true
            defer { s.waiters.removeAll() }
            return Array(s.waiters.values)
        }
        // Resume outside the lock so woken tasks never contend with it while we hold it.
        for c in resumed { c.resume() }
    }

    public func waitUntilOpen() async throws {
        // Fast path: an open gate costs one lock (the "no measurable delay" requirement).
        let id: Int? = state.withLock { s in
            if s.isOpen { return nil }
            defer { s.nextID += 1 }
            return s.nextID
        }
        guard let id else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                // Decide under the lock. If the cancellation handler already ran it found no waiter to
                // remove, but `Task.isCancelled` is already true here, so the waiter is never stored.
                let outcome: Result<Void, any Error>? = state.withLock { s in
                    if s.isOpen { return .success(()) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    s.waiters[id] = c
                    return nil
                }
                if let outcome { c.resume(with: outcome) }
            }
        } onCancel: {
            let c = state.withLock { $0.waiters.removeValue(forKey: id) }
            c?.resume(throwing: CancellationError())
        }
    }
}
