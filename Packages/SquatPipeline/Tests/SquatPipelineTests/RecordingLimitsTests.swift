import Foundation
import Testing
@testable import SquatPipeline

// C6 / D6: 5-minute cap, warning at 4:30, clips under 2 s discarded, ~600 MB free-space reserve.
// Boundaries: stop at >= 300 s; warn on [270, 300); too short below 2 s (exactly 2 s is kept);
// start allowed and recording continues while free >= reserve; stop once free < reserve.

private let limits = RecordingLimits.standard
private let reserve: Int64 = 600_000_000

@Suite("RecordingLimits")
struct RecordingLimitsTests {

    @Test("named constants match D6")
    func constants() {
        #expect(RecordingLimits.defaultMaxDuration == 300)
        #expect(RecordingLimits.defaultWarnAt == 270)
        #expect(RecordingLimits.defaultMinClipDuration == 2)
        #expect(RecordingLimits.defaultFreeSpaceReserveBytes == 600_000_000)
        #expect(limits.maxDuration == 300)
        #expect(limits.warnAt == 270)
        #expect(limits.minClipDuration == 2)
        #expect(limits.freeSpaceReserveBytes == reserve)
        #expect(RecordingLimits() == .standard)
    }

    // MARK: Duration cap

    @Test("shouldStop(elapsed:) is false below 300 s and true from 300 s",
          arguments: [
            (0.0, false), (-1.0, false), (270.0, false), (299.0, false), (300.0.nextDown, false),
            (300.0, true), (300.0.nextUp, true), (301.0, true), (10_000.0, true),
          ])
    func stopAtCap(elapsed: Double, expected: Bool) {
        #expect(limits.shouldStop(elapsed: elapsed) == expected)
    }

    @Test("shouldWarn(elapsed:) is true on [270, 300) only",
          arguments: [
            (-1.0, false), (0.0, false), (269.0, false), (270.0.nextDown, false),
            (270.0, true), (270.0.nextUp, true), (285.0, true), (300.0.nextDown, true),
            (300.0, false), (301.0, false),
          ])
    func warnWindow(elapsed: Double, expected: Bool) {
        #expect(limits.shouldWarn(elapsed: elapsed) == expected)
    }

    @Test("warn and stop are never both true; one of them holds from 270 s on")
    func warnAndStopExclusive() {
        for tenth in 0...3200 {
            let t = Double(tenth) / 10
            let warn = limits.shouldWarn(elapsed: t), stop = limits.shouldStop(elapsed: t)
            #expect(!(warn && stop), "both true at \(t)")
            if t >= 270 { #expect(warn || stop, "neither true at \(t)") }
        }
    }

    // MARK: Minimum clip length

    @Test("isTooShort(duration:) is true below 2 s; exactly 2 s is kept",
          arguments: [
            (0.0, true), (-0.5, true), (1.0, true), (2.0.nextDown, true),
            (2.0, false), (2.0.nextUp, false), (3.0, false), (300.0, false),
          ])
    func tooShort(duration: Double, expected: Bool) {
        #expect(limits.isTooShort(duration: duration) == expected)
    }

    /// A broken clock must never let a clip through as long enough (C6 review).
    @Test("isTooShort(duration:) is true for NaN and +/-infinity",
          arguments: [Double.nan, .infinity, -.infinity, -Double.nan])
    func tooShortNonFinite(duration: Double) {
        #expect(limits.isTooShort(duration: duration), "\(duration)")
    }

    // MARK: Free space

    @Test("canStart(freeBytes:) needs at least the 600 MB reserve",
          arguments: [
            (Int64(0), false), (Int64(-1), false), (reserve - 1, false),
            (reserve, true), (reserve + 1, true), (Int64(64_000_000_000), true),
          ])
    func canStart(freeBytes: Int64, expected: Bool) {
        #expect(limits.canStart(freeBytes: freeBytes) == expected)
    }

    @Test("shouldStop(elapsed:freeBytes:) stops once free space drops below the reserve",
          arguments: [
            (10.0, reserve, false), (10.0, reserve + 1, false), (10.0, reserve - 1, true),
            (10.0, Int64(0), true), (10.0, Int64(-1), true),
          ])
    func stopOnLowSpace(elapsed: Double, freeBytes: Int64, expected: Bool) {
        #expect(limits.shouldStop(elapsed: elapsed, freeBytes: freeBytes) == expected)
    }

    @Test("shouldStop(elapsed:freeBytes:) still stops at the duration cap with plenty of space",
          arguments: [(300.0.nextDown, false), (300.0, true), (400.0, true)])
    func stopOnCapWithSpace(elapsed: Double, expected: Bool) {
        #expect(limits.shouldStop(elapsed: elapsed, freeBytes: 64_000_000_000) == expected)
    }

    @Test("canStart and the free-space stop agree at the reserve boundary")
    func startAndStopAgree() {
        for free in [reserve - 1, reserve, reserve + 1] {
            #expect(limits.canStart(freeBytes: free) == !limits.shouldStop(elapsed: 0, freeBytes: free),
                    "disagree at \(free)")
        }
    }

    // MARK: Custom limits (fakes in RecordingModel tests use short caps)

    @Test("methods use the instance's values, not the defaults")
    func customLimits() {
        let short = RecordingLimits(maxDuration: 10, warnAt: 8, minClipDuration: 0.5, freeSpaceReserveBytes: 1_000)
        #expect(!short.shouldWarn(elapsed: 7.9))
        #expect(short.shouldWarn(elapsed: 8))
        #expect(!short.shouldStop(elapsed: 9.9))
        #expect(short.shouldStop(elapsed: 10))
        #expect(short.isTooShort(duration: 0.4))
        #expect(!short.isTooShort(duration: 0.5))
        #expect(short.canStart(freeBytes: 1_000))
        #expect(!short.canStart(freeBytes: 999))
        #expect(short.shouldStop(elapsed: 1, freeBytes: 999))
        #expect(!short.shouldStop(elapsed: 1, freeBytes: 1_000))
    }
}
