import Foundation
import Testing
@testable import SquatPipeline

// C11: plain mirrors of AVFoundation capture values and the controller's event mapping.
// Pinned (header of Sources/SquatPipeline/Capture/CaptureEvents.swift):
// - Every interruption reason -> [.interruptionBegan]; system pressure -> [.thermal(.shutdown), .interruptionBegan]
//   (thermal first: RecordingModel finalizes a recording on .thermal(.shutdown) like the duration cap).
// - Interruption ended -> [.interruptionEnded].
// - AV raw reasons 1...6 -> cases in declaration order; anything else or nil -> .unknown.
// - Pressure nominal/fair/serious/critical/shutdown -> same-named CaptureThermalLevel; .unknown -> nil.
// - After configure: [.configured] + .thermal(level) when known and not nominal.
// - Guide baseline: LiveFrameGate.previewInterval, active.

@Suite("Capture event mapping")
struct CaptureEventMappingTests {

    // MARK: Interruption reasons

    @Test("AV raw interruption reasons map in declaration order",
          arguments: [(1, CaptureInterruptionReason.videoDeviceNotAvailableInBackground),
                      (2, .audioDeviceInUseByAnotherClient), (3, .videoDeviceInUseByAnotherClient),
                      (4, .videoDeviceNotAvailableWithMultipleForegroundApps),
                      (5, .videoDeviceNotAvailableDueToSystemPressure), (6, .sensitiveContentMitigationActivated)])
    func rawReasons(raw: Int, expected: CaptureInterruptionReason) {
        #expect(CaptureInterruptionReason(avRawValue: raw) == expected)
    }

    @Test("unknown or missing raw reasons -> .unknown", arguments: [Int?.none, 0, 7, -1, 100, Int.max])
    func unknownRawReasons(raw: Int?) {
        #expect(CaptureInterruptionReason(avRawValue: raw) == .unknown)
    }

    @Test("the reason mirror has exactly the seven pinned cases")
    func reasonCases() {
        #expect(CaptureInterruptionReason.allCases == [
            .videoDeviceNotAvailableInBackground, .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient,
            .videoDeviceNotAvailableWithMultipleForegroundApps, .videoDeviceNotAvailableDueToSystemPressure,
            .sensitiveContentMitigationActivated, .unknown,
        ])
    }

    @Test("every interruption reason except system pressure -> [.interruptionBegan]",
          arguments: CaptureInterruptionReason.allCases.filter { $0 != .videoDeviceNotAvailableDueToSystemPressure })
    func plainInterruption(reason: CaptureInterruptionReason) {
        #expect(CaptureInterruptionMapper.events(forInterruption: reason) == [.interruptionBegan])
    }

    @Test("system pressure -> thermal shutdown FIRST, then interruptionBegan")
    func systemPressureInterruption() {
        #expect(CaptureInterruptionMapper.events(forInterruption: .videoDeviceNotAvailableDueToSystemPressure)
                == [.thermal(.shutdown), .interruptionBegan])
    }

    @Test("every reason yields exactly one interruptionBegan, as the last event", arguments: CaptureInterruptionReason.allCases)
    func interruptionBeganOnceAndLast(reason: CaptureInterruptionReason) {
        let events = CaptureInterruptionMapper.events(forInterruption: reason)
        #expect(events.filter { $0 == .interruptionBegan }.count == 1)
        #expect(events.last == .interruptionBegan)
    }

    @Test("interruption ended -> [.interruptionEnded]")
    func interruptionEnded() {
        #expect(CaptureInterruptionMapper.eventsForInterruptionEnded() == [.interruptionEnded])
    }

    // MARK: System pressure

    @Test("pressure levels map to the same-named thermal level",
          arguments: [(CaptureSystemPressureLevel.nominal, CaptureThermalLevel.nominal), (.fair, .fair),
                      (.serious, .serious), (.critical, .critical), (.shutdown, .shutdown)])
    func pressureMapping(level: CaptureSystemPressureLevel, expected: CaptureThermalLevel) {
        #expect(level.thermalLevel == expected)
    }

    @Test("an unknown pressure level reports nothing (never a guess)")
    func unknownPressure() {
        #expect(CaptureSystemPressureLevel.unknown.thermalLevel == nil)
    }

    @Test("thermal levels are the five pinned cases, mildest first")
    func thermalCases() {
        #expect(CaptureThermalLevel.allCases == [.nominal, .fair, .serious, .critical, .shutdown])
        #expect(CaptureSystemPressureLevel.allCases == [.nominal, .fair, .serious, .critical, .shutdown, .unknown])
    }

    // MARK: After configure

    @Test("after configure: .configured alone at nominal or unknown pressure",
          arguments: [CaptureSystemPressureLevel.nominal, .unknown])
    func configuredOnly(pressure: CaptureSystemPressureLevel) {
        #expect(CaptureInterruptionMapper.eventsAfterConfigure(pressure: pressure) == [.configured])
    }

    @Test("after configure: .configured then .thermal(current) when not nominal",
          arguments: [(CaptureSystemPressureLevel.fair, CaptureThermalLevel.fair), (.serious, .serious),
                      (.critical, .critical), (.shutdown, .shutdown)])
    func configuredThenThermal(pressure: CaptureSystemPressureLevel, expected: CaptureThermalLevel) {
        #expect(CaptureInterruptionMapper.eventsAfterConfigure(pressure: pressure) == [.configured, .thermal(expected)])
    }

    // MARK: Guide baseline and positions

    @Test("the controller's guide starts at the preview rate, active (RecordingModel's baseline)")
    func guideBaseline() {
        #expect(CaptureGuideSettings.initial == CaptureGuideSettings(interval: LiveFrameGate.previewInterval, isActive: true))
        #expect(CaptureGuideSettings.initial.interval == 1.0 / 8)
    }

    @Test("camera positions: front and back only, front first (D1 default)")
    func positions() {
        #expect(CaptureCameraPosition.allCases == [.front, .back])
    }
}
