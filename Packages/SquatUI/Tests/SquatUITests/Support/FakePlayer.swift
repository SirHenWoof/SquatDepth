import CoreMedia
import Foundation
import Observation
import Testing
@testable import SquatUI

/// Ordered log shared by several fakes (player + importer) so cross-object call order can be asserted.
final class OrderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [String] = []
    var entries: [String] { lock.withLock { _entries } }
    func append(_ entry: String) { lock.withLock { _entries.append(entry) } }
    func index(of entry: String) -> Int? { entries.firstIndex(of: entry) }
}

/// `PlayerControlling` fake: records every call (with the exact CMTime value/timescale of seeks) and keeps a
/// settable `now`; a seek moves `now` to its target, like a completed zero-tolerance seek. Optionally mirrors
/// each call into a shared `OrderRecorder` as "player.<call>".
@MainActor
final class FakePlayer: PlayerControlling {
    enum Call: Equatable, CustomStringConvertible {
        case load(URL)
        /// `load(url:segments:startingAt:)` (T2/T3): the segments and the start time's raw fields. An EMPTY
        /// segment list means "the plain, untrimmed file".
        case loadSegments(url: URL, segments: [Range<TimeInterval>], value: Int64, timescale: Int32)
        case tearDown
        case play
        case pause
        case setMuted(Bool)
        /// `play(atHostTime:)` with the host time's raw fields.
        case playAtHostTime(value: Int64, timescale: Int32)
        /// Raw CMTime fields so equality is exact (CMTime's own == compares times, 1/2 == 2/4).
        case seek(value: Int64, timescale: Int32, beforeValue: Int64, afterValue: Int64)

        var description: String {
            switch self {
            case .load(let url): "load(\(url.lastPathComponent))"
            case let .loadSegments(url, segments, v, s): "loadSegments(\(url.lastPathComponent), \(segments.count) segments, at \(v)/\(s))"
            case .tearDown: "tearDown"
            case .play: "play"
            case .pause: "pause"
            case .setMuted(let muted): "setMuted(\(muted))"
            case let .playAtHostTime(v, s): "playAtHostTime(\(v)/\(s))"
            case let .seek(v, s, b, a): "seek(\(v)/\(s), before \(b), after \(a))"
            }
        }
    }

    private(set) var calls: [Call] = []
    var now: CMTime = .zero
    let recorder: OrderRecorder?

    init(recorder: OrderRecorder? = nil) { self.recorder = recorder }

    var loads: [URL] { calls.compactMap { if case .load(let u) = $0 { u } else { nil } } }
    /// Every `load(url:segments:startingAt:)` call: (url, segments, start time in seconds).
    var segmentLoads: [(url: URL, segments: [Range<TimeInterval>], start: TimeInterval)] {
        calls.compactMap {
            if case let .loadSegments(url, segments, v, s) = $0 { (url, segments, Double(v) / Double(s)) } else { nil }
        }
    }
    var seeks: [Call] { calls.filter { if case .seek = $0 { true } else { false } } }

    private func record(_ call: Call) {
        calls.append(call)
        recorder?.append("player.\(Self.tag(call))")
    }

    /// Short recorder tag ("load", "tearDown", "play", "pause", "seek").
    static func tag(_ call: Call) -> String {
        switch call {
        case .load: "load"
        case .loadSegments: "loadSegments"
        case .tearDown: "tearDown"
        case .play: "play"
        case .pause: "pause"
        case .setMuted: "setMuted"
        case .playAtHostTime: "playAtHostTime"
        case .seek: "seek"
        }
    }

    func load(url: URL) { record(.load(url)) }
    func load(url: URL, segments: [Range<TimeInterval>], startingAt time: CMTime) {
        record(.loadSegments(url: url, segments: segments, value: time.value, timescale: time.timescale))
        now = time
    }
    func tearDown() { record(.tearDown) }
    /// When true, `play()`, `play(atHostTime:)` and `pause()` report the new status through the playback state
    /// handler BEFORE returning, as `AVPlayerAdapter`'s KVO does on the main thread.
    var echoesSynchronously = false
    private func echo(_ isPlaying: Bool) { if echoesSynchronously { playbackStateHandler?(isPlaying) } }

