import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// M5 C9: `RecordingModel` over fakes (camera, permission, store, storage, background tasks, clock).
/// Permission, countdown, limits, writer events, output (`onRecorded`), retry/discard, stale writers, isBusy.
/// Interruptions, background tasks, thermal, the guide and close: RecordingModelInterruptionTests.
@MainActor
@Suite("RecordingModel (C9)", .timeLimit(.minutes(1)))
struct RecordingModelTests {
    // MARK: Permission

    @Test func authorizedConfiguresTheFrontCameraWithoutAsking() async {
        let h = RecorderHarness(status: .authorized)
        #expect(h.model.phase == .checkingPermission)
        await h.model.prepare()
        #expect(h.model.phase == .configuring)
        #expect(h.authorizer.requests == 0)
        #expect(h.camera.calls.first == .configure(.front), "D1: front camera first")
        #expect(h.camera.count(.startPreview) == 1)
        let configure = h.camera.calls.firstIndex(of: .configure(.front))
        let preview = h.camera.calls.firstIndex(of: .startPreview)
        if let configure, let preview { #expect(configure < preview, "configure, then start the preview") }
    }

    @Test func notDeterminedAsksExactlyOnceAndGrantConfigures() async {
        let h = RecorderHarness(status: .notDetermined, grant: true)
        await h.model.prepare()
        #expect(h.authorizer.requests == 1)
        #expect(h.model.phase == .configuring)
    }

    @Test func notDeterminedRefusedIsDeniedOffersSettingsAndImport() async {
        let h = RecorderHarness(status: .notDetermined, grant: false)
        await h.model.prepare()
        #expect(h.authorizer.requests == 1)
        #expect(h.model.phase == .permissionDenied)
        #expect(h.model.offersSettings)
        #expect(h.model.offersImport)
        #expect(h.camera.calls.isEmpty, "no camera without permission")
    }

    @Test func permissionIsRequestedOnlyOnceEvenWhenPreparedTwice() async {
        let h = RecorderHarness(status: .notDetermined, grant: false)
        await h.model.prepare()
        await h.model.prepare()
        #expect(h.authorizer.requests == 1)
        #expect(h.model.phase == .permissionDenied)
    }

    @Test func deniedDoesNotAsk() async {
        let h = RecorderHarness(status: .denied)
        await h.model.prepare()
        #expect(h.authorizer.requests == 0)
        #expect(h.model.phase == .permissionDenied)
        #expect(h.model.offersSettings)
        #expect(h.model.offersImport)
    }

    @Test func restrictedOffersImportButNotSettings() async {
        let h = RecorderHarness(status: .restricted)
        await h.model.prepare()
        #expect(h.authorizer.requests == 0)
        #expect(h.model.phase == .permissionRestricted)
        #expect(!h.model.offersSettings, "Settings cannot lift a restriction")
        #expect(h.model.offersImport)
        #expect(h.camera.calls.isEmpty)
    }

    @Test func previewingOffersNeitherSettingsNorImport() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        #expect(!h.model.offersSettings)
        #expect(!h.model.offersImport)
    }

