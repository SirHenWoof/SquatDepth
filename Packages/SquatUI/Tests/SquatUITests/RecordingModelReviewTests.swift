import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

/// M5 C9, after the first review: writer failure before `recordingStarted` (+ the writer-start watchdog), hand-over
/// held while backgrounded, the guide rate reaching the camera (`setGuide`), and contract gaps 4a-4g.
@MainActor
@Suite("RecordingModel review fixes (C9)", .timeLimit(.minutes(1)))
struct RecordingModelReviewTests {
    typealias Guide = FakeCamera.GuideSetting

    // MARK: 1. Writer failure before recordingStarted

    @Test func writerFailedAtCountdownZeroFailsCancelsAndDiscards() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.handle(.writerFailed(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        h.model.handle(.recordingStarted(url))  // too late
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.recorded.isEmpty)
    }

    @Test func writerStoppedAtCountdownZeroFailsCancelsAndDiscards() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.handle(.writerStopped(url))
        #expect(h.model.phase == .failed(.writerFailed), "a writer death is never .cameraUnavailable")
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
    }

    @Test func foreignWriterFailureAtCountdownZeroIsIgnored() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        let other = URL(fileURLWithPath: "/fake/imports/rec-99/recording.mov")
        h.model.handle(.writerFailed(other))
        h.model.handle(.writerStopped(other))
        #expect(h.model.phase == .countdown(remaining: 0))
        #expect(!h.camera.cancelledURLs.contains(url))
        #expect(!h.discarded.contains(url))
    }

    @Test func writerStartTimeoutIsFiveSeconds() {
        #expect(CaptureTimeouts.writerStart == 5)
    }

    @Test func watchdogGivesUpOnAWriterThatNeverStarts() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        let zero = h.clock.now
        await h.tick(to: zero + CaptureTimeouts.writerStart - 0.01)
        #expect(h.model.phase == .countdown(remaining: 0), "not yet")
        #expect(!h.camera.cancelledURLs.contains(url))
        await h.tick(to: zero + CaptureTimeouts.writerStart)
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .failed(.writerFailed))
    }

    @Test func watchdogDoesNotFireWhenTheWriterStartsInTime() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        let zero = h.clock.now
        await h.tick(to: zero + CaptureTimeouts.writerStart - 0.1)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase.recordingElapsed != nil)
        await h.tick(to: zero + CaptureTimeouts.writerStart + 5)
        #expect(h.model.phase.recordingElapsed != nil, "still recording past the watchdog deadline")
        #expect(!h.camera.cancelledURLs.contains(url))
        #expect(!h.discarded.contains(url))
    }

    @Test func aStaleWatchdogNeverKillsTheNextAttempt() async throws {
        let h = RecorderHarness()
        _ = try await h.atCountdownZero()
        let firstZero = h.clock.now
        h.model.stop()
        let second = try await h.atCountdownZero()  // 5 more seconds: past the first attempt's deadline
        #expect(h.clock.now >= firstZero + CaptureTimeouts.writerStart)
        await h.tick(to: h.clock.now + CaptureTimeouts.writerStart - 0.1)
        #expect(h.model.phase == .countdown(remaining: 0))
        #expect(!h.camera.cancelledURLs.contains(second))
        h.model.handle(.recordingStarted(second))
        #expect(h.model.phase == .recording(elapsed: 0, destination: second))
    }

    // MARK: 2. Hand-over held while backgrounded

    @Test func handOverIsHeldWhileBackgroundedThenDeliveredOnceOnActive() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.scenePhaseChanged(.background)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .finished(url), "the phase still finishes")
        #expect(h.recorded.isEmpty, "held while in the background")
        #expect(h.background.isBalanced)
        h.model.scenePhaseChanged(.inactive)
        #expect(h.recorded.isEmpty, ".inactive is not foreground")
        h.model.scenePhaseChanged(.active)
        #expect(h.recorded == [url])
        h.model.scenePhaseChanged(.background)
        h.model.scenePhaseChanged(.active)
        #expect(h.recorded == [url], "exactly once")
        #expect(!h.discarded.contains(url))
    }

    @Test func handOverIsImmediateWhenBackActiveBeforeTheWriterFinishes() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.scenePhaseChanged(.background)
        h.model.scenePhaseChanged(.active)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.recorded == [url])
    }

    @Test func closeWhileTheHandOverIsHeldDiscardsTheClip() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.scenePhaseChanged(.background)
        h.model.handle(.writerFinished(url, duration: 30))
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.discarded.contains(url), "never handed over, so discarded")
        h.model.scenePhaseChanged(.active)
        #expect(h.recorded.isEmpty)
    }

    // MARK: 3. Guide rate reaches the camera

    @Test func guideSettingsFollowRecordingAndThermal() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.camera.clearGuideCalls()
        h.model.handle(.recordingStarted(url))
        h.model.handle(.thermal(.serious))
        h.model.handle(.thermal(.critical))
        h.model.handle(.thermal(.fair))
        h.model.handle(.thermal(.nominal))  // no change: no call
        h.model.stop()
        #expect(h.camera.guideCalls == [
            Guide(interval: LiveFrameGate.recordingInterval, isActive: true),
            Guide(interval: LiveFrameGate.thermalSeriousInterval, isActive: true),
            Guide(interval: LiveFrameGate.thermalSeriousInterval, isActive: false),
            Guide(interval: LiveFrameGate.recordingInterval, isActive: true),
            Guide(interval: LiveFrameGate.previewInterval, isActive: true),
        ])
    }

    @Test func guideSettingsDuringThePreview() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.camera.clearGuideCalls()
        h.model.handle(.thermal(.fair))  // same interval, still active: no call
        h.model.handle(.thermal(.serious))
        h.model.handle(.thermal(.shutdown))
        h.model.handle(.thermal(.nominal))
        #expect(h.camera.guideCalls == [
            Guide(interval: LiveFrameGate.thermalSeriousInterval, isActive: true),
            Guide(interval: LiveFrameGate.thermalSeriousInterval, isActive: false),
            Guide(interval: LiveFrameGate.previewInterval, isActive: true),
        ])
        #expect(h.camera.guideCalls.last == Guide(interval: h.model.guideInterval, isActive: h.model.isGuideActive))
    }

    // MARK: 4a. Backgrounding while a normal Stop / limit finish is in flight

    @Test func backgroundDuringANormalStopExpiryCancelsDiscardsAndBalances() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.scenePhaseChanged(.background)
        #expect(h.background.begun.count == 1)
        h.background.expireAll()
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.background.isBalanced)
        h.model.handle(.writerFinished(url, duration: 30))
        h.model.scenePhaseChanged(.active)
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    @Test func backgroundDuringALimitFinishBeginsOneTaskAndWriterFinishedEndsIt() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        await h.tick(to: h.clock.now + 1)
        #expect(h.model.phase == .finishing(interrupted: false, destination: url))
        h.model.scenePhaseChanged(.background)
        h.model.scenePhaseChanged(.active)
        h.model.scenePhaseChanged(.background)
        #expect(h.background.begun.count == 1, "one task for the one finishing writer")
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .finished(url))
        #expect(h.background.isBalanced)
    }

    // MARK: 4b. All sources end with the session not running

    @Test func resumingWithAStoppedSessionRestartsThePreviewAndWaitsForConfigured() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.interruptionBegan)
        h.camera.isSessionRunning = false
        h.camera.clearCalls()
        h.model.handle(.interruptionEnded)
        #expect(h.camera.calls.contains(.startPreview))
        #expect(h.model.phase == .previewInterrupted, "not until the camera says it runs")
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
    }

    @Test func configuredWhileASourceIsStillOnDoesNotResume() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.interruptionBegan)
        h.model.scenePhaseChanged(.background)
        h.camera.isSessionRunning = false
        h.model.handle(.interruptionEnded)
        h.model.handle(.configured)
        #expect(h.model.phase == .previewInterrupted, "still backgrounded")
        h.camera.clearCalls()
        h.model.scenePhaseChanged(.active)
        #expect(h.camera.calls.contains(.startPreview))
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
    }

    @Test func aNewInterruptionBeforeConfiguredCancelsTheResume() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.interruptionBegan)
        h.camera.isSessionRunning = false
        h.model.handle(.interruptionEnded)
        h.model.scenePhaseChanged(.background)
        h.model.handle(.configured)
        #expect(h.model.phase == .previewInterrupted)
    }

    // MARK: 4c. Close before the camera was ever set up

    @Test func closeFromPermissionDeniedNeverStopsThePreview() async {
        let h = RecorderHarness(status: .denied)
        await h.model.prepare()
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.camera.calls.isEmpty)
    }

    @Test func closeFromPermissionRestrictedNeverStopsThePreview() async {
        let h = RecorderHarness(status: .restricted)
        await h.model.prepare()
        h.model.close()
        #expect(h.camera.calls.isEmpty)
    }

    @Test func closeBeforePrepareNeverTouchesTheCamera() {
        let h = RecorderHarness()
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.camera.calls.isEmpty)
    }

    // MARK: 4d. runtimeError at countdown(0)

    @Test func runtimeErrorAtCountdownZeroCancelsAndDiscardsTheAwaitedWriter() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.cameraUnavailable))
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .failed(.cameraUnavailable))
    }

    // MARK: 4e. runtimeError after an interruption during configuring

    @Test func runtimeErrorAfterAnInterruptionDuringConfiguringIsAConfigurationFailure() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.configurationFailed))
    }

    // MARK: 4f. One tick subscription for the model's lifetime

    @Test func ticksAreSubscribedExactlyOnce() async {
        let h = RecorderHarness()
        await h.model.prepare()
        await h.model.prepare()
        h.model.handle(.configured)
        h.model.handle(.runtimeError)
        h.camera.isSessionRunning = false
        h.model.retry()
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
        #expect(h.clock.subscriptions == 1)
    }

    // MARK: 4g. Close while the permission prompt is up

    @Test func closeWhileThePermissionPromptIsUpStaysClosed() async {
        let h = RecorderHarness(status: .notDetermined, grant: true, holdPermission: true)
        let model = h.model
        let preparing = Task { await model.prepare() }
        await h.authorizer.waitForRequest()
        h.model.close()
        h.authorizer.release()
        await preparing.value
        #expect(h.model.phase == .closed)
        #expect(h.camera.calls.isEmpty, "no configure, no preview, no stopPreview")
        #expect(h.authorizer.requests == 1)
    }
}
