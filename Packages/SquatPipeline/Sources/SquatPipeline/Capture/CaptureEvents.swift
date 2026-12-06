import Foundation

// C11: plain mirrors of the AVFoundation capture values plus the controller's event vocabulary, pure (macOS and
// iOS; the AV types themselves are iOS-only). SquatPipeline cannot see SquatUI, so `CaptureControllerEvent`
// mirrors SquatUI's `CameraEvent` one-to-one and the SquatUI adapter translates. Pinned by CaptureEventMappingTests.
//
// Interruption (CaptureInterruptionMapper.events(forInterruption:)):
//   every reason                                   -> [.interruptionBegan]
//   videoDeviceNotAvailableDueToSystemPressure     -> [.thermal(.shutdown), .interruptionBegan]
//     (thermal FIRST: RecordingModel finalizes a recording on `.thermal(.shutdown)` like the duration cap, so the
//      clip is kept as a normal finish; the interruption that follows then only pauses the preview.)
// Interruption ended -> [.interruptionEnded] (the controller emits it only once `isSessionRunning` is true).
// AV raw reason values: 1 background, 2 audio in use, 3 video in use, 4 multiple foreground apps, 5 system
//   pressure, 6 sensitive content mitigation; anything else (or a missing key) -> .unknown.
//
// System pressure (CaptureSystemPressureLevel.thermalLevel): nominal/fair/serious/critical/shutdown map to the
//   same-named CaptureThermalLevel; .unknown (a level this build does not know) -> nil, i.e. no event (never a guess).
// After configure (CaptureInterruptionMapper.eventsAfterConfigure(pressure:)): [.configured], plus
//   `.thermal(level)` right after it when the level is known and not nominal.

/// Which camera (mirror of SquatUI's `CameraPosition`).
public enum CaptureCameraPosition: Sendable, Equatable, CaseIterable {
    case front
    case back
}

/// Thermal level the controller reports (mirror of SquatUI's `ThermalLevel`).
public enum CaptureThermalLevel: Sendable, Equatable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical
    case shutdown
}

/// Mirror of `AVCaptureDevice.SystemPressureState.Level`; `unknown` for a level this build does not know.
public enum CaptureSystemPressureLevel: Sendable, Equatable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical
    case shutdown
    case unknown

    /// The reported thermal level; nil for `.unknown` (no event).
    public var thermalLevel: CaptureThermalLevel? {
        switch self {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        case .shutdown: .shutdown
        case .unknown: nil
        }
    }
}

/// Mirror of `AVCaptureSession.InterruptionReason`.
public enum CaptureInterruptionReason: Sendable, Equatable, CaseIterable {
    case videoDeviceNotAvailableInBackground
    case audioDeviceInUseByAnotherClient
    case videoDeviceInUseByAnotherClient
    case videoDeviceNotAvailableWithMultipleForegroundApps
    case videoDeviceNotAvailableDueToSystemPressure
    case sensitiveContentMitigationActivated
    case unknown

    /// From the `AVCaptureSessionInterruptionReasonKey` NSNumber (nil = key missing).
    public init(avRawValue: Int?) {
        switch avRawValue {
        case 1: self = .videoDeviceNotAvailableInBackground
        case 2: self = .audioDeviceInUseByAnotherClient
        case 3: self = .videoDeviceInUseByAnotherClient
        case 4: self = .videoDeviceNotAvailableWithMultipleForegroundApps
        case 5: self = .videoDeviceNotAvailableDueToSystemPressure
        case 6: self = .sensitiveContentMitigationActivated
        default: self = .unknown
        }
    }
}

/// What the controller reports. One-to-one with SquatUI's `CameraEvent` (see its doc comments for the contract).
public enum CaptureControllerEvent: Sendable, Equatable {
    case configured
    case recordingStarted(URL)
    case writerFinished(URL, duration: TimeInterval)
    case writerStopped(URL)
    case writerFailed(URL)
    case interruptionBegan
    case interruptionEnded
    case runtimeError
    case thermal(CaptureThermalLevel)
}

public enum CaptureInterruptionMapper {
    public static func events(forInterruption reason: CaptureInterruptionReason) -> [CaptureControllerEvent] {
        switch reason {
        case .videoDeviceNotAvailableDueToSystemPressure: [.thermal(.shutdown), .interruptionBegan]
        default: [.interruptionBegan]
        }
    }

    public static func eventsForInterruptionEnded() -> [CaptureControllerEvent] {
        [.interruptionEnded]
    }

    public static func eventsAfterConfigure(pressure: CaptureSystemPressureLevel) -> [CaptureControllerEvent] {
        guard let level = pressure.thermalLevel, level != .nominal else { return [.configured] }
        return [.configured, .thermal(level)]
    }
}

/// The live framing guide's settings inside the controller. Applied ONLY from `setGuide(interval:isActive:)`
/// (no rate logic of its own).
public struct CaptureGuideSettings: Sendable, Equatable {
    public var interval: TimeInterval
    public var isActive: Bool

    public init(interval: TimeInterval, isActive: Bool) {
        self.interval = interval
        self.isActive = isActive
    }

    /// The controller's starting point (RecordingModel's baseline): preview rate, active.
    public static var initial: CaptureGuideSettings {
        CaptureGuideSettings(interval: LiveFrameGate.previewInterval, isActive: true)
    }
}