    @Test func configuredArrivesThroughTheEventStream() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.camera.send(.configured)
        await waitUntil("previewing") { h.model.phase == .previewing }
        #expect(h.model.phase == .previewing)
    }

    @Test func writerEventsArriveThroughTheEventStreamWithTheirURL() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.camera.send(.recordingStarted(url))
        await waitUntil("recording") { h.model.phase == .recording(elapsed: 0, destination: url) }
        h.model.stop()
        h.camera.send(.writerFinished(url, duration: 30))
        await waitUntil("finished") { h.model.phase == .finished(url) }
        #expect(h.recorded == [url])
    }

    // MARK: Countdown

    @Test func countdownDefaultsToFiveSeconds() async throws {
        let h = RecorderHarness()
        #expect(h.model.countdownLength == .five)
        try await h.previewing()
        h.model.startCountdown()
        #expect(h.model.phase == .countdown(remaining: 5))
    }

    @Test(arguments: [CountdownLength.three, .five, .ten])
    func countdownTicksOncePerSecondThenStartsTheWriterAtZero(length: CountdownLength) async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.countdownLength = length
        h.model.startCountdown()
        #expect(h.model.phase == .countdown(remaining: length.seconds))
        try await h.tickDown(to: 1)
        #expect(h.camera.startRecordingURLs.isEmpty, "nothing starts before 0")
        #expect(h.importer.recordingDestinations.isEmpty)
        try await h.tickDown(to: 0)
        #expect(h.importer.recordingDestinations == [h.rec(1)], "one destination at 0")
        #expect(h.camera.startRecordingURLs == [h.rec(1)], "startRecording(to:) the fresh destination, once")
    }

    @Test func startCountdownOutsidePreviewIsIgnored() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.startCountdown()
        #expect(h.model.phase == .configuring)
    }

    @Test func cancelledCountdownRestartsFromTheFullLength() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()
        try await h.tickDown(to: 4)
        h.model.cancelCountdown()
        #expect(h.model.phase == .previewing)
        h.model.startCountdown()
        #expect(h.model.phase == .countdown(remaining: 5))
        try await h.tickDown(to: 0)  // one step per second, counted from the second Start
        #expect(h.camera.startRecordingURLs == [h.rec(1)])
    }

    @Test func stopDuringTheCountdownReturnsToThePreview() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.startCountdown()
        try await h.tickDown(to: 2)
        h.model.stop()
        #expect(h.model.phase == .previewing)
        #expect(h.camera.startRecordingURLs.isEmpty)
    }

    // MARK: Stop / interruption at countdown(0)

    @Test func stopAtZeroThenALateRecordingStartedIsCancelledAndDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.stop()
        #expect(h.model.phase == .previewing)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .previewing, "late recordingStarted is ignored")
        #expect(h.camera.cancelledURLs.contains(url), "that writer is cancelled")
        #expect(h.discarded.contains(url), "its destination is discarded")
        #expect(h.recorded.isEmpty)
    }

    @Test func interruptionAtZeroThenALateRecordingStartedIsCancelledAndDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.handle(.interruptionBegan)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .previewInterrupted)
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
    }

    @Test func backgroundAtZeroThenALateRecordingStartedIsCancelledAndDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.model.scenePhaseChanged(.background)
        #expect(h.model.phase == .previewInterrupted)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .previewInterrupted)
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
    }

    @Test func aLateFirstWriterNeverCancelsTheSecond() async throws {
        let h = RecorderHarness()
        let first = try await h.atCountdownZero()
        h.model.stop()
        let second = try await h.atCountdownZero()
        #expect(second == h.rec(2))
        h.model.handle(.recordingStarted(first))
        #expect(h.model.phase == .countdown(remaining: 0), "still waiting for the second writer")
        #expect(h.camera.cancelledURLs.contains(first))
        #expect(!h.camera.cancelledURLs.contains(second))
        #expect(!h.discarded.contains(second))
        h.model.handle(.recordingStarted(second))
        #expect(h.model.phase == .recording(elapsed: 0, destination: second))
    }

    // MARK: Storage

    @Test func lowSpaceBeforeStartingFailsWithLowStorage() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.model.startCountdown()
        #expect(h.model.phase == .failed(.lowStorage))
        #expect(h.importer.recordingDestinations.isEmpty)
    }

    @Test func exactlyTheReserveMayStart() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.storage.free = h.limits.freeSpaceReserveBytes
        h.model.startCountdown()
        #expect(h.model.phase == .countdown(remaining: 5))
    }

    @Test func destinationFailureIsAWriterFailure() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.importer.recordingDestinationError = VideoImportError.copyFailed
        h.model.startCountdown()
        try await h.tickDown(to: 1)
        h.clock.advance(by: 1)
        await waitUntil("failed") { h.model.phase.failure != nil }
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.camera.startRecordingURLs.isEmpty)
    }

    @Test func destinationFailureWithLowSpaceIsLowStorage() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.importer.recordingDestinationError = VideoImportError.copyFailed
        h.model.startCountdown()
        try await h.tickDown(to: 1)
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.clock.advance(by: 1)
        await waitUntil("failed") { h.model.phase.failure != nil }
        #expect(h.model.phase == .failed(.lowStorage))
        #expect(h.camera.startRecordingURLs.isEmpty)
    }

    @Test func lowSpaceMidRecordingIsANormalFinish() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.clock.advance(by: 1)
        await waitUntil("finishing") { h.model.phase == .finishing(interrupted: false, destination: url) }
        #expect(h.model.phase == .finishing(interrupted: false, destination: url), "limitReached, never .failed(.lowStorage)")
        #expect(h.camera.stopRecordingCount == 1)
        #expect(!h.discarded.contains(url))
        h.model.handle(.writerFinished(url, duration: 31))
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
        #expect(h.background.isBalanced)
    }

    @Test func lowSpaceWhenTheWriterStartsFinishesAtOnce() async throws {
        let h = RecorderHarness()
        let url = try await h.atCountdownZero()
        h.storage.free = h.limits.freeSpaceReserveBytes - 1
        h.model.handle(.recordingStarted(url))
        #expect(h.model.phase == .finishing(interrupted: false, destination: url), "re-checked after recordingStarted")
        #expect(h.camera.stopRecordingCount == 1)
    }

    // MARK: Duration limits

    @Test func warningAndAutoStopBoundaries() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        let start = h.clock.now  // recordingStarted was handled at this time
        func elapsed(_ value: TimeInterval) async {
            h.clock.advance(to: start + value)
            await waitUntil("elapsed \(value)") {
                guard let e = h.model.phase.recordingElapsed else { return false }
                return abs(e - value) < 1e-6
            }
        }
        await elapsed(1)
        #expect(!h.model.showsLimitWarning)
        await elapsed(269.9)
        #expect(!h.model.showsLimitWarning, "no warning before 270 s")
        await elapsed(270)
        #expect(h.model.showsLimitWarning, "warning from 270 s")
        await elapsed(299.9)
        #expect(h.model.showsLimitWarning)
        #expect(h.camera.stopRecordingCount == 0, "still recording just under 300 s")
        h.clock.advance(to: start + 300)
        await waitUntil("auto-stop") { h.model.phase == .finishing(interrupted: false, destination: url) }
        #expect(h.camera.stopRecordingCount == 1, "auto-stop at 300 s")
        #expect(!h.model.showsLimitWarning, "no warning once stopped")
        #expect(h.camera.startRecordingURLs == [url], "ticks never start a second writer")
        h.model.handle(.writerFinished(url, duration: 300))
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
    }

    @Test func elapsedIsMeasuredFromTheWriterStartNotFromStart() async throws {
        let h = RecorderHarness()
        _ = try await h.atCountdownZero()
        h.clock.advance(by: 0.4)  // the writer takes a moment to deliver its first frame
        await Task.yield()
        let start = h.clock.now
        let url = try #require(h.camera.startRecordingURLs.last)
        h.model.handle(.recordingStarted(url))
        h.clock.advance(to: start + 10)
        await waitUntil("elapsed 10") {
            guard let e = h.model.phase.recordingElapsed else { return false }
            return abs(e - 10) < 1e-6
        }
        #expect(h.model.phase.recordingElapsed.map { abs($0 - 10) < 1e-6 } == true)
    }

    // MARK: Writer events

    @Test func stopThenWriterFinishedHandsTheClipOverExactlyOnce() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        #expect(h.model.phase == .finishing(interrupted: false, destination: url))
        #expect(h.camera.stopRecordingCount == 1)
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
        h.model.handle(.writerFinished(url, duration: 30))
        h.model.analyzeInterrupted()
        #expect(h.recorded == [url], "onRecorded exactly once")
        #expect(h.discarded.isEmpty, "a handed-over clip is not discarded")
        #expect(h.background.isBalanced)
        #expect(!h.model.isBusy)
    }

    @Test func tooShortClipFailsAndIsDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.handle(.writerFinished(url, duration: 1.9))
        #expect(h.model.phase == .failed(.tooShort))
        #expect(h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    @Test func exactlyTwoSecondsIsKept() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.handle(.writerFinished(url, duration: 2))
        #expect(h.model.phase == .finished(url))
        #expect(h.recorded == [url])
    }

    @Test func deadWriterFailsAtOnceAndIsCancelledAndDiscarded() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.writerStopped(url))
        #expect(h.model.phase == .failed(.writerFailed), "never .cameraUnavailable for a writer death")
        #expect(h.camera.cancelledURLs.contains(url))
        #expect(h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    @Test func writerFailedWhileFinishingFailsAndDiscards() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.stop()
        h.model.handle(.writerFailed(url))
        #expect(h.model.phase == .failed(.writerFailed))
        #expect(h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
        #expect(h.background.isBalanced)
    }

    @Test func foreignWriterEventsWhileRecordingChangeNothing() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        let other = URL(fileURLWithPath: "/fake/imports/rec-99/recording.mov")
        h.model.handle(.writerStopped(other))
        h.model.handle(.writerFailed(other))
        h.model.handle(.writerFinished(other, duration: 30))
        #expect(h.model.phase == .recording(elapsed: 0, destination: url))
        #expect(!h.camera.cancelledURLs.contains(url))
        #expect(!h.discarded.contains(url))
        #expect(h.recorded.isEmpty)
    }

    @Test func runtimeErrorWhileRecordingKeepsWhatWasWritten() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .finishing(interrupted: true, destination: url))
        #expect(h.camera.stopRecordingCount == 1)
        h.model.handle(.writerFinished(url, duration: 20))
        #expect(h.model.phase == .interrupted(clip: url))
        #expect(h.background.isBalanced)
    }

    @Test func runtimeErrorWhileConfiguringIsAConfigurationFailure() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.configurationFailed))
    }

    @Test func runtimeErrorWhilePreviewingIsCameraUnavailable() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.cameraUnavailable))
    }

    // MARK: Retry / discard

    @Test func retryWithARunningSessionReturnsToThePreviewAtOnce() async throws {
        let h = RecorderHarness()
        let url = try await h.recording()
        h.model.handle(.writerStopped(url))
        h.camera.isSessionRunning = true
        h.model.retry()
        #expect(h.model.phase == .previewing, "configuring, then configured at once")
    }

    @Test func retryWithAStoppedSessionReconfiguresAndWaitsForConfigured() async {
        let h = RecorderHarness()
        await h.model.prepare()
        h.model.handle(.runtimeError)
        h.camera.isSessionRunning = false
        h.camera.clearCalls()
        h.model.retry()
        #expect(h.model.phase == .configuring)
        #expect(h.camera.calls.contains(.configure(.front)))
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
    }

    @Test func staleWriterEventsAfterARetryAreIgnored() async throws {
        let h = RecorderHarness()
        let first = try await h.recording()
        h.model.handle(.writerStopped(first))
        h.model.retry()
        try #require(h.model.phase == .previewing)
        let second = try await h.recording()
        #expect(second == h.rec(2))
        h.model.handle(.writerFinished(first, duration: 30))
        h.model.handle(.writerStopped(first))
        h.model.handle(.writerFailed(first))
        #expect(h.model.phase == .recording(elapsed: 0, destination: second))
        #expect(h.recorded.isEmpty, "a stale writerFinished is never handed over")
        #expect(!h.discarded.contains(second))
        #expect(!h.camera.cancelledURLs.contains(second))
        h.model.stop()
        h.model.handle(.writerFinished(second, duration: 30))
        #expect(h.model.phase == .finished(second))
        #expect(h.recorded == [second])
    }

    // MARK: Camera switch

    @Test func switchCameraReconfiguresOnlyFromThePreview() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        #expect(h.model.cameraPosition == .front)
        h.model.switchCamera()
        #expect(h.model.cameraPosition == .back)
        #expect(h.camera.calls.last == .configure(.back))
        _ = try await h.recording()
        h.camera.clearCalls()
        h.model.switchCamera()
        #expect(h.model.cameraPosition == .back, "no switching while recording")
        #expect(h.camera.calls.isEmpty)
    }

    // MARK: isBusy

    @Test func isBusyFromConfiguringThroughFinishing() async throws {
        let h = RecorderHarness()
        #expect(!h.model.isBusy, "checking permission")
        await h.model.prepare()
        #expect(h.model.isBusy, "configuring")
        h.model.handle(.configured)
        #expect(h.model.isBusy, "previewing")
        h.model.startCountdown()
        #expect(h.model.isBusy, "countdown")
        try await h.tickDown(to: 0)
        let url = try #require(h.camera.startRecordingURLs.last)
        h.model.handle(.recordingStarted(url))
        #expect(h.model.isBusy, "recording")
        h.model.stop()
        #expect(h.model.isBusy, "finishing")
        h.model.handle(.writerFinished(url, duration: 30))
        #expect(!h.model.isBusy, "finished")
    }
}

