import Foundation
import Testing
import SquatPipeline
@testable import SquatUI

/// `VideoAnalyzing` fake. Every call suspends until the test completes or fails it; progress is sent by
/// the test. No sleeps. Calls are addressed by index (0 = first).
///
/// `honorsCancellation == true` (default): a cancelled call throws `CancellationError` by itself, like the
/// real pipeline. `false`: the call ignores cancellation and stays pending until the test completes it,
/// which models a service that delivers a late result.
final class FakeAnalyzer: VideoAnalyzing, @unchecked Sendable {
    private final class Call: @unchecked Sendable {
        let url: URL
        let progress: AsyncStream<Double>.Continuation
        var continuation: CheckedContinuation<AnalysisSession, Error>?
        var pending: Result<AnalysisSession, Error>?
        var cancelled = false
        var cancelWaiters: [OneShot] = []
        init(url: URL, progress: AsyncStream<Double>.Continuation) { self.url = url; self.progress = progress }
    }

    private let lock = NSLock()
    private var calls: [Call] = []
    private var callWaiters: [(count: Int, shot: OneShot)] = []
    private var honors = true

    init(honorsCancellation: Bool = true) { honors = honorsCancellation }

    private func call(at index: Int) -> Call? {
        let c = lock.withLock { calls.indices.contains(index) ? calls[index] : nil }
        if c == nil { Issue.record("Analyzer call #\(index) never happened") }
        return c
    }

    var callCount: Int { lock.withLock { calls.count } }
    var urls: [URL] { lock.withLock { calls.map(\.url) } }

    func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
        let call = Call(url: url, progress: progress)
        let ready: [OneShot] = lock.withLock {
            calls.append(call)
            let ready = callWaiters.filter { $0.count <= calls.count }.map(\.shot)
            callWaiters.removeAll { $0.count <= calls.count }
            return ready
        }
        ready.forEach { $0.fire(true) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<AnalysisSession, Error>) in
                lock.lock()
                if let pending = call.pending {
                    lock.unlock(); c.resume(with: pending)
                } else if call.cancelled && honors {
                    lock.unlock(); c.resume(throwing: CancellationError())
                } else {
                    call.continuation = c; lock.unlock()
                }
            }
        } onCancel: {
            let (c, waiters): (CheckedContinuation<AnalysisSession, Error>?, [OneShot]) = lock.withLock {
                call.cancelled = true
                let c = honors ? call.continuation : nil
                if honors { call.continuation = nil }
                let w = call.cancelWaiters
                call.cancelWaiters = []
                return (c, w)
            }
            waiters.forEach { $0.fire(true) }
            c?.resume(throwing: CancellationError())
        }
    }

    // MARK: Test controls

    /// Suspends until at least `count` calls have started.
    func waitForCalls(_ count: Int = 1) async {
        await awaitSignal("analyzer call #\(count)") { shot in
            let already = lock.withLock { () -> Bool in
                if calls.count >= count { return true }
                callWaiters.append((count, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }

    /// Sends a progress value into call `index`'s stream.
    func send(_ value: Double, call index: Int = 0) {
        call(at: index)?.progress.yield(value)
    }

    /// Completes the call with a session (finishes its progress stream first, as the real analyzer does).
    func complete(_ session: AnalysisSession, call index: Int = 0) { finish(.success(session), call: index) }

    /// Fails the call.
    func fail(_ error: Error, call index: Int = 0) { finish(.failure(error), call: index) }

    private func finish(_ result: Result<AnalysisSession, Error>, call index: Int) {
        guard let call = call(at: index) else { return }
        let c: CheckedContinuation<AnalysisSession, Error>? = lock.withLock {
            let c = call.continuation
            call.continuation = nil
            if c == nil { call.pending = result }
            return c
        }
        call.progress.finish()
        c?.resume(with: result)
    }

    /// Suspends until call `index` has observed task cancellation.
    func waitForCancellation(call index: Int = 0) async {
        guard let target = call(at: index) else { return }
        await awaitSignal("cancellation of analyzer call #\(index)") { shot in
            let already = lock.withLock { () -> Bool in
                let call = target
                if call.cancelled { return true }
                call.cancelWaiters.append(shot); return false
            }
            if already { shot.fire(true) }
        }
    }
}
