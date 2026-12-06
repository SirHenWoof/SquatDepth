import Foundation
import SquatPipeline

// C11: translation between SquatPipeline's capture vocabulary and SquatUI's CameraCapturing types. Pure, compiled
// on macOS and iOS (the iOS-only `LiveCamera` uses these). Pinned by CaptureBridgeTests.
// - CameraEvent(CaptureControllerEvent): one-to-one, same URL/duration payloads.
// - ThermalLevel(CaptureThermalLevel) and CaptureCameraPosition(CameraPosition): same-named cases.
// - CameraAuthorizationStatus(avRawValue:): AVAuthorizationStatus raw values 0 notDetermined, 1 restricted,
//   2 denied, 3 authorized; anything else -> .denied (fail closed: never record without a known grant).

extension CameraEvent {
    public init(_ event: CaptureControllerEvent) {
        switch event {
        case .configured: self = .configured
        case .recordingStarted(let url): self = .recordingStarted(url)
        case .writerFinished(let url, let duration): self = .writerFinished(url, duration: duration)
        case .writerStopped(let url): self = .writerStopped(url)
        case .writerFailed(let url): self = .writerFailed(url)
        case .interruptionBegan: self = .interruptionBegan
        case .interruptionEnded: self = .interruptionEnded
        case .runtimeError: self = .runtimeError
        case .thermal(let level): self = .thermal(ThermalLevel(level))
        }
    }
}

extension ThermalLevel {
    public init(_ level: CaptureThermalLevel) {
        switch level {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        case .shutdown: self = .shutdown
        }
    }
}

extension CaptureCameraPosition {
    public init(_ position: CameraPosition) {
        switch position {
        case .front: self = .front
        case .back: self = .back
        }
    }
}

extension CameraAuthorizationStatus {
    public init(avRawValue: Int) {
        switch avRawValue {
        case 0: self = .notDetermined
        case 1: self = .restricted
        case 2: self = .denied
        case 3: self = .authorized
        default: self = .denied  // fail closed
        }
    }
}
