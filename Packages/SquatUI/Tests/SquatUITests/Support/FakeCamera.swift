import Foundation
import SquatCore
import Testing
@testable import SquatUI

/// `CameraCapturing` fake: records every command in order; tests push events/observations through the streams
/// (or call `RecordingModel.handle` directly). `isSessionRunning` is settable (default true).
final class FakeCamera: CameraCapturing, @unchecked Sendable {
    enum Call: Equatable {
        case configure(CameraPosition)
        case startPreview
        case stopPreview
        case startRecording(URL)
        case stopRecording
        case cancelRecording(URL)
    }

    let events: AsyncStream<CameraEvent>
    let observations: AsyncStream<FramingObservation>
    private let eventContinuation: AsyncStream<CameraEvent>.Continuation
    private let observationContinuation: AsyncStream<FramingObservation>.Continuation

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _running = true

    init() {
        (events, eventContinuation) = AsyncStream.makeStream(of: CameraEvent.self)
        (observations, observationContinuation) = AsyncStream.makeStream(of: FramingObservation.self)
    }

    var calls: [Call] { lock.withLock { _calls } }
    var isSessionRunning: Bool {
        get { lock.withLock { _running } }
        set { lock.withLock { _running = newValue } }
    }

    func count(_ call: Call) -> Int { calls.filter { $0 == call }.count }
    var startRecordingURLs: [URL] { calls.compactMap { if case .startRecording(let u) = $0 { u } else { nil } } }
    var cancelledURLs: [URL] { calls.compactMap { if case .cancelRecording(let u) = $0 { u } else { nil } } }
    var stopRecordingCount: Int { count(.stopRecording) }

    func clearCalls() { lock.withLock { _calls = [] } }

    /// Pushes an event through `events` (asynchronous delivery).
    func send(_ event: CameraEvent) { eventContinuation.yield(event) }
    /// Pushes an observation through `observations` (asynchronous delivery).
    func send(_ observation: FramingObservation) { observationContinuation.yield(observation) }

    private func record(_ call: Call) { lock.withLock { _calls.append(call) } }
    func configure(position: CameraPosition) { record(.configure(position)) }
    func startPreview() { record(.startPreview) }
    func stopPreview() { record(.stopPreview) }
    func startRecording(to url: URL) { record(.startRecording(url)) }
    func stopRecording() { record(.stopRecording) }
    func cancelRecording(at url: URL) { record(.cancelRecording(url)) }

    // MARK: Guide (kept apart from `calls`, so session-command assertions are unaffected)

    struct GuideSetting: Equatable, CustomStringConvertible {
        var interval: TimeInterval
        var isActive: Bool
        var description: String { "(\(interval), \(isActive))" }
    }
    private var _guideCalls: [GuideSetting] = []
    /// Every `setGuide(interval:isActive:)`, in order.
    var guideCalls: [GuideSetting] { lock.withLock { _guideCalls } }
    func clearGuideCalls() { lock.withLock { _guideCalls = [] } }
    func setGuide(interval: TimeInterval, isActive: Bool) {
        lock.withLock { _guideCalls.append(GuideSetting(interval: interval, isActive: isActive)) }
    }
}

/// `CameraAuthorizing` fake. `requestAccess` counts calls, answers `grant`, and moves `status` like AVFoundation.
/// With `hold: true` the prompt stays up until `release()`.
final class FakeAuthorizer: CameraAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _status: CameraAuthorizationStatus
    private var _requests = 0
    private let grant: Bool
    private let hold: Bool
    private var released = false
    private var gate: CheckedContinuation<Void, Never>?
    private var startWaiters: [OneShot] = []

    init(status: CameraAuthorizationStatus = .authorized, grant: Bool = true, hold: Bool = false) {
        _status = status
        self.grant = grant
        self.hold = hold
    }

    var requests: Int { lock.withLock { _requests } }
    func status() -> CameraAuthorizationStatus { lock.withLock { _status } }
    func requestAccess() async -> Bool {
        let waiters: [OneShot] = lock.withLock {
            _requests += 1
            defer { startWaiters = [] }
            return startWaiters
        }
        waiters.forEach { $0.fire(true) }
        if hold {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released { lock.unlock(); c.resume() } else { gate = c; lock.unlock() }
            }
        }
        return lock.withLock {
            if _status == .notDetermined { _status = grant ? .authorized : .denied }
            return grant
        }
    }

    /// Suspends until `requestAccess` has been entered.
    func waitForRequest() async {
        await awaitSignal("permission request") { shot in
            let already = lock.withLock { () -> Bool in
                if _requests > 0 { return true }
                startWaiters.append(shot); return false
            }
            if already { shot.fire(true) }
        }
    }

    /// Answers a held prompt.
    func release() {
        let c: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            defer { gate = nil }
            return gate
        }
        c?.resume()
    }
}

/// `BackgroundTaskRunning` fake: tracks begin/end balance and lets tests fire the expiration handler.
@MainActor
final class FakeBackgroundTasks: BackgroundTaskRunning {
    private(set) var begun: [BackgroundTaskToken] = []
    private(set) var ended: [BackgroundTaskToken] = []
    /// `end` for a token that was already ended or never begun.
    private(set) var invalidEnds: [BackgroundTaskToken] = []
    private var handlers: [BackgroundTaskToken: @MainActor @Sendable () -> Void] = [:]
    private var next = 1

    func begin(expiration: @escaping @MainActor @Sendable () -> Void) -> BackgroundTaskToken {
        let token = BackgroundTaskToken(id: next)
        next += 1
        begun.append(token)
        handlers[token] = expiration
        return token
    }

