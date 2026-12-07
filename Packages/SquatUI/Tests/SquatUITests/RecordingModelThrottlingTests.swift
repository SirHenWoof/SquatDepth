import Foundation
import Testing
@testable import SquatUI

/// T2.1: the recorder's free-space check is throttled per tick, but Start and the writer request read fresh.
@MainActor
@Suite("RecordingModel storage throttling (T2.1)", .timeLimit(.minutes(1)))
struct RecordingModelThrottlingTests {
    @Test func fortyTicksOverTenSecondsReadStorageAtMostSixTimes() async throws {
        let h = RecorderHarness()
        _ = try await h.recording()
        h.storage.resetReads()
        let start = h.clock.now
        for i in 1...40 { await h.tick(to: start + Double(i) * 0.25) }
        #expect(h.storage.reads <= 6, "got \(h.storage.reads) reads")
        #expect(h.storage.reads >= 1, "still checks periodically")
    }

    @Test func lowSpaceIsCaughtWithinTheIntervalPlusOneTick() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        let start = h.clock.now
        // Let the throttle settle with plenty of space, then drop space just after a read.
        for i in 1...5 { await h.tick(to: start + Double(i) * 0.25) }
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        let droppedAt = h.clock.now
        var t = droppedAt
        var caught = false
        while t - droppedAt < 2.0 + 0.25 + 0.0001 {
            t += 0.25
            await h.tick(to: t)
            if h.model.phase == .finishing(interrupted: false, destination: url) { caught = true; break }
        }
        #expect(caught, "low space must finish the recording within 2 s + one tick")
        #expect(h.camera.stopRecordingCount == 1)
    }

    @Test func startCountdownAlwaysTakesAFreshRead() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.storage.resetReads()
        h.model.startCountdown()
        #expect(h.storage.reads >= 1)
    }

    @Test func startCountdownSeesLowSpaceImmediatelyEvenRightAfterARead() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()  // a read just happened (same clock time)
        h.model.cancelCountdown()
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.model.startCountdown()
        #expect(h.model.phase == .failed(.lowStorage))
    }

    @Test func destinationFailureAtWriterRequestUsesAFreshReadForTheReason() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()
        try await h.tickDown(to: 1)
        h.importer.recordingDestinationError = VideoImportError.copyFailed
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.clock.advance(by: 1)
        await waitUntil("failed") { h.model.phase.failure != nil }
        #expect(h.model.phase == .failed(.lowStorage), "reason decided by a fresh read, not a stale cache")
    }

    @Test func destinationFailureWithPlentyOfSpaceIsWriterFailed() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()
        try await h.tickDown(to: 1)
        h.importer.recordingDestinationError = VideoImportError.copyFailed
        h.storage.resetReads()
        h.clock.advance(by: 1)
        await waitUntil("failed") { h.model.phase.failure != nil }
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.storage.reads >= 1, "a real read, not the cache")
    }

    // MARK: ThrottledStorageChecker itself

    @Test func checkerReadsOncePerIntervalAndCachesBetween() {
        let storage = FakeStorage()
        let clock = FakeClock(now: 0)
        let checker = ThrottledStorageChecker(storage: storage, clock: clock, interval: 2)
        _ = checker.throttledFreeBytes()
        clock.advance(by: 0.5); _ = checker.throttledFreeBytes()
        clock.advance(by: 1.0); _ = checker.throttledFreeBytes()
        #expect(storage.reads == 1)
        clock.advance(by: 1.0); _ = checker.throttledFreeBytes()  // 2.5 s since the first read
        #expect(storage.reads == 2)
    }

    @Test func checkerFreshReadBypassesAndRefreshesTheCache() {
        let storage = FakeStorage(freeBytes: 100)
        let clock = FakeClock(now: 0)
        let checker = ThrottledStorageChecker(storage: storage, clock: clock, interval: 2)
        #expect(checker.throttledFreeBytes() == 100)
        storage.free = 5
        #expect(checker.throttledFreeBytes() == 100, "cached")
        #expect(checker.freshFreeBytes() == 5)
        #expect(checker.throttledFreeBytes() == 5, "fresh read refreshed the cache")
        #expect(storage.reads == 2)
    }
}
