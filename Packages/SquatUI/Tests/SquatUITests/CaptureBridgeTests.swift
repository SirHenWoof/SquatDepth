import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

// C11: translation between SquatPipeline's capture vocabulary and SquatUI's CameraCapturing types
// (Sources/SquatUI/Services/CaptureBridge.swift). LiveCamera (iOS only) relies on these.
// - CameraEvent(CaptureControllerEvent): one-to-one, payloads preserved.
// - ThermalLevel(CaptureThermalLevel), CaptureCameraPosition(CameraPosition): same-named cases.
// - CameraAuthorizationStatus(avRawValue:): 0 notDetermined, 1 restricted, 2 denied, 3 authorized; else .denied.

private let url = URL(fileURLWithPath: "/tmp/SquatDepthImports/u/recording.mov")

@Suite("Capture bridge")
struct CaptureBridgeTests {

    @Test("every controller event maps to the same CameraEvent with its payload",
          arguments: [
            (CaptureControllerEvent.configured, CameraEvent.configured),
            (.recordingStarted(url), .recordingStarted(url)),
            (.writerFinished(url, duration: 12.5), .writerFinished(url, duration: 12.5)),
            (.writerStopped(url), .writerStopped(url)),
            (.writerFailed(url), .writerFailed(url)),
            (.interruptionBegan, .interruptionBegan),
            (.interruptionEnded, .interruptionEnded),
            (.runtimeError, .runtimeError),
            (.thermal(.nominal), .thermal(.nominal)),
            (.thermal(.fair), .thermal(.fair)),
            (.thermal(.serious), .thermal(.serious)),
            (.thermal(.critical), .thermal(.critical)),
            (.thermal(.shutdown), .thermal(.shutdown)),
          ])
    func events(source: CaptureControllerEvent, expected: CameraEvent) {
        #expect(CameraEvent(source) == expected)
    }

    @Test("writer events keep distinct URLs apart")
    func urlsPreserved() {
        let other = URL(fileURLWithPath: "/tmp/SquatDepthImports/v/recording.mov")
        #expect(CameraEvent(.writerFailed(other)) == .writerFailed(other))
        #expect(CameraEvent(.writerFailed(other)) != .writerFailed(url))
        #expect(CameraEvent(.writerFinished(other, duration: 3)) != .writerFinished(other, duration: 4))
    }

    @Test("thermal levels map to the same-named case",
          arguments: [(CaptureThermalLevel.nominal, ThermalLevel.nominal), (.fair, .fair), (.serious, .serious),
                      (.critical, .critical), (.shutdown, .shutdown)])
    func thermal(source: CaptureThermalLevel, expected: ThermalLevel) {
        #expect(ThermalLevel(source) == expected)
    }

    @Test("the two thermal enums have the same cases in the same order")
    func thermalCaseParity() {
        #expect(CaptureThermalLevel.allCases.map(ThermalLevel.init) == ThermalLevel.allCases)
    }

    @Test("camera positions map to the same-named case")
    func positions() {
        #expect(CaptureCameraPosition(CameraPosition.front) == .front)
        #expect(CaptureCameraPosition(CameraPosition.back) == .back)
        #expect(CameraPosition.allCases.map(CaptureCameraPosition.init) == CaptureCameraPosition.allCases)
    }

    @Test("AVAuthorizationStatus raw values map to the pinned statuses",
          arguments: [(0, CameraAuthorizationStatus.notDetermined), (1, .restricted), (2, .denied), (3, .authorized)])
    func authorization(raw: Int, expected: CameraAuthorizationStatus) {
        #expect(CameraAuthorizationStatus(avRawValue: raw) == expected)
    }

    @Test("unknown authorization raw values fail closed (.denied)", arguments: [-1, 4, 99, Int.max])
    func unknownAuthorization(raw: Int) {
        #expect(CameraAuthorizationStatus(avRawValue: raw) == .denied)
    }
}
