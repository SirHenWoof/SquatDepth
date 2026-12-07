import Foundation
import Observation

/// One Photos export: starts `loadTransferable(type:completionHandler:)` (or a fake) and hands back its `Progress`.
///
/// Contract (T1.3): `startLoading` returns immediately; `completion` is called AT MOST once, from any thread, with
/// the staged file (already inside the import workspace) or an error. Cancelling the returned `Progress` asks the
/// system to stop; the completion may still arrive afterwards (with a staged file or an error).
protocol PhotoLoading: Sendable {
    func startLoading(completion: @escaping @Sendable (Result<URL, Error>) -> Void) -> Progress
}

/// Drives a Photos export with progress and a real cancel.
///
/// Contract (T1.3), tests in PhotoLoadModelTests:
/// - `start(_:)`: `isLoading` true, `failure` nil, `fraction` nil until the progress is determinate
///   (`totalUnitCount > 0`), then follows `progress.fractionCompleted` (0...1). A load already in flight is
///   cancelled first and its late completion discarded.
/// - success: `onLoaded(url)` once, `isLoading` false, `fraction` nil.
/// - failure: `failure = importFailure(for: error)` (nil for a cancellation), `isLoading` false, no `onLoaded`.
/// - `cancel()`: calls `progress.cancel()`, `isLoading` false at once, no failure; a late completion is discarded
///   and a staged file it delivers is removed with `store.discard`.
/// - `onLoadingChange(true)` when a load starts and `(false)` on every exit path, exactly once per load.
@MainActor @Observable
final class PhotoLoadModel {
    private(set) var isLoading = false
    /// 0...1 when the system reports a determinate progress, else nil.
    private(set) var fraction: Double?
    private(set) var failure: AnalysisFailure?

    @ObservationIgnored private let store: any VideoStore
    @ObservationIgnored private let onLoaded: (URL) -> Void
    @ObservationIgnored private let onLoadingChange: (Bool) -> Void

    init(
        store: any VideoStore,
        onLoaded: @escaping (URL) -> Void,
        onLoadingChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.store = store
        self.onLoaded = onLoaded
        self.onLoadingChange = onLoadingChange
    }

    func start(_ loader: any PhotoLoading) {
        // TODO(engineer): implement per the contract above.
    }

    func cancel() {
        // TODO(engineer): implement per the contract above.
    }

    func clearFailure() {
        // TODO(engineer): implement (ImportView shows `failure` under the intro).
        failure = nil
    }
}
