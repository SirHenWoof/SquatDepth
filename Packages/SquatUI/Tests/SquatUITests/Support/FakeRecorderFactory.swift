import Foundation
import SquatCore
import Testing
@testable import SquatUI

/// M5 C13: a `RecorderPresenter.Factory` over fakes. Each `make` builds a fresh RecordingModel (new camera and clock)
/// that hands clips to the `onRecorded` it was given; recording destinations come from `store`.
@MainActor
final class FakeRecorderFactory {
    struct Built {
        let model: RecordingModel
        let camera: FakeCamera
        let clock: FakeClock
        let background: FakeBackgroundTasks
    }

    let store: FakeImporter
    let status: CameraAuthorizationStatus
    private(set) var built: [Built] = []

    init(store: FakeImporter, status: CameraAuthorizationStatus = .authorized) {
        self.store = store
        self.status = status
    }

    var makeCount: Int { built.count }
    var last: Built? { built.last }

    var factory: RecorderPresenter.Factory {
        { [self] onRecorded in
            let camera = FakeCamera()
            let clock = FakeClock()
            let background = FakeBackgroundTasks()
            let model = RecordingModel(
                camera: camera, authorizer: FakeAuthorizer(status: status), store: store, storage: FakeStorage(),
                backgroundTasks: background, clock: clock, onRecorded: onRecorded)
            built.append(Built(model: model, camera: camera, clock: clock, background: background))
            return RecorderSetup(model: model)
        }
    }
}

@MainActor
extension FakeRecorderFactory.Built {
    /// prepare -> previewing.
    func previewing(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await model.prepare()
        model.handle(.configured)
        try #require(model.phase == .previewing, "setup: previewing", sourceLocation: sourceLocation)
    }

    /// previewing -> countdown -> recording; returns the destination.
    func recording(sourceLocation: SourceLocation = #_sourceLocation) async throws -> URL {
        if model.phase != .previewing { try await previewing(sourceLocation: sourceLocation) }
        model.startCountdown()
        for expected in stride(from: CountdownLength.standard.seconds - 1, through: 0, by: -1) {
            clock.advance(by: 1)
            let ok = await waitUntil("countdown(\(expected))", sourceLocation: sourceLocation) {
                model.phase == .countdown(remaining: expected)
            }
            try #require(ok, sourceLocation: sourceLocation)
        }
        let url = try #require(camera.startRecordingURLs.last, sourceLocation: sourceLocation)
        model.handle(.recordingStarted(url))
        try #require(model.phase == .recording(elapsed: 0, destination: url), sourceLocation: sourceLocation)
        return url
    }

    /// ... -> Stop -> the writer finishes with a keepable clip (the model hands it over).
    func finishedClip(sourceLocation: SourceLocation = #_sourceLocation) async throws -> URL {
        let url = try await recording(sourceLocation: sourceLocation)
        model.stop()
        model.handle(.writerFinished(url, duration: 30))
        return url
    }
}
