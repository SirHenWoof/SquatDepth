import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

/// M5 C9: `RecordingModel` interruptions (capture + scene), background tasks, thermal, the framing guide and close.
@MainActor
@Suite("RecordingModel interruptions, guide, close (C9)", .timeLimit(.minutes(1)))
struct RecordingModelInterruptionTests {
    // MARK: Interruptions while recording

    @Test func captureInterruptionWhileRecordingStopsAtOnceInsideABackgroundTask() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .finishing(interrupted: true, destination: url))
        #expect(h.camera.stopRecordingCount == 1, "stopped at once")
        #expect(h.background.begun.count == 1, "finish runs inside a background task")
        #expect(h.background.outstanding.count == 1, "held until the writer is done")
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .interrupted(clip: url))
        #expect(h.background.isBalanced, "ended when the writer finished")
        #expect(h.recorded.isEmpty, "an interrupted clip is only handed over on request")
    }

    @Test func backgroundingWhileRecordingStopsAtOnceInsideABackgroundTask() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.scenePhaseChanged(.background)
        #expect(h.model.phase == .finishing(interrupted: true, destination: url))
        #expect(h.camera.stopRecordingCount == 1)
        #expect(h.background.begun.count == 1)
        h.model.scenePhaseChanged(.active)  // back while still finishing: the writer still decides
        #expect(h.model.phase == .finishing(interrupted: true, destination: url))
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .interrupted(clip: url))
        #expect(h.background.isBalanced)
    }

    @Test func inactiveSceneIsNotBackgrounded() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.scenePhaseChanged(.inactive)  // Control Center, notification pull-down
        #expect(h.model.phase == .recording(elapsed: 0, destination: url))
        #expect(h.camera.stopRecordingCount == 0)
        #expect(h.background.begun.isEmpty)
        h.model.scenePhaseChanged(.active)
        #expect(h.model.phase == .recording(elapsed: 0, destination: url))
    }

    @Test func inactiveSceneDuringThePreviewAndCountdownIsIgnored() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.scenePhaseChanged(.inactive)
        #expect(h.model.phase == .previewing)
        h.model.startCountdown()
        h.model.scenePhaseChanged(.inactive)
        #expect(h.model.phase == .countdown(remaining: 5))
    }

    @Test func overlappingSourcesWhileRecordingStopOnceAndBeginOneTask() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.interruptionBegan)
        h.model.scenePhaseChanged(.background)
        h.model.handle(.interruptionEnded)
        #expect(h.camera.stopRecordingCount == 1)
        #expect(h.background.begun.count == 1)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .interrupted(clip: url))
        #expect(h.background.isBalanced)
    }

    @Test func analyzeWhatWasRecordedHandsTheClipOverExactlyOnce() async throws {
        let h = RecorderHarness()
        let url = try await h.interruptedClip()
        #expect(h.model.phase == .interrupted(clip: url))
        h.model.analyzeInterrupted()
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
        h.model.analyzeInterrupted()
        h.model.close()
        #expect(h.recorded == [url], "onRecorded exactly once")
        #expect(!h.discarded.contains(url), "a handed-over clip is never discarded")
    }

    @Test func tooShortInterruptedClipIsDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.interruptedClip(duration: 0.5)
        #expect(h.model.phase == .interrupted(clip: nil))
        #expect(h.discarded.contains(url))
        h.model.analyzeInterrupted()
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    @Test func discardAfterAnInterruptionDeletesTheClipAndReturnsToThePreview() async throws {
        let h = RecorderHarness()
        let url = try await h.interruptedClip()
        h.camera.isSessionRunning = true
        h.model.discard()
        #expect(h.discarded == [url])
        #expect(h.model.phase == .previewing, "configured sent at once: the session is running")
        #expect(h.recorded.isEmpty)
    }

    @Test func discardWithAStoppedSessionReconfiguresAndWaitsForConfigured() async throws {
        let h = RecorderHarness()
        _ = try await h.interruptedClip()
        h.camera.isSessionRunning = false
        h.camera.clearCalls()
        h.model.discard()
        #expect(h.model.phase == .configuring)
        #expect(h.camera.calls.contains(.configure(.front)))
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
    }

    // MARK: Background task expiry

    @Test func expiryCancelsTheWriterDiscardsAndEndsTheTask() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.scenePhaseChanged(.background)
        h.background.expireAll()
        #expect(h.camera.cancelledURLs.contains(url), "expiration handler cancels the writer")
        #expect(h.discarded.contains(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.background.isBalanced, "ended exactly once on expiry")
        h.model.handle(.writerFinished(url, duration: 30))  // too late
        h.model.handle(.writerFailed(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.background.isBalanced, "no second end")
        #expect(h.recorded.isEmpty)
    }

    @Test func writerFailedAfterAnInterruptionEndsTheTask() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.interruptionBegan)
        h.model.handle(.writerFailed(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.discarded.contains(url))
        #expect(h.background.isBalanced)
    }

    @Test func closeWhileFinishingAnInterruptedClipEndsTheTaskAndDiscards() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.interruptionBegan)
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.background.isBalanced)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .closed)
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    // MARK: Interruptions before recording

    @Test func overlappingCaptureAndBackgroundAreCombinedBeforeResuming() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .previewInterrupted)
        h.model.scenePhaseChanged(.background)
        h.model.handle(.interruptionEnded)
        #expect(h.model.phase == .previewInterrupted, "still in the background")
        h.model.scenePhaseChanged(.inactive)
        #expect(h.model.phase == .previewInterrupted, ".inactive does not end backgrounding")
        h.model.scenePhaseChanged(.active)
        #expect(h.model.phase == .previewing)
    }

    @Test func backgroundThenCaptureInterruptionWaitsForBoth() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.scenePhaseChanged(.background)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.interruptionBegan)
        h.model.scenePhaseChanged(.active)
        #expect(h.model.phase == .previewInterrupted, "the capture interruption is still on")
        h.model.handle(.interruptionEnded)
        #expect(h.model.phase == .previewing)
    }

    @Test func interruptionDuringTheCountdownBacksOutWithoutRecording() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()
        try await h.tickDown(to: 3)
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.interruptionEnded)
        #expect(h.model.phase == .previewing)
        #expect(h.camera.startRecordingURLs.isEmpty)
        #expect(h.background.begun.isEmpty)
    }

    @Test func interruptionWhileConfiguringResumesWhenTheSessionRuns() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.configured)  // absorbed
        h.camera.isSessionRunning = true
        h.model.handle(.interruptionEnded)
        #expect(h.model.phase == .previewing)
    }

    @Test func interruptionWhileConfiguringFailsWhenTheSessionIsNotRunning() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.handle(.interruptionBegan)
        h.camera.isSessionRunning = false
        h.model.handle(.interruptionEnded)
        #expect(h.model.phase == .failed(.configurationFailed))
    }

    // MARK: Thermal

    @Test func guideIntervalFollowsRecordingAndThermalState() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        #expect(h.model.guideInterval == LiveFrameGate.previewInterval)
        h.model.handle(.thermal(.serious))
        #expect(h.model.guideInterval == LiveFrameGate.thermalSeriousInterval, "2 Hz under serious")
        #expect(h.model.isGuideActive)
        h.model.handle(.thermal(.nominal))
        #expect(h.model.guideInterval == LiveFrameGate.previewInterval)
        _ = try await h.recording()
        #expect(h.model.guideInterval == LiveFrameGate.recordingInterval)
        h.model.handle(.thermal(.serious))
        #expect(h.model.guideInterval == LiveFrameGate.thermalSeriousInterval)
    }

    @Test func criticalStopsTheGuideButNotTheRecording() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.thermal(.critical))
        #expect(!h.model.isGuideActive)
        #expect(h.model.phase == .recording(elapsed: 0, destination: url))
        #expect(h.camera.stopRecordingCount == 0)
        let before = h.model.guideStatus
        for obs in Self.noPersonObservations { h.model.handle(obs) }
        #expect(h.model.guideStatus == before, "observations ignored while the guide is stopped")
        h.model.handle(.thermal(.fair))
        #expect(h.model.isGuideActive, "the guide resumes once the pressure drops")
    }

    @Test func shutdownFinalizesTheClip() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.thermal(.shutdown))
        #expect(h.model.phase == .finishing(interrupted: false, destination: url))
        #expect(h.camera.stopRecordingCount == 1)
        h.model.handle(.writerFinished(url, duration: 40))
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
        #expect(h.background.isBalanced)
    }

    // MARK: Framing guide

    /// 10 s with nobody in view at 4 Hz: long enough to raise `.noPerson` under the default configuration.
    static let noPersonObservations: [FramingObservation] = (0...40).map {
        FramingObservation(time: 100 + Double($0) * 0.25, personCount: 0)
    }

    /// What a fresh `FramingGuide` shows after `observations`.
    static func expectedStatus(_ observations: [FramingObservation]) -> FramingStatus {
        var guide = FramingGuide()
        var status = FramingStatus.waiting
        for obs in observations { status = guide.update(obs) }
        return status
    }

    @Test func guideStatusFollowsObservations() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        #expect(h.model.guideStatus == .waiting)
        let expected = Self.expectedStatus(Self.noPersonObservations)
        try #require(expected == .issue(.noPerson), "fixture precondition")
        for obs in Self.noPersonObservations { h.model.handle(obs) }
        #expect(h.model.guideStatus == expected)
    }

    @Test func guideStatusFollowsTheObservationStream() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        let expected = Self.expectedStatus(Self.noPersonObservations)
        for obs in Self.noPersonObservations { h.camera.send(obs) }
        await waitUntil("guide status from the stream") { h.model.guideStatus == expected }
        #expect(h.model.guideStatus == expected)
    }

    @Test func observationsAfterCloseAreIgnored() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.close()
        for obs in Self.noPersonObservations { h.model.handle(obs) }
        #expect(h.model.guideStatus == .waiting)
    }

    // MARK: Close

    @Test func closeWhileRecordingCancelsAndDiscardsTheClip() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.camera.count(.stopPreview) >= 1, "the camera is released")
        #expect(h.background.isBalanced)
        #expect(!h.model.isBusy)
        h.model.handle(.writerFinished(url, duration: 30))
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .closed, "everything after close is ignored")
        #expect(h.recorded.isEmpty)
    }

    @Test func closeAtCountdownZeroCancelsTheRequestedWriter() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.close()
        #expect(h.model.phase == .closed)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .closed)
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
    }

    @Test func closeAfterAnInterruptionDiscardsTheClip() async throws {
        let h = RecorderHarness()
        let url = try await h.interruptedClip()
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
    }

    @Test func closeFromThePreviewStopsTheCamera() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.close()
        #expect(h.model.phase == .closed)
        #expect(h.camera.count(.stopPreview) == 1)
        #expect(h.discarded.isEmpty)
        #expect(h.background.begun.isEmpty)
    }

    @Test func closeDuringTheCountdownNeverStartsAWriter() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.countdownLength = .three
        h.model.startCountdown()
        h.model.close()
        // Ticks after close must not start anything. Best effort (a negative cannot be awaited): a second model counting
        // down on the main actor gives any still-running tick consumer of `h` time to misbehave first.
        for _ in 0..<5 { h.clock.advance(by: 1) }
        let probe = RecorderHarness()
        try await probe.previewing()
        probe.model.countdownLength = .three
        probe.model.startCountdown()
        try await probe.tickDown(to: 0)
        await Task.yield()
        #expect(h.model.phase == .closed)
        #expect(h.camera.startRecordingURLs.isEmpty)
        #expect(h.importer.recordingDestinations.isEmpty)
    }
}
