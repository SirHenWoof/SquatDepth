import Foundation
import SquatCore
import Testing
@testable import SquatUI

/// M5 C12: walks a fake-backed `RecordingModel` (RecorderHarness) to every `RecordingPhase`, for the recorder view
/// seams and smoke renders. No camera, no real time.
enum RecorderStop: String, CaseIterable, CustomStringConvertible {
    case checkingPermission, permissionDenied, permissionRestricted, configuring, previewing, previewInterrupted
    case countdownStart, countdownOne, countdownZero
    case recording, recordingWithWarning, finishing
    case interruptedWithClip, interruptedWithoutClip
    case failedTooShort, failedWriter, failedCamera, failedLowStorage, failedConfiguration
    case finished, closed

    var description: String { rawValue }
}

@MainActor
enum RecorderPhases {
    /// A harness whose model sits at `stop`. Throws (after recording an issue) if a setup step misbehaves.
    static func harness(at stop: RecorderStop, sourceLocation: SourceLocation = #_sourceLocation) async throws
        -> RecorderHarness
    {
        let status: CameraAuthorizationStatus = switch stop {
        case .permissionDenied: .denied
        case .permissionRestricted: .restricted
        default: .authorized
        }
        let h = RecorderHarness(status: status)
        switch stop {
        case .checkingPermission:
            break
        case .permissionDenied, .permissionRestricted, .configuring:
            await h.model.prepare()
        case .previewing:
            try await h.previewing(sourceLocation: sourceLocation)
        case .previewInterrupted:
            try await h.previewing(sourceLocation: sourceLocation)
            h.model.handle(.interruptionBegan)
        case .countdownStart:
            try await h.previewing(sourceLocation: sourceLocation)
            h.model.startCountdown()
        case .countdownOne:
            try await h.previewing(sourceLocation: sourceLocation)
            h.model.startCountdown()
            try await h.tickDown(to: 1, sourceLocation: sourceLocation)
        case .countdownZero:
            _ = try await h.atCountdownZero(sourceLocation: sourceLocation)
        case .recording:
            _ = try await h.recording(sourceLocation: sourceLocation)
            await h.tick(to: h.clock.now + 75, sourceLocation: sourceLocation)  // 1:15 elapsed
        case .recordingWithWarning:
            _ = try await h.recording(sourceLocation: sourceLocation)
            await h.tick(to: h.clock.now + 275, sourceLocation: sourceLocation)  // 4:35 elapsed
        case .finishing:
            _ = try await h.recording(sourceLocation: sourceLocation)
            h.model.stop()
        case .interruptedWithClip:
            _ = try await h.interruptedClip(duration: 30, sourceLocation: sourceLocation)
        case .interruptedWithoutClip:
            _ = try await h.interruptedClip(duration: 0.5, sourceLocation: sourceLocation)
        case .failedTooShort:
            let url = try await h.recording(sourceLocation: sourceLocation)
            h.model.stop()
            h.model.handle(.writerFinished(url, duration: 0.5))
        case .failedWriter:
            let url = try await h.recording(sourceLocation: sourceLocation)
            h.model.handle(.writerStopped(url))
        case .failedCamera:
            try await h.previewing(sourceLocation: sourceLocation)
            h.model.handle(.runtimeError)
        case .failedLowStorage:
            try await h.previewing(sourceLocation: sourceLocation)
            h.storage.free = 0
            h.model.startCountdown()
        case .failedConfiguration:
            await h.model.prepare()
            h.model.handle(.runtimeError)
        case .finished:
            let url = try await h.recording(sourceLocation: sourceLocation)
            h.model.stop()
            h.model.handle(.writerFinished(url, duration: 30))
        case .closed:
            try await h.previewing(sourceLocation: sourceLocation)
            h.model.close()
        }
        let ok = matches(h.model.phase, stop)
        try #require(ok, "setup: \(stop) reached \(h.model.phase)", sourceLocation: sourceLocation)
        return h
    }

    static func matches(_ phase: RecordingPhase, _ stop: RecorderStop) -> Bool {
        switch (stop, phase) {
        case (.checkingPermission, .checkingPermission), (.permissionDenied, .permissionDenied),
            (.permissionRestricted, .permissionRestricted), (.configuring, .configuring), (.previewing, .previewing),
            (.previewInterrupted, .previewInterrupted), (.finishing, .finishing), (.finished, .finished),
            (.closed, .closed):
            return true
        case (.countdownStart, .countdown(let n)): return n == CountdownLength.standard.seconds
        case (.countdownOne, .countdown(let n)): return n == 1
        case (.countdownZero, .countdown(let n)): return n == 0
        case (.recording, .recording(let e, _)): return e == 75
        case (.recordingWithWarning, .recording(let e, _)): return e == 275
        case (.interruptedWithClip, .interrupted(let clip)): return clip != nil
        case (.interruptedWithoutClip, .interrupted(let clip)): return clip == nil
        case (.failedTooShort, .failed(.tooShort)), (.failedWriter, .failed(.writerFailed)),
            (.failedCamera, .failed(.cameraUnavailable)), (.failedLowStorage, .failed(.lowStorage)),
            (.failedConfiguration, .failed(.configurationFailed)):
            return true
        default:
            return false
        }
    }
}

/// Records RecorderView's injected callbacks.
@MainActor
final class RecorderCallbacks {
    var openedURLs: [URL] = []
    var closes = 0
}

extension RecorderHarness {
    static let settingsURL = URL(string: "app-settings:")!

    /// The view under test, with injected openURL/onClose.
    func view(_ callbacks: RecorderCallbacks = RecorderCallbacks(), settingsURL: URL? = RecorderHarness.settingsURL)
        -> RecorderView
    {
        RecorderView(
            model: model, settingsURL: settingsURL, openURL: { callbacks.openedURLs.append($0) },
            onClose: { callbacks.closes += 1 })
    }
}
