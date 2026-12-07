import Foundation
import Synchronization

/// A closed/open gate the candidate source awaits before each Vision call (D1: the app closes it in the
/// background and opens it when active again). New gates start open.
///
/// TODO(engineer): stub only. Implement with `Mutex`; `waitUntilOpen()` returns immediately when open,
/// otherwise suspends until `open()` and throws `CancellationError` promptly if the task is cancelled
/// while suspended (resume every waiter exactly once).
public final class PauseGate: Sendable {
    public init(isOpen: Bool = true) {}  // TODO(engineer)
    public var isOpen: Bool { true }  // TODO(engineer)
    public func close() {}  // TODO(engineer)
    public func open() {}  // TODO(engineer)
    public func waitUntilOpen() async throws {}  // TODO(engineer)
}
