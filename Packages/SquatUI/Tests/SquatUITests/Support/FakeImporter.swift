import Foundation
import Testing
@testable import SquatUI

/// `VideoImporting` fake. By default returns `/fake/imports/clip-N.mov` immediately. With `hold = true`,
/// `importVideo` suspends until `release()` (or throws `CancellationError` if its task is cancelled).
/// `makeRecordingDestination` returns `/fake/imports/rec-N/recording.mov` (or throws `recordingDestinationError`).
final class FakeImporter: VideoImporting, @unchecked Sendable {
    private let lock = NSLock()
    private var _sources: [URL] = []
    private var _discarded: [URL] = []
    private var _sweeps = 0
    private var _hold: Bool
    private var _error: Error?
    private var _cancellationObserved = false
    private var gate: CheckedContinuation<Void, Error>?
    private var startWaiters: [OneShot] = []

    init(hold: Bool = false, error: Error? = nil) { _hold = hold; _error = error }

    var sources: [URL] { lock.withLock { _sources } }
    var discarded: [URL] { lock.withLock { _discarded } }
    var sweeps: Int { lock.withLock { _sweeps } }
    var cancellationObserved: Bool { lock.withLock { _cancellationObserved } }
    func copyURL(_ n: Int) -> URL { URL(fileURLWithPath: "/fake/imports/clip-\(n).mov") }

    func importVideo(from source: URL) async throws -> URL {
        let (n, hold, error, waiters): (Int, Bool, Error?, [OneShot]) = lock.withLock {
            _sources.append(source)
            let w = startWaiters
            startWaiters = []
            return (_sources.count, _hold, _error, w)
        }
        waiters.forEach { $0.fire(true) }
        if let error { throw error }
        if hold {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    lock.lock()
                    if _cancellationObserved { lock.unlock(); c.resume(throwing: CancellationError()) } else { gate = c; lock.unlock() }
                }
            } onCancel: {
                let c: CheckedContinuation<Void, Error>? = lock.withLock {
                    _cancellationObserved = true
                    defer { gate = nil }
                    return gate
                }
                c?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        return copyURL(n)
    }

    /// Suspends until `importVideo` has been entered at least once.
    func waitForImportStart() async {
        await awaitSignal("importer to start") { shot in
            let already = lock.withLock { () -> Bool in
                if !_sources.isEmpty { return true }
                startWaiters.append(shot); return false
            }
            if already { shot.fire(true) }
        }
    }

    /// Lets a held import finish.
    func release() {
        let c: CheckedContinuation<Void, Error>? = lock.withLock { defer { gate = nil }; return gate }
        c?.resume()
    }

    func discard(_ clip: URL) { lock.withLock { _discarded.append(clip) } }
    func sweepStaleImports() { lock.withLock { _sweeps += 1 } }

    // MARK: Recording destinations (M5 C7)

    private var _recordingDestinations: [URL] = []
    private var _recordingDestinationError: Error?

    /// Every URL handed out by `makeRecordingDestination`, in order.
    var recordingDestinations: [URL] { lock.withLock { _recordingDestinations } }
    /// When set, `makeRecordingDestination` throws it (and hands nothing out).
    var recordingDestinationError: Error? {
        get { lock.withLock { _recordingDestinationError } }
        set { lock.withLock { _recordingDestinationError = newValue } }
    }
    /// `/fake/imports/rec-N/recording.mov` (N from 1). Nothing is created on disk.
    func recordingURL(_ n: Int) -> URL { URL(fileURLWithPath: "/fake/imports/rec-\(n)/recording.mov") }

    func makeRecordingDestination() throws -> URL {
        try lock.withLock {
            if let error = _recordingDestinationError { throw error }
            let url = recordingURL(_recordingDestinations.count + 1)
            _recordingDestinations.append(url)
            return url
        }
    }
}
