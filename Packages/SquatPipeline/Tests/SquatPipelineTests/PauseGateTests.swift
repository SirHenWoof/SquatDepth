import Foundation
import Synchronization
import Testing
import SquatCore
@testable import SquatPipeline

@Suite("PauseGate", .serialized)
struct PauseGateTests {
    private final class Counter: Sendable {
        private let n = Mutex(0)
        func bump() { n.withLock { $0 += 1 } }
        var value: Int { n.withLock { $0 } }
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    private func person() -> [SquatCore.Joint: Keypoint] {
        [.leftHip: Keypoint(x: 0.5, y: 0.5, confidence: 0.9)]
    }

    // MARK: gate in isolation

    @Test func startsOpenByDefaultAndTracksState() {
        let g = PauseGate()
        #expect(g.isOpen)
        g.close()
        #expect(!g.isOpen)
        g.open()
        #expect(g.isOpen)
        #expect(!PauseGate(isOpen: false).isOpen)
    }

    @Test func openGateReturnsImmediately() async throws {
        let g = PauseGate()
        let start = ContinuousClock.now
        for _ in 0..<10_000 { try await g.waitUntilOpen() }
        #expect(start.duration(to: .now) < .milliseconds(500), "open gate must add no measurable delay")
    }

    @Test func closedGateSuspendsUntilOpened() async throws {
        let g = PauseGate(isOpen: false)
        let done = Counter()
        let t = Task { try await g.waitUntilOpen(); done.bump() }
        await settle()
        #expect(done.value == 0, "must stay suspended while closed")
        g.open()
        try await t.value
        #expect(done.value == 1)
    }

    @Test func openingResumesEveryWaiter() async throws {
        let g = PauseGate(isOpen: false)
        let done = Counter()
        let tasks = (0..<5).map { _ in Task { try await g.waitUntilOpen(); done.bump() } }
        await settle()
        #expect(done.value == 0)
        g.open()
        for t in tasks { try await t.value }
        #expect(done.value == 5)
    }

    @Test func cancelWhileSuspendedThrowsPromptly() async throws {
        let g = PauseGate(isOpen: false)
        let t = Task { try await g.waitUntilOpen() }
        await settle()
        let start = ContinuousClock.now
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(!g.isOpen, "cancelling a waiter must not open the gate")
    }

    @Test func alreadyCancelledTaskOnClosedGateThrows() async {
        let g = PauseGate(isOpen: false)
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await g.waitUntilOpen()
        }
        await #expect(throws: CancellationError.self) { try await t.value }
    }

    @Test func reclosingAfterOpenSuspendsAgain() async throws {
        let g = PauseGate(isOpen: false)
        g.open()
        g.close()
        let done = Counter()
        let t = Task { try await g.waitUntilOpen(); done.bump() }
        await settle()
        #expect(done.value == 0)
        g.open()
        try await t.value
    }

    // MARK: through the candidate source

    @Test func noGateBehavesAsBefore() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 12, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let p = person()
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: { _ in [p] })
        #expect(set.candidates.count == 12)
        #expect(set.candidates.allSatisfy { $0.count == 1 })
    }

    @Test func openGateDoesNotChangeResult() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 12, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let p = person()
        let a = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: { _ in [p] })
        let b = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: { _ in [p] }, pauseGate: PauseGate())
        #expect(a == b)
    }

    @Test func closedGateStopsSourceCallsUntilOpened() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 12, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate(isOpen: false)
        let calls = Counter()
        let p = person()
        let run = Task {
            try await PosePipeline.detectCandidates(
                videoAt: url, candidateSource: { _ in calls.bump(); return [p] }, pauseGate: gate)
        }
        await settle()
        await settle()
        #expect(calls.value == 0, "source must not be called while the gate is closed")
        gate.open()
        let set = try await run.value
        #expect(calls.value == 12)
        #expect(set.candidates.count == 12)
    }

    @Test func gateClosedMidRunPausesAtNextFrame() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 30, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate()
        let calls = Counter()
        let p = person()
        let run = Task {
            try await PosePipeline.detectCandidates(
                videoAt: url,
                candidateSource: { _ in
                    calls.bump()
                    if calls.value == 5 { gate.close() }
                    return [p]
                }, pauseGate: gate)
        }
        await settle()
        await settle()
        let paused = calls.value
        #expect(paused == 5, "the frame after the close must wait at the gate (got \(paused))")
        await settle()
        #expect(calls.value == paused)
        gate.open()
        let set = try await run.value
        #expect(calls.value == 30)
        #expect(set.candidates.count == 30)
    }

    @Test func cancelWhilePausedAtGateThrowsPromptly() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 12, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate(isOpen: false)
        let p = person()
        let run = Task {
            try await PosePipeline.detectCandidates(videoAt: url, candidateSource: { _ in [p] }, pauseGate: gate)
        }
        await settle()
        let start = ContinuousClock.now
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        #expect(start.duration(to: .now) < .seconds(3))
    }
}
