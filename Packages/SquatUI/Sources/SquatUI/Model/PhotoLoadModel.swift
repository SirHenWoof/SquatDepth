import Foundation
import Observation
import PhotosUI
import SwiftUI

/// One Photos export: starts `loadTransferable(type:completionHandler:)` (or a fake) and hands back its `Progress`.
///
/// Contract (T1.3): `startLoading` returns immediately; `completion` is called AT MOST once, from any thread, with
/// the staged file (already inside the import workspace) or an error. Cancelling the returned `Progress` asks the
/// system to stop; the completion may still arrive afterwards (with a staged file or an error).
protocol PhotoLoading: Sendable {
    func startLoading(completion: @escaping @Sendable (Result<URL, Error>) -> Void) -> Progress
}

/// The real loader: `PhotosPickerItem.loadTransferable(type:completionHandler:)` into `VideoFileTransferable`,
/// which stages the file into the import workspace. A nil value (the item had no video) becomes an error, which
/// `importFailure(for:)` shows as "couldn't import".
struct PhotosPickerLoader: PhotoLoading {
    let item: PhotosPickerItem

    private struct NoVideo: Error {}

    func startLoading(completion: @escaping @Sendable (Result<URL, Error>) -> Void) -> Progress {
        item.loadTransferable(type: VideoFileTransferable.self) { result in
            switch result {
            case .success(let value?): completion(.success(value.url))
            case .success(nil): completion(.failure(NoVideo()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }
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
    /// The load in flight (nil when idle).
    @ObservationIgnored private var current: Load?

    /// One load: its progress, the KVO observations and a thread-safe "superseded" flag that the completion
    /// (any thread) reads to discard a late result without waiting for the main actor.
    private final class Load {
        let ticket: Ticket
        let progress: Progress
        var observations: [NSKeyValueObservation] = []
        init(progress: Progress, ticket: Ticket) { self.progress = progress; self.ticket = ticket }
        func end() {
            ticket.retire()
            observations.forEach { $0.invalidate() }
            observations = []
        }
    }

    private final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var _retired = false
        var isRetired: Bool { lock.withLock { _retired } }
        func retire() { lock.withLock { _retired = true } }
    }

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
        cancel()
        failure = nil
        fraction = nil
        isLoading = true
        onLoadingChange(true)

        // The ticket exists before the loader starts, so a completion that arrives synchronously or after a
        // cancel is judged correctly.
        let ticket = Ticket()
        let store = store
        let progress = loader.startLoading { [weak self] result in
            if ticket.isRetired {
                Self.discardLate(result, store: store)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    Self.discardLate(result, store: store)
                    return
                }
                self.finish(result, ticket: ticket)
            }
        }
        let load = Load(progress: progress, ticket: ticket)
        current = load
        load.observations = Self.observe(progress) { [weak self] value in
            self?.progressChanged(value, ticket: ticket)
        }
        progressChanged(Self.fraction(of: progress), ticket: ticket)
    }

    func cancel() {
        guard let load = current else { return }
        current = nil
        load.end()
        load.progress.cancel()
        isLoading = false
        fraction = nil
        onLoadingChange(false)
    }

    func clearFailure() {
        failure = nil
    }

    // MARK: - Private

    private func finish(_ result: Result<URL, Error>, ticket: Ticket) {
        guard let load = current, load.ticket === ticket, !ticket.isRetired else {
            Self.discardLate(result, store: store)
            return
        }
        current = nil
        load.end()
        isLoading = false
        fraction = nil
        switch result {
        case .success(let url):
            onLoadingChange(false)
            onLoaded(url)
        case .failure(let error):
            failure = importFailure(for: error)
            onLoadingChange(false)
        }
    }

    private func progressChanged(_ value: Double?, ticket: Ticket) {
        guard let load = current, load.ticket === ticket, !ticket.isRetired else { return }
        if fraction != value { fraction = value }
    }

    /// A result nobody wants any more: remove the file it staged (errors need no cleanup).
    nonisolated private static func discardLate(_ result: Result<URL, Error>, store: any VideoStore) {
        if case .success(let url) = result { store.discard(url) }
    }

    nonisolated private static func fraction(of progress: Progress) -> Double? {
        guard progress.totalUnitCount > 0 else { return nil }
        return min(max(progress.fractionCompleted, 0), 1)
    }

    /// KVO on the progress. Updates arriving on the main thread apply at once (so a test or the system
    /// changing the progress on main sees the new value immediately); others hop to the main actor.
    nonisolated private static func observe(
        _ progress: Progress, onChange: @escaping @MainActor (Double?) -> Void
    ) -> [NSKeyValueObservation] {
        let deliver: @Sendable (Progress) -> Void = { progress in
            let value = fraction(of: progress)
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange(value) }
            } else {
                Task { @MainActor in onChange(value) }
            }
        }
        return [
            progress.observe(\.fractionCompleted) { progress, _ in deliver(progress) },
            progress.observe(\.totalUnitCount) { progress, _ in deliver(progress) },
        ]
    }
}
