import Foundation
import Observation
import Testing
@testable import SquatUI

/// T1.3: `PhotoLoadModel` behind `PhotoLoading`. Fakes never touch Photos; completion is driven by the test.
private final class FakeLoader: PhotoLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var completion: (@Sendable (Result<URL, Error>) -> Void)?
    private var started: [OneShot] = []
    let progress: Progress
    private var _cancelCount = 0
    /// Fires when `progress.cancellationHandler` runs. Foundation calls that handler asynchronously on a
    /// background queue, so tests await this instead of reading `cancelCount` right after `cancel()`.
    let cancelHandled = OneShot()

    init(total: Int64 = 100) {
        progress = Progress(totalUnitCount: total)
        progress.cancellationHandler = { [weak self] in
            guard let self else { return }
            lock.withLock { _cancelCount += 1 }
            cancelHandled.fire(true)
        }
    }
    var cancelCount: Int { lock.withLock { _cancelCount } }
    var startedCount: Int { lock.withLock { completion == nil ? 0 : 1 } }

    func startLoading(completion: @escaping @Sendable (Result<URL, Error>) -> Void) -> Progress {
        lock.withLock { self.completion = completion }
        return progress
    }
    func complete(_ result: Result<URL, Error>) {
        let c = lock.withLock { completion }
        c?(result)
    }
    /// Completes from a background thread, like the system does.
    func completeOffMain(_ result: Result<URL, Error>) {
        DispatchQueue.global().async { self.complete(result) }
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var _loaded: [URL] = []
    private var _changes: [Bool] = []
    private var waiters: [(Int, OneShot)] = []
    var loaded: [URL] { lock.withLock { _loaded } }
    var changes: [Bool] { lock.withLock { _changes } }
    func loaded(_ url: URL) { lock.withLock { _loaded.append(url) } }
    func change(_ v: Bool) {
        let fire: [OneShot] = lock.withLock {
            _changes.append(v)
            let ready = waiters.filter { _changes.count >= $0.0 }.map(\.1)
            waiters.removeAll { _changes.count >= $0.0 }
            return ready
        }
        fire.forEach { $0.fire(true) }
    }
    func shot(forChangeCount n: Int) -> OneShot {
        let s = OneShot()
        let already = lock.withLock { () -> Bool in
            if _changes.count >= n { return true }
            waiters.append((n, s)); return false
        }
        if already { s.fire(true) }
        return s
    }
}

@MainActor
private struct Rig {
    let events = Events()
    let store = FakeImporter()
    let model: PhotoLoadModel
    init() {
        let events = events
        model = PhotoLoadModel(store: store, onLoaded: { events.loaded($0) }, onLoadingChange: { events.change($0) })
    }
    /// Suspends until `onLoadingChange` has been called `n` times in total.
    func waitForChanges(_ n: Int, _ what: String) async -> Bool {
        await awaitShot(events.shot(forChangeCount: n), what)
    }
}

private let staged = URL(fileURLWithPath: "/fake/imports/photo-1/clip.mov")

@MainActor
@Suite("PhotoLoadModel", .timeLimit(.minutes(1)))
struct PhotoLoadModelTests {
    @Test func startEntersLoadingWithUnknownFraction() {
        let rig = Rig(), loader = FakeLoader(total: 0)
        rig.model.start(loader)
        #expect(rig.model.isLoading)
        #expect(rig.model.fraction == nil)
        #expect(rig.model.failure == nil)
        #expect(rig.events.changes == [true])
    }

    @Test func fractionFollowsProgressOnceDeterminate() async {
        let rig = Rig(), loader = FakeLoader(total: 100)
        rig.model.start(loader)
        loader.progress.completedUnitCount = 40
        let model = rig.model
        while model.fraction == nil {
            let shot = OneShot()
            withObservationTracking { _ = model.fraction } onChange: { shot.fire(true) }
            if model.fraction != nil { break }
            guard await awaitShot(shot, "fraction update") else { return }
        }
        #expect(model.fraction == 0.4)
    }