    func play() { record(.play); echo(true) }
    func pause() { record(.pause); echo(false) }
    func setMuted(_ muted: Bool) { record(.setMuted(muted)) }
    func play(atHostTime hostTime: CMTime) {
        record(.playAtHostTime(value: hostTime.value, timescale: hostTime.timescale))
        echo(true)
    }
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        // A non-zero tolerance with a non-unit timescale still shows up as a non-zero value here.
        record(.seek(value: time.value, timescale: time.timescale, beforeValue: toleranceBefore.value, afterValue: toleranceAfter.value))
        now = time
    }
    func currentTime() -> CMTime { now }

    /// The handler `PlaybackModel` registered (not recorded in `calls`, so call-order assertions are unchanged).
    private(set) var endHandler: (@MainActor () -> Void)?
    func setPlaybackEndHandler(_ handler: @escaping @MainActor () -> Void) { endHandler = handler }
    /// Simulates the item playing to its end: fires the registered handler (if any).
    func finishPlaying() { endHandler?() }

    /// The `.seek` call the contract requires for `time` (zero tolerance both sides).
    static func zeroToleranceSeek(_ time: CMTime) -> Call {
        .seek(value: time.value, timescale: time.timescale, beforeValue: 0, afterValue: 0)
    }

    // MARK: Periodic time handler (not recorded in `calls`)

    private(set) var periodicHandler: (@MainActor (CMTime) -> Void)?
    private(set) var periodicInterval: TimeInterval?
    func setPeriodicTimeHandler(interval: TimeInterval, _ handler: @escaping @MainActor (CMTime) -> Void) {
        periodicInterval = interval
        periodicHandler = handler
    }
    /// Simulates a periodic time observer tick at `time` (does not move `now`).
    func firePeriodic(_ time: CMTime) { periodicHandler?(time) }

    // MARK: Playback state handler (not recorded in `calls`)

    private(set) var playbackStateHandler: (@MainActor (Bool) -> Void)?
    func setPlaybackStateHandler(_ handler: @escaping @MainActor (_ isPlaying: Bool) -> Void) { playbackStateHandler = handler }
    /// Simulates the player changing its own status (e.g. an interruption pausing it).
    func reportPlaybackState(isPlaying: Bool) { playbackStateHandler?(isPlaying) }

    // MARK: Item failure handler (not recorded in `calls`)

    private(set) var itemFailureHandler: (@MainActor () -> Void)?
    func setItemFailureHandler(_ handler: @escaping @MainActor () -> Void) { itemFailureHandler = handler }
    /// Simulates the current item failing (e.g. a damaged file), as the real adapter does: it first reports
    /// "paused" through the playback state handler, then fires the failure handler. `reportingPause: false`
    /// fires only the failure handler (the model must not depend on the pause report). Does not move `now`.
    func reportItemFailed(reportingPause: Bool = true) {
        if reportingPause { playbackStateHandler?(false) }
        itemFailureHandler?()
    }

    // MARK: Scripted itemDuration() (not recorded in `calls`)

    /// Result of `itemDuration()` call i (0-based); `durationFallback` otherwise. Default nil (as before).
    var durations: [Int: TimeInterval?] = [:]
    var durationFallback: TimeInterval? = nil
    private(set) var durationCallCount = 0
    private var durationGates: Set<Int> = []
    private var durationGateWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var durationStartWaiters: [(count: Int, shot: OneShot)] = []
    private var durationReturnWaiters: [(index: Int, shot: OneShot)] = []
    private var durationReturned: Set<Int> = []

    /// `itemDuration()` call `index` suspends until `openDuration(call:)`. Tests must open every gate.
    func gateDuration(call index: Int) { durationGates.insert(index) }
    func openDuration(call index: Int) {
        durationGates.remove(index)
        durationGateWaiters.removeValue(forKey: index)?.resume()
    }

    func itemDuration() async -> TimeInterval? {
        let index = durationCallCount
        durationCallCount += 1
        let ready = durationStartWaiters.filter { $0.count <= durationCallCount }
        durationStartWaiters.removeAll { $0.count <= durationCallCount }
        ready.forEach { $0.shot.fire(true) }
        if durationGates.contains(index) {
            await withCheckedContinuation { durationGateWaiters[index] = $0 }
        }
        let result = durations[index] ?? durationFallback
        durationReturned.insert(index)
        let done = durationReturnWaiters.filter { $0.index == index }
        durationReturnWaiters.removeAll { $0.index == index }
        done.forEach { $0.shot.fire(true) }  // the caller's continuation runs before the waiter is resumed
        return result
    }

    /// Suspends until at least `count` `itemDuration()` calls have started.
    func waitForDurationCalls(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        let shot = OneShot()
        if durationCallCount >= count { shot.fire(true) } else { durationStartWaiters.append((count, shot)) }
        await awaitShot(shot, "itemDuration() call #\(count)", sourceLocation: sourceLocation)
    }

    /// Suspends until `itemDuration()` call `index` has returned to its caller.
    func waitForDurationReturn(call index: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        let shot = OneShot()
        if durationReturned.contains(index) { shot.fire(true) } else { durationReturnWaiters.append((index, shot)) }
        await awaitShot(shot, "itemDuration() call \(index) to return", sourceLocation: sourceLocation)
    }
}