// MARK: - C13 model tweak: a failed camera switch reverts `cameraPosition`
//
// CONTRACT: a `runtimeError` that arrives after `switchCamera()` and before the camera's next `.configured` means the
// switch failed: `cameraPosition` goes back to the camera that was working, so Retry reconfigures THAT camera
// (always calling `configure(position:)` with it, even when the session reports running, because the controller's
// last configure was the failed camera). A `runtimeError` after the switch was confirmed by `.configured` changes
// nothing about the position. FAILING FIRST: the model does not revert yet.

extension RecordingModelTests {
    @Test func aFailedSwitchToTheBackCameraRevertsToTheFront() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        try #require(h.model.cameraPosition == .back, "setup")
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.cameraUnavailable))
        #expect(h.model.cameraPosition == .front, "back to the camera that worked")
    }

    @Test func retryAfterAFailedSwitchReconfiguresTheWorkingCamera() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.handle(.runtimeError)
        h.camera.isSessionRunning = false
        h.camera.clearCalls()
        h.model.retry()
        #expect(h.camera.calls.contains(.configure(.front)))
        #expect(!h.camera.calls.contains(.configure(.back)), "never the camera that just failed")
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
        #expect(h.model.cameraPosition == .front)
    }

    @Test func retryAfterAFailedSwitchReconfiguresEvenIfTheSessionReportsRunning() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.handle(.runtimeError)
        h.camera.isSessionRunning = true
        h.camera.clearCalls()
        h.model.retry()
        #expect(h.camera.calls.contains(.configure(.front)),
                "the controller was last configured for the failed camera: set the working one up again")
        h.model.handle(.configured)
        #expect(h.model.phase == .previewing)
    }

    @Test func aFailedSwitchBackToTheFrontRevertsToTheBack() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.handle(.configured)  // the back camera works
        try #require(h.model.cameraPosition == .back && h.model.phase == .previewing, "setup")
        h.model.switchCamera()
        try #require(h.model.cameraPosition == .front, "setup")
        h.model.handle(.runtimeError)
        #expect(h.model.cameraPosition == .back)
    }

    @Test func aRuntimeErrorAfterAConfirmedSwitchKeepsThePosition() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.handle(.configured)
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.cameraUnavailable))
        #expect(h.model.cameraPosition == .back, "the switch had succeeded; this failure is not the switch's")
    }

    @Test func aRuntimeErrorWithoutASwitchKeepsTheFront() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.handle(.runtimeError)
        #expect(h.model.cameraPosition == .front)
    }
}

