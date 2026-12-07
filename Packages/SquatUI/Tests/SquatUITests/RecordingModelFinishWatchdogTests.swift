import Foundation
import SwiftUI
import Testing
@testable import SquatUI

/// T4.5: the finishing watchdog. Foreground `.finishing` with no writer event for `CaptureTimeouts.writerFinish`
/// gives the writer up; the background keeps the background-task expiry behaviour.
@MainActor
@Suite("RecordingModel finishing watchdog (T4.5)", .timeLimit(.minutes(1)))
struct RecordingModelFinishWatchdogTests {
    @Test func writerFinishTimeoutIsFifteenSeconds() {
        #expect(CaptureTimeouts.writerFinish == 15)
    }

    @Test func foregroundFinishingWithNoWriterEventGivesUpAfterTheTimeout() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        #expect(h.model.phase == .finishing(interrupted: false, destination: url))
        let stopped = h.clock.now
        await h.tick(to: stopped + 14.99)
        #expect(h.model.phase == .finishing(interrupted: false, destination: url), "not yet")
        #expect(!h.camera.cancelledURLs.contains(url))
        await h.tick(to: stopped + 15)
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
        h.model.handle(.writerFinished(url, duration: 30))  // too late
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.recorded.isEmpty)
    }

    @Test func aWriterThatFinishesInTimeIsNotCancelled() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        let stopped = h.clock.now
        await h.tick(to: stopped + 14)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .finished(url))
        await h.tick(to: stopped + 40)
        #expect(h.model.phase == .finished(url))
        #expect(!h.camera.cancelledURLs.contains(url))
        #expect(!h.discarded.contains(url))
        #expect(h.recorded == [url])
    }

    @Test func backgroundFinishingIsNotKilledByTheForegroundWatchdog() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.scenePhaseChanged(.background)
        let stopped = h.clock.now
        await h.tick(to: stopped + CaptureTimeouts.writerFinish + 30)
        guard case .finishing = h.model.phase else {
            Issue.record("background must keep waiting for the writer / task expiry, got \(h.model.phase)")
            return
        }
        #expect(!h.camera.cancelledURLs.contains(url))
        h.background.expireAll()  // the existing expiry path still works
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.background.isBalanced)
    }

    @Test func aLongRecordingGetsAFullTimeoutFromTheStop() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        await h.tick(to: h.clock.now + 100)  // recording far longer than the timeout: no finishing deadline yet
        h.model.stop()
        let stopped = h.clock.now
        await h.tick(to: stopped + 14.99)
        #expect(h.model.phase == .finishing(interrupted: false, destination: url))
        await h.tick(to: stopped + 15)
        #expect(h.model.phase == .failed(.writerFailed))
    }
}
