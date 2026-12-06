#if os(iOS)
import AVFoundation
import Foundation
import SquatCore
import SquatPipeline
import UIKit

// C11: the iOS system implementations of the recorder seams (device only; never compiled by `swift test` on macOS).
// Translation goes through CaptureBridge.swift (tested on macOS).
//
// LiveCamera: thin CameraCapturing adapter over SquatPipeline's CaptureSessionController. `events` maps every
//   CaptureControllerEvent with CameraEvent(_:) (single-use, created once); `observations` forwards the controller's
//   stream; commands forward 1:1 (configure maps the position with CaptureCameraPosition(_:)).
// SystemCameraAuthorizer: AVCaptureDevice.authorizationStatus(for: .video) via CameraAuthorizationStatus(avRawValue:);
//   requestAccess -> AVCaptureDevice.requestAccess(for: .video).
// BackgroundTaskLedger.uiKit(): the ledger wired to UIApplication.shared begin/endBackgroundTask
//   (invalidIdentifier = UIBackgroundTaskIdentifier.invalid.rawValue; the expiration handler is called on the main
//   thread and the ledger enters the main actor with MainActor.assumeIsolated).

public final class LiveCamera: CameraCapturing {
    public let controller: CaptureSessionController
    public let events: AsyncStream<CameraEvent>
    public let observations: AsyncStream<FramingObservation>

    public init(controller: CaptureSessionController = CaptureSessionController()) {
        self.controller = controller
        // Created once (single-use). The forwarding task ends when the controller's stream ends, or when the
        // consumer stops iterating (onTermination cancels it, which also ends its iteration of the source).
        let (stream, continuation) = AsyncStream.makeStream(of: CameraEvent.self)
        let source = controller.events
        let forward = Task.detached {
            for await event in source { continuation.yield(CameraEvent(event)) }
            continuation.finish()
        }
        continuation.onTermination = { _ in forward.cancel() }
        events = stream
        observations = controller.observations
    }

    /// For the recorder's preview layer (C12).
    public var previewSource: CapturePreviewSource { controller.previewSource }

    public var isSessionRunning: Bool { controller.isSessionRunning }

    public func configure(position: CameraPosition) {
        controller.configure(position: CaptureCameraPosition(position))
    }

    public func startPreview() {
        controller.startPreview()
    }

    public func stopPreview() {
        controller.stopPreview()
    }

    public func startRecording(to url: URL) {
        controller.startRecording(to: url)
    }

    public func stopRecording() {
        controller.stopRecording()
    }

    public func cancelRecording(at url: URL) {
        controller.cancelRecording(at: url)
    }

    public func setGuide(interval: TimeInterval, isActive: Bool) {
        controller.setGuide(interval: interval, isActive: isActive)
    }
}

public struct SystemCameraAuthorizer: CameraAuthorizing {
    public init() {}

    public func status() -> CameraAuthorizationStatus {
        CameraAuthorizationStatus(avRawValue: AVCaptureDevice.authorizationStatus(for: .video).rawValue)
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}

extension BackgroundTaskLedger {
    /// The ledger wired to UIApplication.shared.
    @MainActor
    public static func uiKit() -> BackgroundTaskLedger {
        BackgroundTaskLedger(
            invalidIdentifier: UIBackgroundTaskIdentifier.invalid.rawValue,
            begin: { expiration in
                // `expiration` is the ledger's handler: UIKit calls it on the main thread and it enters the main
                // actor with MainActor.assumeIsolated. `.invalid` (no background time) is handled by the ledger.
                UIApplication.shared.beginBackgroundTask(expirationHandler: { expiration() }).rawValue
            },
            end: { id in
                UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: id))
            })
    }
}
#endif