// MARK: - T4.6 rapid double switch: A -> B -> A, the second switch fails

extension RecordingModelTests {
    @Test func aRapidDoubleSwitchWhoseSecondSwitchFailsRevertsToTheLastConfirmedCamera() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()  // front -> back, unconfirmed
        h.model.switchCamera()  // back -> front, still before any .configured
        try #require(h.model.cameraPosition == .front, "setup")
        h.model.handle(.runtimeError)
        #expect(h.model.phase == .failed(.cameraUnavailable))
        #expect(h.model.cameraPosition == .front, "the last confirmed camera")
        h.camera.isSessionRunning = true
        h.camera.clearCalls()
        h.model.retry()
        #expect(h.camera.calls.contains(.configure(.front)))
        #expect(!h.camera.calls.contains(.configure(.back)))
    }

    @Test func aRapidTripleSwitchThatFailsRevertsToTheLastConfirmedCamera() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.switchCamera()
        h.model.switchCamera()  // front -> back -> front -> back
        try #require(h.model.cameraPosition == .back, "setup")
        h.model.handle(.runtimeError)
        #expect(h.model.cameraPosition == .front, "the last confirmed camera, not the intermediate one")
    }

    @Test func aRapidDoubleSwitchFromTheBackRevertsToTheConfirmedBack() async throws {
        let h = RecorderHarness()
        try await h.previewing()
        h.model.switchCamera()
        h.model.handle(.configured)  // back confirmed
        h.model.switchCamera()
        h.model.switchCamera()  // back -> front -> back
        h.model.handle(.runtimeError)
        #expect(h.model.cameraPosition == .back)
    }
}