    @Test func successDeliversStagedFileOnceAndClearsBusy() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.success(staged))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.events.loaded == [staged])
        #expect(rig.events.changes == [true, false])
        #expect(!rig.model.isLoading)
        #expect(rig.model.fraction == nil)
        #expect(rig.model.failure == nil)
        #expect(rig.store.discarded.isEmpty)
    }

    @Test func specificFailureIsMappedAndBusyCleared() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.failure(VideoImportError.insufficientSpace))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.model.failure == .notEnoughSpace)
        #expect(rig.events.loaded.isEmpty)
        #expect(!rig.model.isLoading)
        #expect(rig.events.changes == [true, false])
    }

    @Test func unknownFailureMapsToCouldNotImport() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.failure(NSError(domain: "x", code: 1)))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.model.failure == .couldNotImport)
    }

    @Test func systemCancellationErrorShowsNothingAndClearsBusy() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.failure(CancellationError()))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.model.failure == nil)
        #expect(!rig.model.isLoading)
        #expect(rig.events.loaded.isEmpty)
    }

    @Test func cancelCallsProgressCancelAndClearsBusyAtOnce() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        rig.model.cancel()
        // Synchronous effects of cancel(): the progress is cancelled and busy is cleared before any suspension.
        #expect(loader.progress.isCancelled)
        #expect(!rig.model.isLoading)
        #expect(rig.model.fraction == nil)
        #expect(rig.model.failure == nil)
        #expect(rig.events.changes == [true, false])
        // Foundation runs cancellationHandler later on a background queue: wait for it (bounded), then check
        // it ran exactly once and nothing else changed meanwhile.
        #expect(await awaitShot(loader.cancelHandled, "progress cancellation handler"))
        #expect(loader.cancelCount == 1)
        #expect(!rig.model.isLoading)
        #expect(rig.events.changes == [true, false])
    }

    @Test func lateSuccessAfterCancelIsDiscardedAndStagedFileRemoved() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        rig.model.cancel()
        loader.completeOffMain(.success(staged))
        let discarded = await awaitSignal("staged file discarded") { shot in
            Task { @MainActor in
                while rig.store.discarded.isEmpty { await Task.yield() }
                shot.fire(true)
            }
        }
        #expect(discarded)
        #expect(rig.store.discarded == [staged])
        #expect(rig.events.loaded.isEmpty)
        #expect(rig.model.failure == nil)
        #expect(!rig.model.isLoading)
        #expect(rig.events.changes == [true, false], "busy reported cleared exactly once")
    }

    @Test func lateFailureAfterCancelShowsNothing() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        rig.model.cancel()
        loader.complete(.failure(NSError(domain: "x", code: 2)))
        await Task.yield()
        #expect(rig.model.failure == nil)
        #expect(rig.events.loaded.isEmpty)
        #expect(rig.store.discarded.isEmpty)
        #expect(rig.events.changes == [true, false])
    }

    @Test func cancelWhenIdleIsHarmless() {
        let rig = Rig()
        rig.model.cancel()
        #expect(!rig.model.isLoading)
        #expect(rig.events.changes.isEmpty)
    }

    @Test func secondStartCancelsFirstAndDiscardsItsLateResult() async {
        let rig = Rig(), first = FakeLoader(), second = FakeLoader()
        rig.model.start(first)
        rig.model.start(second)
        #expect(first.progress.isCancelled)
        #expect(!second.progress.isCancelled)
        #expect(rig.model.isLoading)
        let lateURL = URL(fileURLWithPath: "/fake/imports/photo-0/old.mov")
        first.complete(.success(lateURL))
        #expect(rig.events.loaded.isEmpty)
        #expect(rig.model.isLoading, "a stale completion must not end the new load")
        second.completeOffMain(.success(staged))
        #expect(await rig.waitForChanges(rig.events.changes.count + 1, "second load finished"))
        #expect(rig.events.loaded == [staged])
        #expect(rig.store.discarded == [lateURL])
        #expect(rig.events.changes.last == false)
        #expect(!rig.model.isLoading)
    }

    @Test func progressAfterFinishDoesNotResurrectFraction() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.success(staged))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        loader.progress.completedUnitCount = 70
        await Task.yield()
        #expect(rig.model.fraction == nil)
    }

    @Test func clearFailureResetsMessage() async {
        let rig = Rig(), loader = FakeLoader()
        rig.model.start(loader)
        loader.completeOffMain(.failure(NSError(domain: "x", code: 1)))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.model.failure != nil)
        rig.model.clearFailure()
        #expect(rig.model.failure == nil)
    }

    @Test func newStartClearsPreviousFailure() async {
        let rig = Rig(), a = FakeLoader(), b = FakeLoader()
        rig.model.start(a)
        a.completeOffMain(.failure(NSError(domain: "x", code: 1)))
        #expect(await rig.waitForChanges(2, "busy cleared"))
        #expect(rig.model.failure != nil)
        rig.model.start(b)
        #expect(rig.model.failure == nil)
        #expect(rig.model.isLoading)
    }
}
