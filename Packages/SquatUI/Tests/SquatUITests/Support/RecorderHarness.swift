import Foundation
import Observation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// Builds a `RecordingModel` over fakes and walks it to the usual starting points. Every step is synchronous
/// except clock ticks and stream deliveries, which are awaited through Observation (no sleeps, no real time).
@MainActor
final class RecorderHarness {
    let camera = FakeCamera()
    let authorizer: FakeAuthorizer
    let importer = FakeImporter()
    let storage = FakeStorage()
    let background = FakeBackgroundTasks()
    let clock = FakeClock()
    let log = RecordedLog()
    let model: RecordingModel

    var limits: RecordingLimits { .standard }

    init(status: CameraAuthorizationStatus = .authorized, grant: Bool = true, holdPermission: Bool = false) {
        authorizer = FakeAuthorizer(status: status, grant: grant, hold: holdPermission)
        let log = log
        model = RecordingModel(
            camera: camera, authorizer: authorizer, store: importer, storage: storage,
            backgroundTasks: background, clock: clock, onRecorded: { url in log.urls.append(url) })
    }

    var recorded: [URL] { log.urls }
    var discarded: [URL] { importer.discarded }
    func rec(_ n: Int) -> URL { importer.recordingURL(n) }

    /// Moves the clock to `time` and waits until the model has HANDLED that tick (so "nothing happened" is a
    /// deterministic assertion).
    func tick(to time: TimeInterval, sourceLocation: SourceLocation = #_sourceLocation) async {
        clock.advance(to: time)
        await clock.waitUntilTicksHandled(sourceLocation: sourceLocation)
    }

    /// prepare() + `.configured` -> previewing.
    func previewing(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await model.prepare()
        try #require(model.phase == .configuring, "authorized: prepare() reaches configuring", sourceLocation: sourceLocation)
        model.handle(.configured)
        try #require(model.phase == .previewing, sourceLocation: sourceLocation)
    }

    /// One clock second per step until `.countdown(remaining: target)`.
    func tickDown(to target: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard case .countdown(let start) = model.phase else {
            Issue.record("not counting down: \(model.phase)", sourceLocation: sourceLocation)
            throw HarnessError.wrongPhase
        }
        var remaining = start
        while remaining > target {
            remaining -= 1
            let expected = remaining
            clock.advance(by: 1)
            let ok = await waitUntil("countdown(\(expected))", sourceLocation: sourceLocation) {
                self.model.phase == .countdown(remaining: expected)
            }
            try #require(ok, sourceLocation: sourceLocation)
        }
    }

    /// previewing -> Start -> countdown to 0 (the model has asked for writer #n).
    func atCountdownZero(sourceLocation: SourceLocation = #_sourceLocation) async throws -> URL {
        if model.phase != .previewing { try await previewing(sourceLocation: sourceLocation) }
        model.startCountdown()
        try await tickDown(to: 0, sourceLocation: sourceLocation)
        return try #require(camera.startRecordingURLs.last, "startRecording(to:) at countdown 0",
                            sourceLocation: sourceLocation)
    }

    /// ... -> recording into the returned URL (elapsed 0, start = `clock.now`).
    func recording(sourceLocation: SourceLocation = #_sourceLocation) async throws -> URL {
        let url = try await atCountdownZero(sourceLocation: sourceLocation)
        model.handle(.recordingStarted(url))
        try #require(model.phase == .recording(elapsed: 0, destination: url), sourceLocation: sourceLocation)
        return url
    }

    /// Recording, then interrupted by `interrupt`, then the writer finishes with `duration`.
    func interruptedClip(duration: TimeInterval = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws -> URL {
        let url = try await recording(sourceLocation: sourceLocation)
        model.handle(.interruptionBegan)
        model.handle(.writerFinished(url, duration: duration))
        return url
    }

    enum HarnessError: Error { case wrongPhase }
}

@MainActor
final class RecordedLog {
    var urls: [URL] = []
}

/// Suspends until `predicate` (reading @Observable state) holds. A watchdog fails the test instead of hanging when a
/// stubbed/missing behaviour never gets there; on the success path nothing depends on time.
@MainActor
@discardableResult
func waitUntil(
    _ what: String, timeout: Duration = .seconds(2), sourceLocation: SourceLocation = #_sourceLocation,
    _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
    while true {
        let shot = OneShot()
        let satisfied = withObservationTracking { predicate() } onChange: { shot.fire(true) }
        if satisfied { return true }
        guard await awaitShot(shot, what, timeout: timeout, sourceLocation: sourceLocation) else { return false }
    }
}

extension RecordingPhase {
    var recordingElapsed: TimeInterval? { if case .recording(let e, _) = self { e } else { nil } }
    var failure: RecordingFailure? { if case .failed(let f) = self { f } else { nil } }
}
