import Foundation
import Observation
import Testing
@testable import SquatUI

/// One-shot continuation box: first `fire` wins, later ones are ignored.
final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func fire(_ value: Bool) {
        lock.lock()
        if result != nil { lock.unlock(); return }
        result = value
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }

    func wait() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            lock.lock()
            if let result { lock.unlock(); c.resume(returning: result) } else { continuation = c; lock.unlock() }
        }
    }
}

/// Awaits a signal that `register` wires up (by calling `fire(true)`). A watchdog fires `false` after
/// `timeout` ONLY so that a missing/stubbed behaviour fails by assertion instead of hanging; on the
/// success path nothing depends on time.
@discardableResult
func awaitSignal(
    _ what: String, timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation,
    register: @Sendable (OneShot) -> Void
) async -> Bool {
    let shot = OneShot()
    register(shot)
    return await awaitShot(shot, what, timeout: timeout, sourceLocation: sourceLocation)
}

/// Waits on an already-registered shot with the failure-path watchdog.
@discardableResult
func awaitShot(
    _ shot: OneShot, _ what: String, timeout: Duration = .seconds(5),
    sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
    let watchdog = Task { try? await Task.sleep(for: timeout); shot.fire(false) }
    let ok = await shot.wait()
    watchdog.cancel()
    if !ok { Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation) }
    return ok
}

/// Suspends until `viewModel.phase` satisfies `predicate` (Observation-driven, no polling).
@MainActor
@discardableResult
func waitForPhase(
    _ viewModel: AnalysisViewModel, _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
    until predicate: (Phase) -> Bool
) async -> Bool {
    while !predicate(viewModel.phase) {
        let shot = OneShot()
        withObservationTracking { _ = viewModel.phase } onChange: { shot.fire(true) }
        let ok = await awaitShot(shot, "phase: \(what)", sourceLocation: sourceLocation)
        if !ok { return false }
    }
    return true
}

extension Phase {
    var progressValue: Double? { if case let .processing(p) = self { p } else { nil } }
    var session: AnalysisSession? { if case let .results(s) = self { s } else { nil } }
    /// The session only in `.results` (same as `session`; explicit for the person-choice tests).
    var resultsSession: AnalysisSession? { session }
    var isChoosingPerson: Bool { if case .choosingPerson = self { true } else { false } }
    /// `returnTo` of `.choosingPerson` (outer nil = not choosing; inner nil = reached from an ambiguous run).
    var choiceReturnTo: AnalysisSession?? { if case let .choosingPerson(_, r) = self { r } else { nil } }
    var failure: AnalysisFailure? { if case let .failed(f) = self { f } else { nil } }
}