/// Like `BuildProbe`, but every gated call also watches for cancellation of the task it runs in: it polls
/// `Task.isCancelled` while blocked (bounded at 5 s), records when it sees it, and then returns `.cancelled`
/// (as the real builder must). `open(call:)` releases it with its scripted result as usual.
final class CancellationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [AnalysisSession] = []
    private var _sawCancellation: [Int: Bool] = [:]
    private var results: [Int: OverlayBuildResult]
    private let fallback: OverlayBuildResult
    private var gates: [Int: DispatchSemaphore] = [:]
    private var startWaiters: [(count: Int, shot: OneShot)] = []
    private var cancelWaiters: [(index: Int, shot: OneShot)] = []

    init(_ fallback: OverlayBuildResult, results: [Int: OverlayBuildResult] = [:]) {
        self.fallback = fallback
        self.results = results
    }

    var callCount: Int { lock.withLock { _sessions.count } }
    /// Whether call `index` observed `Task.isCancelled == true` (nil = not started / no gate).
    func sawCancellation(call index: Int) -> Bool? { lock.withLock { _sawCancellation[index] } }

    func gate(call index: Int) { lock.withLock { gates[index] = DispatchSemaphore(value: 0) } }
    func open(call index: Int) { lock.withLock { gates[index] }?.signal() }

    var closure: @Sendable (AnalysisSession) -> OverlayBuildResult { { [self] in build($0) } }

    private func build(_ session: AnalysisSession) -> OverlayBuildResult {
        let (index, gate, ready): (Int, DispatchSemaphore?, [OneShot]) = lock.withLock {
            _sessions.append(session)
            let i = _sessions.count - 1
            let ready = startWaiters.filter { $0.count <= _sessions.count }.map(\.shot)
            startWaiters.removeAll { $0.count <= _sessions.count }
            return (i, gates[i], ready)
        }
        ready.forEach { $0.fire(true) }
        guard let gate else { return lock.withLock { results[index] ?? fallback } }
        lock.withLock { _sawCancellation[index] = false }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if gate.wait(timeout: .now() + .milliseconds(5)) == .success { break }
            if Task.isCancelled {
                let shots: [OneShot] = lock.withLock {
                    _sawCancellation[index] = true
                    let s = cancelWaiters.filter { $0.index == index }.map(\.shot)
                    cancelWaiters.removeAll { $0.index == index }
                    return s
                }
                shots.forEach { $0.fire(true) }
                return .cancelled
            }
        }
        return lock.withLock { results[index] ?? fallback }
    }

    func waitForBuilds(_ count: Int) async {
        await awaitSignal("build #\(count) to start") { shot in
            let already = lock.withLock { () -> Bool in
                if _sessions.count >= count { return true }
                startWaiters.append((count, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }

    /// Suspends until gated call `index` observes cancellation; records an Issue after `timeout`.
    @discardableResult
    func waitForCancellation(
        call index: Int, timeout: Duration = .seconds(2), sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        await awaitSignal("build \(index) to observe Task.isCancelled", timeout: timeout, sourceLocation: sourceLocation) { shot in
            let already = lock.withLock { () -> Bool in
                if _sawCancellation[index] == true { return true }
                cancelWaiters.append((index, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }
}

/// Suspends until `read(model)` satisfies `predicate` (Observation-driven, watchdog only on failure).
@MainActor
@discardableResult
func waitForPlaybackValue<T>(
    _ model: PlaybackModel, _ what: String, timeout: Duration = .seconds(5),
    sourceLocation: SourceLocation = #_sourceLocation,
    read: @escaping (PlaybackModel) -> T, until predicate: (T) -> Bool
) async -> Bool {
    while !predicate(read(model)) {
        let shot = OneShot()
        withObservationTracking { _ = read(model) } onChange: { shot.fire(true) }
        if predicate(read(model)) { return true }
        let ok = await awaitShot(shot, "playback: \(what)", timeout: timeout, sourceLocation: sourceLocation)
        if !ok { return false }
    }
    return true
}

/// Wraps `FakeImporter` (unchanged) and logs "importer.discard:<file name>" into the shared recorder BEFORE
/// forwarding, so the order of player teardown vs. file deletion is observable.
final class OrderRecordingImporter: VideoImporting, @unchecked Sendable {
    let inner: FakeImporter
    let recorder: OrderRecorder
    init(_ inner: FakeImporter = FakeImporter(), recorder: OrderRecorder) { self.inner = inner; self.recorder = recorder }

    func importVideo(from source: URL) async throws -> URL { try await inner.importVideo(from: source) }
    func discard(_ clip: URL) {
        recorder.append("importer.discard:\(clip.lastPathComponent)")
        inner.discard(clip)
    }
    func sweepStaleImports() { inner.sweepStaleImports() }
    func makeRecordingDestination() throws -> URL { try inner.makeRecordingDestination() }
}

/// Scriptable build closure for `PlaybackModel`. Records, per call, the session and whether it ran on the
/// main thread. `results[i]` (or `fallback`) is returned by call i; `gate(call:)` makes call i block (bounded:
/// at most 5 s, so a wrong implementation fails instead of hanging) until `open(call:)`.
final class BuildProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [AnalysisSession] = []
    private var _onMainThread: [Bool] = []
    private var results: [Int: OverlayBuildResult]
    private let fallback: OverlayBuildResult
    private var gates: [Int: DispatchSemaphore] = [:]
    private var startWaiters: [(count: Int, shot: OneShot)] = []

    init(_ fallback: OverlayBuildResult, results: [Int: OverlayBuildResult] = [:]) {
        self.fallback = fallback
        self.results = results
    }

    var sessions: [AnalysisSession] { lock.withLock { _sessions } }
    var onMainThread: [Bool] { lock.withLock { _onMainThread } }
    var callCount: Int { lock.withLock { _sessions.count } }

    func gate(call index: Int) { lock.withLock { gates[index] = DispatchSemaphore(value: 0) } }
    func open(call index: Int) { lock.withLock { gates[index] }?.signal() }

    var closure: @Sendable (AnalysisSession) -> OverlayBuildResult { { [self] in build($0) } }

    private func build(_ session: AnalysisSession) -> OverlayBuildResult {
        let main = Thread.isMainThread
        let (index, gate, ready): (Int, DispatchSemaphore?, [OneShot]) = lock.withLock {
            _sessions.append(session)
            _onMainThread.append(main)
            let i = _sessions.count - 1
            let ready = startWaiters.filter { $0.count <= _sessions.count }.map(\.shot)
            startWaiters.removeAll { $0.count <= _sessions.count }
            return (i, gates[i], ready)
        }
        ready.forEach { $0.fire(true) }
        if let gate { _ = gate.wait(timeout: .now() + 5) }
        return lock.withLock { results[index] ?? fallback }
    }

    /// Suspends until at least `count` builds have started.
    func waitForBuilds(_ count: Int) async {
        await awaitSignal("build #\(count) to start") { shot in
            let already = lock.withLock { () -> Bool in
                if _sessions.count >= count { return true }
                startWaiters.append((count, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }
}

/// Suspends until `model.state` satisfies `predicate` (Observation-driven, watchdog only on failure).
@MainActor
@discardableResult
func waitForPlayback(
    _ model: PlaybackModel, _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
    until predicate: (PlaybackModel.State) -> Bool
) async -> Bool {
    while !predicate(model.state) {
        let shot = OneShot()
        withObservationTracking { _ = model.state } onChange: { shot.fire(true) }
        if predicate(model.state) { return true }
        let ok = await awaitShot(shot, "playback state: \(what)", sourceLocation: sourceLocation)
        if !ok { return false }
    }
    return true
}

extension PlaybackModel.State {
    var isReady: Bool { if case .ready = self { true } else { false } }
    /// The timeline when `.ready(non-nil)`.
    var timeline: OverlayTimeline? { if case .ready(let t) = self { t } else { nil } }
}

/// A real (empty) file standing in for the working copy; `PlaybackModel` only checks it exists.
func makeVideoFile(_ name: String = "clip.mov") throws -> URL {
    let url = try Fixtures.tempDirectory().appendingPathComponent(name)
    try Data().write(to: url)
    return url
}

func removeVideoFile(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
