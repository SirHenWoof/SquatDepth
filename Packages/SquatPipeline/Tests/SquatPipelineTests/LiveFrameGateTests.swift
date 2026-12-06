import Foundation
import Synchronization
import Testing
@testable import SquatPipeline

/// M5 C4: `LiveFrameGate`. FAILING FIRST: the stub refuses everything and reports minInterval -1.
@Suite("LiveFrameGate")
struct LiveFrameGateTests {
    // MARK: named intervals

    @Test func namedIntervals() {
        #expect(LiveFrameGate.previewInterval == 1.0 / 8)
        #expect(LiveFrameGate.recordingInterval == 1.0 / 4)
        #expect(LiveFrameGate.thermalSeriousInterval == 1.0 / 2)
    }

    @Test func intervalForState() {
        #expect(LiveFrameGate.interval(isRecording: false, thermalState: .nominal) == 1.0 / 8)
        #expect(LiveFrameGate.interval(isRecording: false, thermalState: .fair) == 1.0 / 8)
        #expect(LiveFrameGate.interval(isRecording: true, thermalState: .nominal) == 1.0 / 4)
        #expect(LiveFrameGate.interval(isRecording: true, thermalState: .fair) == 1.0 / 4)
        #expect(LiveFrameGate.interval(isRecording: false, thermalState: .serious) == 1.0 / 2)
        #expect(LiveFrameGate.interval(isRecording: true, thermalState: .serious) == 1.0 / 2)
        #expect(LiveFrameGate.interval(isRecording: true, thermalState: .critical) >= 1.0 / 2,
                "critical is never faster than serious")
        #expect(LiveFrameGate.interval(isRecording: false, thermalState: .critical) >= 1.0 / 2)
    }

    @Test func defaultIsThePreviewInterval() {
        #expect(LiveFrameGate().minInterval == LiveFrameGate.previewInterval)
    }

    // MARK: single flight + interval

    @Test func firstAcquireSucceeds() {
        #expect(LiveFrameGate(minInterval: 0.25).tryAcquire(now: 100))
    }

    @Test func refusedWhileInFlightEvenLongAfterTheInterval() {
        let gate = LiveFrameGate(minInterval: 0.25)
        #expect(gate.tryAcquire(now: 0))
        #expect(!gate.tryAcquire(now: 0.5))
        #expect(!gate.tryAcquire(now: 10))
    }

    @Test func releaseReArmsOnlyAfterTheIntervalSinceTheLastAcquire() {
        let gate = LiveFrameGate(minInterval: 0.25)
        #expect(gate.tryAcquire(now: 0))
        gate.release()
        #expect(!gate.tryAcquire(now: 0.125), "released, but only 0.125 s since the last acquire")
        #expect(!gate.tryAcquire(now: 0.2499))
        #expect(gate.tryAcquire(now: 0.25), "exactly minInterval since the last acquire passes")
    }

    /// The interval runs from the last ACQUIRE, not from the release: a slow detection does not add a pause.
    @Test func intervalCountsFromAcquireNotRelease() {
        let gate = LiveFrameGate(minInterval: 0.25)
        #expect(gate.tryAcquire(now: 0))
        gate.release()  // released at, say, t = 0.4 (detector took 400 ms)
        #expect(gate.tryAcquire(now: 0.4))
    }

    /// A refused call is a dropped frame: it must not move the clock.
    @Test func refusedCallsDoNotResetTheClock() {
        let gate = LiveFrameGate(minInterval: 0.25)
        #expect(gate.tryAcquire(now: 0))
        gate.release()
        for t in stride(from: 0.03, to: 0.25, by: 0.03) { #expect(!gate.tryAcquire(now: t)) }
        #expect(gate.tryAcquire(now: 0.26))
    }

    @Test func releaseWithNothingInFlightIsHarmless() {
        let gate = LiveFrameGate(minInterval: 0.25)
        gate.release()
        gate.release()
        #expect(gate.tryAcquire(now: 0))
        #expect(!gate.tryAcquire(now: 1), "a spurious release earlier must not allow a second request")
    }

    @Test func doubleReleaseDoesNotAllowTwoInFlight() {
        let gate = LiveFrameGate(minInterval: 0)
        #expect(gate.tryAcquire(now: 0))
        gate.release()
        gate.release()
        #expect(gate.tryAcquire(now: 1))
        #expect(!gate.tryAcquire(now: 2))
    }

    /// Capture restart / clock jump backwards must not freeze the guide.
    @Test func clockJumpingBackwardsCountsAsElapsed() {
        let gate = LiveFrameGate(minInterval: 0.25)
        #expect(gate.tryAcquire(now: 1000))
        gate.release()
        #expect(gate.tryAcquire(now: 5))
    }

    // MARK: runtime interval

    @Test func minIntervalIsAdjustableAtRuntime() {
        let gate = LiveFrameGate(minInterval: LiveFrameGate.previewInterval)
        #expect(gate.tryAcquire(now: 0))
        gate.release()
        gate.minInterval = LiveFrameGate.thermalSeriousInterval
        #expect(gate.minInterval == 0.5)
        #expect(!gate.tryAcquire(now: 0.2), "new 1/2 s interval applies to the next acquire")
        #expect(gate.tryAcquire(now: 0.5))
        gate.release()
        gate.minInterval = LiveFrameGate.previewInterval
        #expect(gate.tryAcquire(now: 0.625))
    }

    @Test(arguments: [-1.0, .nan, -.infinity, .infinity])
    func invalidIntervalIsTreatedAsZeroButStillSingleFlight(value: Double) {
        let gate = LiveFrameGate(minInterval: value)
        #expect(gate.tryAcquire(now: 0))
        #expect(!gate.tryAcquire(now: 0), "single flight")
        gate.release()
        #expect(gate.tryAcquire(now: 0), "interval treated as 0")
        let gate2 = LiveFrameGate(minInterval: 0.25)
        gate2.minInterval = value
        #expect(gate2.tryAcquire(now: 0))
        gate2.release()
        #expect(gate2.tryAcquire(now: 0))
    }

    // MARK: concurrency

    @Test func hundredConcurrentAcquiresAdmitExactlyOne() {
        for round in 0..<20 {
            let gate = LiveFrameGate(minInterval: 0)
            let wins = Atomic<Int>(0)
            DispatchQueue.concurrentPerform(iterations: 100) { _ in
                if gate.tryAcquire(now: 1) { wins.add(1, ordering: .relaxed) }
            }
            #expect(wins.load(ordering: .relaxed) == 1, "round \(round)")
        }
    }

    @Test func concurrentAcquireAndReleaseNeverAdmitsTwoAtOnce() async {
        let gate = LiveFrameGate(minInterval: 0)
        let inFlight = Atomic<Int>(0)
        let maxSeen = Atomic<Int>(0)
        let admitted = Atomic<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 2000) { i in
            if gate.tryAcquire(now: Double(i)) {
                let n = inFlight.add(1, ordering: .sequentiallyConsistent).newValue
                _ = maxSeen.max(n, ordering: .sequentiallyConsistent)
                admitted.add(1, ordering: .relaxed)
                inFlight.subtract(1, ordering: .sequentiallyConsistent)
                gate.release()
            }
        }
        #expect(maxSeen.load(ordering: .relaxed) == 1)
        #expect(admitted.load(ordering: .relaxed) >= 1)
    }
}