    func end(_ token: BackgroundTaskToken) {
        guard begun.contains(token), !ended.contains(token) else { invalidEnds.append(token); return }
        ended.append(token)
        handlers[token] = nil
    }

    /// Tokens begun and not ended.
    var outstanding: [BackgroundTaskToken] { begun.filter { !ended.contains($0) } }
    /// Every begin matched by exactly one end, and no stray ends.
    var isBalanced: Bool { outstanding.isEmpty && invalidEnds.isEmpty }

    /// Fires the expiration handler of every outstanding task (as the system does before suspending).
    func expireAll() {
        for token in outstanding { handlers[token]?() }
    }
}

/// `StorageChecking` fake (default: plenty of space).
final class FakeStorage: StorageChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var _free: Int64
    init(freeBytes: Int64 = 50_000_000_000) { _free = freeBytes }
    var free: Int64 {
        get { lock.withLock { _free } }
        set { lock.withLock { _free = newValue } }
    }
    private var _reads = 0
    /// Number of `freeBytes()` calls so far.
    var reads: Int { lock.withLock { _reads } }
    func resetReads() { lock.withLock { _reads = 0 } }
    func freeBytes() -> Int64 { lock.withLock { _reads += 1; return _free } }
}

/// `RecordingClock` fake. `now` starts at 1000 (so absolute vs relative mix-ups show). `advance` moves `now` and
/// queues one tick on a single stream (the same instance for every `ticks()` call). Ticks queued before the model
/// iterates are kept (never lost); the model reads `now` when it handles them.
///
/// The stream is pull-based, so the fake knows when the consumer asks for the next tick, i.e. when the previous one
/// has been HANDLED. `waitUntilTicksHandled()` uses that to assert "nothing happened" after a tick deterministically.
final class FakeClock: RecordingClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: TimeInterval
    private var _subscriptions = 0
    private var stream: AsyncStream<Void>?
    /// Ticks queued but not yet pulled.
    private var pending = 0
    /// Ticks handed to the consumer.
    private var delivered = 0
    /// Times the consumer asked for a tick (one more than `delivered` once the last delivered tick was handled).
    private var pulls = 0
    private var cancelled = false
    private var waiter: CheckedContinuation<Bool, Never>?
    private var settleWaiters: [OneShot] = []

    init(now: TimeInterval = 1000) { _now = now }

    var now: TimeInterval { lock.withLock { _now } }
    var subscriptions: Int { lock.withLock { _subscriptions } }

    func ticks() -> AsyncStream<Void> {
        lock.withLock {
            _subscriptions += 1
            if let stream { return stream }
            let made = AsyncStream<Void>(unfolding: { [weak self] in
                guard let self else { return nil }
                return await self.pull() ? () : nil
            }, onCancel: { [weak self] in self?.cancel() })
            stream = made
            return made
        }
    }

    /// Moves time forward by `seconds` and ticks once.
    func advance(by seconds: TimeInterval) {
        enqueue { $0 += seconds }
    }

    /// Moves time to `time` (absolute) and ticks once.
    func advance(to time: TimeInterval) {
        enqueue { $0 = time }
    }

    /// Suspends until every tick queued so far has been handled (the consumer came back for the next one).
    func waitUntilTicksHandled(sourceLocation: SourceLocation = #_sourceLocation) async {
        await awaitSignal("ticks handled", sourceLocation: sourceLocation) { shot in
            let done = lock.withLock { () -> Bool in
                if pending == 0 && pulls > delivered { return true }
                settleWaiters.append(shot); return false
            }
            if done { shot.fire(true) }
        }
    }

    /// Moves `now`, then hands one tick to a parked consumer or queues it.
    private func enqueue(_ move: (inout TimeInterval) -> Void) {
        let w: CheckedContinuation<Bool, Never>? = lock.withLock {
            move(&_now)
            if let w = waiter {
                waiter = nil
                delivered += 1
                return w
            }
            pending += 1
            return nil
        }
        w?.resume(returning: true)
    }

    private enum PullStart { case cancelled, tick, wait }

    /// Synchronous part of a pull: counts it, wakes settle waiters once everything delivered was handled.
    private func beginPull() -> PullStart {
        let (start, shots): (PullStart, [OneShot]) = lock.withLock {
            pulls += 1
            if cancelled { return (.cancelled, []) }
            if pending > 0 {
                pending -= 1
                delivered += 1
                return (.tick, [])
            }
            defer { settleWaiters = [] }
            return (.wait, settleWaiters)
        }
        shots.forEach { $0.fire(true) }
        return start
    }

    /// Parks `c` until the next tick (or resumes it at once when one arrived / the stream was cancelled meanwhile).
    private func park(_ c: CheckedContinuation<Bool, Never>) {
        let resume: Bool? = lock.withLock {
            if cancelled { return false }
            if pending > 0 { pending -= 1; delivered += 1; return true }
            waiter = c
            return nil
        }
        if let resume { c.resume(returning: resume) }
    }

    private func pull() async -> Bool {
        switch beginPull() {
        case .cancelled: return false
        case .tick: return true
        case .wait:
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in park(c) }
            } onCancel: { self.cancel() }
        }
    }

    private func cancel() {
        let w: CheckedContinuation<Bool, Never>? = lock.withLock {
            cancelled = true
            defer { waiter = nil }
            return waiter
        }
        w?.resume(returning: false)
    }
}
