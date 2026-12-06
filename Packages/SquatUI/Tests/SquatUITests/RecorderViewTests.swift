import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Milestone 5, task C12: RecorderView, FramingBanner, PermissionDeniedView, CameraPreview.
//
// CONTRACT (pure seams on the views, PersonPickerView-style; no camera runs; the model is fake-backed via
// RecorderHarness and walked to each phase by RecorderPhases)
//  * `RecorderView(model:preview:settingsURL:openURL:onClose:)`. `screen` mirrors `model.phase` 1:1 (`Screen`).
//  * Preview (previewing): `showsCameraPreview`, `showsFramingBanner`, `banner == FramingBanner(presentation:
//    framing)`, `framing == FramingFormatter.present(model.guideStatus)`; `showsRecordButton`, `isRecordEnabled`
//    ALWAYS true while previewing whatever the guide status (D4), false in every other phase
//    (`isRecordEnabled(phase:guideStatus:)` is the pure form); record a11y label/hint/value =
//    `Copy.recordButton` / `Copy.recordHint` / `Copy.recordButtonValue(countdownSeconds: model.countdownLength.seconds)`.
//    Camera switch (`Copy.switchCamera`/`Copy.switchCameraHint`) and the countdown picker
//    (`countdownOptions == [.three, .five, .ten]`, labels `Copy.countdownOption(n)`, picker label
//    `Copy.countdownLengthLabel`, `selectedCountdown == model.countdownLength`) enabled only while previewing.
//  * Countdown(n): `countdownText == "\(n)"` and `countdownAccessibilityLabel == Copy.countdownLabel(n)` for n >= 1,
//    both nil at 0 and outside the countdown. Stop button: label `Copy.cancel`, hint `Copy.cancelCountdownHint`;
//    `stopOrCancel()` -> `model.stop()` (back to previewing). `usesScaleAnimation(reduceMotion:)` == !reduceMotion.
//  * Recording: `elapsedText == FramingFormatter.formatElapsed(e)`, `elapsedAccessibilityLabel ==
//    Copy.recordingElapsedLabel`, `elapsedAccessibilityValue == Copy.spokenDuration(e)` (nil outside recording);
//    `limitWarningText == Copy.recordingTimeWarning` iff `model.showsLimitWarning`; Stop: `Copy.stopButton` /
//    `Copy.stopHint`, `stopOrCancel()` -> finishing. `showsStopButton` only in countdown/recording.
//  * Permission: `permissionView` non-nil only when denied/restricted; title/message from Copy (denied vs
//    restricted); `showsSettingsButton == model.offersSettings`; `onOpenSettings` -> `openURL(settingsURL)` once
//    (nothing when settingsURL is nil); `onImportInstead` -> `model.close()` + `onClose()` once.
//  * `statusMessage` non-empty for configuring/previewInterrupted/finishing/finished; `statusTitle` for
//    previewInterrupted.
//  * Interrupted: `interruptedTitle/Message == Copy.recordingInterrupted*`; `offersAnalyzeRecorded` iff a clip;
//    `offersDiscard` always; actions -> `model.analyzeInterrupted()` / `model.discard()`.
//  * Failed(f): `failureMessage == f.userMessage`; `failureTitle == Copy.recordingTooShortTitle` for `.tooShort`,
//    else `Copy.recordingFailedTitle`; `retry()` -> `model.retry()`; `close()` -> `model.close()` + `onClose()`.
//  * `showsCloseButton`: true before recording (checking/denied/restricted/configuring/previewing/interrupted
//    preview) and when failed; false while recording/finishing and when closed. `closeLabel == Copy.close`.
//  * FramingBanner: title/detail/symbolName/accessibilityLabel straight from the presentation; ONE accessibility
//    element (source: `.accessibilityElement(children: .ignore|.combine)` + `.accessibilityLabel(`).
//  * CameraPreview: macOS/tests `CameraPreview()` is a placeholder; `portraitRotationAngle == 90` (both cameras).
// FAILING FIRST: every seam above is a stub.

@MainActor
@Suite("RecorderView (C12)", .timeLimit(.minutes(1)))
struct RecorderViewTests {
    // MARK: Screen per phase

    @Test(arguments: RecorderStop.allCases)
    func screenMirrorsThePhase(stop: RecorderStop) async throws {
        let h = try await RecorderPhases.harness(at: stop)
        let expected: RecorderView.Screen = switch h.model.phase {
        case .checkingPermission: .checkingPermission
        case .permissionDenied: .permissionDenied
        case .permissionRestricted: .permissionRestricted
        case .configuring: .configuring
        case .previewing: .previewing
        case .previewInterrupted: .previewInterrupted
        case .countdown(let n): .countdown(remaining: n)
        case .recording: .recording
        case .finishing: .finishing
        case .interrupted(let clip): .interrupted(hasClip: clip != nil)
        case .failed(let f): .failed(f)
        case .finished: .finished
        case .closed: .closed
        }
        #expect(h.view().screen == expected)
    }

    @Test func statusTextsForTransientPhases() async throws {
        for stop in [RecorderStop.configuring, .previewInterrupted, .finishing, .finished] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(!(v.statusMessage ?? "").isEmpty, "\(stop) shows a message")
        }
        let paused = try await RecorderPhases.harness(at: .previewInterrupted).view()
        #expect(paused.statusTitle == Copy.cameraPausedTitle)
        #expect(paused.statusMessage == Copy.cameraPausedMessage)
        #expect(try await RecorderPhases.harness(at: .configuring).view().statusMessage == Copy.startingCamera)
        #expect(try await RecorderPhases.harness(at: .finishing).view().statusMessage == Copy.savingRecording)
        #expect(try await RecorderPhases.harness(at: .finished).view().statusMessage == Copy.recordingSaved)
    }

    @Test func cameraPreviewShowsWhileTheCameraIsLive() async throws {
        for stop in [RecorderStop.previewing, .countdownStart, .countdownZero, .recording] {
            #expect(try await RecorderPhases.harness(at: stop).view().showsCameraPreview, "\(stop)")
        }
        for stop in [RecorderStop.checkingPermission, .permissionDenied, .permissionRestricted, .failedCamera,
                     .interruptedWithClip, .finished, .closed] {
            #expect(try await !RecorderPhases.harness(at: stop).view().showsCameraPreview, "\(stop)")
        }
    }

    @Test func closeButtonIsHiddenWhileATakeIsInProgress() async throws {
        for stop in [RecorderStop.checkingPermission, .permissionDenied, .permissionRestricted, .configuring,
                     .previewing, .previewInterrupted, .failedCamera, .failedTooShort] {
            #expect(try await RecorderPhases.harness(at: stop).view().showsCloseButton, "\(stop)")
        }
        for stop in [RecorderStop.recording, .recordingWithWarning, .finishing, .closed] {
            #expect(try await !RecorderPhases.harness(at: stop).view().showsCloseButton, "\(stop)")
        }
        #expect(RecorderHarness().view().closeLabel == Copy.close)
    }

    // MARK: Preview controls

    @Test func previewShowsTheBannerRecordSwitchAndPicker() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        let v = h.view()
        #expect(v.showsFramingBanner)
        #expect(v.framing == FramingFormatter.present(h.model.guideStatus))
        #expect(v.banner?.presentation == v.framing)
        #expect(v.showsRecordButton)
        #expect(v.isRecordEnabled)
        #expect(v.isSwitchCameraEnabled)
        #expect(v.isCountdownPickerEnabled)
        #expect(v.countdownOptions == [.three, .five, .ten])
        #expect(v.selectedCountdown == h.model.countdownLength)
    }

    @Test func bannerFollowsTheGuideStatus() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        for obs in RecordingModelInterruptionTests.noPersonObservations { h.model.handle(obs) }
        try #require(h.model.guideStatus == .issue(.noPerson), "setup")
        let v = h.view()
        #expect(v.framing == FramingFormatter.present(.issue(.noPerson)))
        #expect(v.banner?.presentation.title == Copy.framingNoPersonTitle)
        #expect(v.isRecordEnabled, "D4: the guide advises only; Record stays enabled with nobody in view")
    }

    static var allStatuses: [FramingStatus] { [.waiting, .ready] + FramingIssue.allCases.map { .issue($0) } }

    @Test func recordIsEnabledWhilePreviewingWhateverTheGuideSays() {
        for status in Self.allStatuses {
            #expect(RecorderView.isRecordEnabled(phase: .previewing, guideStatus: status), "\(status)")
        }
        let url = URL(fileURLWithPath: "/fake/imports/rec-1/recording.mov")
        let others: [RecordingPhase] = [
            .checkingPermission, .permissionDenied, .permissionRestricted, .configuring, .previewInterrupted,
            .countdown(remaining: 3), .countdown(remaining: 0), .recording(elapsed: 1, destination: url),
            .finishing(interrupted: false, destination: url), .interrupted(clip: url), .failed(.writerFailed),
            .finished(url), .closed,
        ]
        for phase in others {
            for status in Self.allStatuses {
                #expect(!RecorderView.isRecordEnabled(phase: phase, guideStatus: status), "\(phase) \(status)")
            }
        }
    }

    @Test func previewControlsAreOffOutsideThePreview() async throws {
        for stop in RecorderStop.allCases where stop != .previewing {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(!v.showsRecordButton, "\(stop)")
            #expect(!v.isRecordEnabled, "\(stop)")
            #expect(!v.isSwitchCameraEnabled, "\(stop)")
            #expect(!v.isCountdownPickerEnabled, "\(stop)")
        }
    }

    @Test func bannerIsShownOnlyWithALivePreview() async throws {
        for stop in [RecorderStop.checkingPermission, .permissionDenied, .permissionRestricted, .failedWriter,
                     .interruptedWithClip, .finished, .closed] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(!v.showsFramingBanner, "\(stop)")
            #expect(v.banner == nil, "\(stop)")
        }
    }

    @Test func recordStartsTheCountdown() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        h.view().record()
        #expect(h.model.phase == .countdown(remaining: CountdownLength.standard.seconds))
    }

    @Test func switchCameraTogglesThePosition() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        h.view().switchCamera()
        #expect(h.model.cameraPosition == .back)
        #expect(h.camera.calls.last == .configure(.back))
    }

    @Test func countdownPickerSetsTheLength() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        let v = h.view()
        v.selectCountdown(.ten)
        #expect(h.model.countdownLength == .ten)
        #expect(h.view().selectedCountdown == .ten)
        #expect(h.view().recordAccessibilityValue == Copy.recordButtonValue(countdownSeconds: 10))
        h.view().record()
        #expect(h.model.phase == .countdown(remaining: 10))
    }

    @Test func countdownPickerLabelsComeFromCopy() {
        let v = RecorderHarness().view()
        #expect(v.countdownPickerLabel == Copy.countdownLengthLabel)
        for length in CountdownLength.allCases {
            #expect(v.countdownOptionLabel(length) == Copy.countdownOption(length.seconds))
        }
    }

    // MARK: Countdown

    @Test func countdownShowsTheNumberAndSpeaksStartingIn() async throws {
        let start = try await RecorderPhases.harness(at: .countdownStart).view()
        #expect(start.countdownText == "\(CountdownLength.standard.seconds)")
        #expect(start.countdownAccessibilityLabel == Copy.countdownLabel(CountdownLength.standard.seconds))
        let one = try await RecorderPhases.harness(at: .countdownOne).view()
        #expect(one.countdownText == "1")
        #expect(one.countdownAccessibilityLabel == Copy.countdownLabel(1))
    }

    @Test func countdownZeroShowsNoNumberOrLabel() async throws {
        let zero = try await RecorderPhases.harness(at: .countdownZero).view()
        #expect(zero.countdownText == nil, "countdownLabel only for n >= 1")
        #expect(zero.countdownAccessibilityLabel == nil)
        for stop in [RecorderStop.previewing, .recording] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(v.countdownText == nil && v.countdownAccessibilityLabel == nil, "\(stop)")
        }
    }

    @Test func countdownCancelReturnsToThePreview() async throws {
        let h = try await RecorderPhases.harness(at: .countdownStart)
        let v = h.view()
        #expect(v.showsStopButton)
        #expect(v.stopLabel == Copy.cancel)
        #expect(v.stopAccessibilityHint == Copy.cancelCountdownHint)
        v.stopOrCancel()
        #expect(h.model.phase == .previewing)
    }

    @Test func cancelAtCountdownZeroAlsoBacksOut() async throws {
        let h = try await RecorderPhases.harness(at: .countdownZero)
        h.view().stopOrCancel()
        #expect(h.model.phase == .previewing)
    }

    @Test func reduceMotionDropsTheScaleAnimation() {
        #expect(!RecorderView.usesScaleAnimation(reduceMotion: true))
        #expect(RecorderView.usesScaleAnimation(reduceMotion: false))
    }

    // MARK: Recording

    @Test func recordingShowsElapsedWithASpokenValue() async throws {
        let v = try await RecorderPhases.harness(at: .recording).view()
        #expect(v.elapsedText == "1:15")
        #expect(v.elapsedText == FramingFormatter.formatElapsed(75))
        #expect(v.elapsedAccessibilityLabel == Copy.recordingElapsedLabel)
        #expect(v.elapsedAccessibilityValue == Copy.spokenDuration(75))
        #expect(v.elapsedAccessibilityValue == "1 minute, 15 seconds", "spoken, not \"1:15\"")
        #expect(v.limitWarningText == nil, "no warning before 4:30")
    }

    @Test func recordingShowsTheWarningFromFourThirty() async throws {
        let h = try await RecorderPhases.harness(at: .recordingWithWarning)
        try #require(h.model.showsLimitWarning, "setup")
        let v = h.view()
        #expect(v.limitWarningText == Copy.recordingTimeWarning)
        #expect(v.elapsedText == "4:35")
        #expect(v.elapsedAccessibilityValue == "4 minutes, 35 seconds")
    }

    @Test func elapsedIsAbsentOutsideRecording() async throws {
        for stop in [RecorderStop.previewing, .countdownStart, .finishing, .finished] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(v.elapsedText == nil, "\(stop)")
            #expect(v.elapsedAccessibilityValue == nil, "\(stop)")
            #expect(v.limitWarningText == nil, "\(stop)")
        }
    }

    @Test func stopWhileRecordingFinishes() async throws {
        let h = try await RecorderPhases.harness(at: .recording)
        let v = h.view()
        #expect(v.showsStopButton)
        #expect(v.stopLabel == Copy.stopButton)
        #expect(v.stopAccessibilityHint == Copy.stopHint)
        v.stopOrCancel()
        guard case .finishing(false, _) = h.model.phase else {
            Issue.record("expected finishing, got \(h.model.phase)"); return
        }
        #expect(h.camera.stopRecordingCount == 1)
    }

    @Test func stopButtonOnlyInCountdownAndRecording() async throws {
        for stop in [RecorderStop.previewing, .configuring, .finishing, .interruptedWithClip, .failedWriter, .finished] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(!v.showsStopButton, "\(stop)")
            #expect(v.stopLabel == nil, "\(stop)")
        }
    }

    // MARK: Permission

    @Test func deniedOffersSettingsAndImport() async throws {
        let h = try await RecorderPhases.harness(at: .permissionDenied)
        let callbacks = RecorderCallbacks()
        let v = h.view(callbacks)
        let p = try #require(v.permissionView)
        #expect(p.title == Copy.cameraDeniedTitle)
        #expect(p.message == Copy.cameraDeniedMessage)
        #expect(p.showsSettingsButton)
        #expect(p.settingsLabel == Copy.openSettings)
        #expect(p.importInsteadLabel == Copy.importInstead)
        p.onOpenSettings()
        #expect(callbacks.openedURLs == [RecorderHarness.settingsURL], "the injected openURL with the settings URL")
        #expect(h.model.phase == .permissionDenied, "opening Settings does not close the recorder")
        #expect(callbacks.closes == 0)
    }

    @Test func importInsteadClosesTheRecorder() async throws {
        for stop in [RecorderStop.permissionDenied, .permissionRestricted] {
            let h = try await RecorderPhases.harness(at: stop)
            let callbacks = RecorderCallbacks()
            let p = try #require(h.view(callbacks).permissionView, "\(stop)")
            p.onImportInstead()
            #expect(h.model.phase == .closed, "\(stop)")
            #expect(callbacks.closes == 1, "\(stop): the cover closes back to the import screen")
            #expect(callbacks.openedURLs.isEmpty)
        }
    }

    @Test func viewLevelActionsMatchThePermissionView() async throws {
        let h = try await RecorderPhases.harness(at: .permissionDenied)
        let callbacks = RecorderCallbacks()
        let v = h.view(callbacks)
        v.openSettings()
        #expect(callbacks.openedURLs == [RecorderHarness.settingsURL])
        v.importInstead()
        #expect(h.model.phase == .closed)
        #expect(callbacks.closes == 1)
    }

    @Test func restrictedHasNoSettingsButton() async throws {
        let h = try await RecorderPhases.harness(at: .permissionRestricted)
        let p = try #require(h.view().permissionView)
        #expect(!p.showsSettingsButton, "Settings cannot lift a restriction")
        #expect(p.title == Copy.cameraRestrictedTitle)
        #expect(p.message == Copy.cameraRestrictedMessage)
    }

    @Test func noSettingsURLOpensNothing() async throws {
        let h = try await RecorderPhases.harness(at: .permissionDenied)
        let callbacks = RecorderCallbacks()
        h.view(callbacks, settingsURL: nil).openSettings()
        #expect(callbacks.openedURLs.isEmpty)
    }

    @Test func noPermissionViewOutsideDeniedOrRestricted() async throws {
        for stop in [RecorderStop.checkingPermission, .configuring, .previewing, .failedCamera, .closed] {
            #expect(try await RecorderPhases.harness(at: stop).view().permissionView == nil, "\(stop)")
        }
    }

    // MARK: Interrupted

    @Test func interruptedWithAClipOffersAnalyzeAndDiscard() async throws {
        let h = try await RecorderPhases.harness(at: .interruptedWithClip)
        let v = h.view()
        #expect(v.interruptedTitle == Copy.recordingInterruptedTitle)
        #expect(v.interruptedMessage == Copy.recordingInterruptedMessage)
        #expect(v.offersAnalyzeRecorded)
        #expect(v.offersDiscard)
        #expect(v.analyzeRecordedLabel == Copy.analyzeRecorded)
        #expect(v.discardLabel == Copy.discardRecording)
        v.analyzeRecorded()
        guard case .finished(let url) = h.model.phase else {
            Issue.record("expected finished, got \(h.model.phase)"); return
        }
        #expect(h.recorded == [url])
    }

    @Test func interruptedWithoutAClipOffersOnlyDiscard() async throws {
        let h = try await RecorderPhases.harness(at: .interruptedWithoutClip)
        let v = h.view()
        #expect(!v.offersAnalyzeRecorded)
        #expect(v.offersDiscard)
        v.discardRecording()
        #expect(h.model.phase == .previewing || h.model.phase == .configuring, "discard sets the camera up again")
    }

    @Test func discardThrowsTheClipAway() async throws {
        let h = try await RecorderPhases.harness(at: .interruptedWithClip)
        guard case .interrupted(let clip?) = h.model.phase else { Issue.record("setup"); return }
        h.view().discardRecording()
        #expect(h.discarded.contains(clip))
        #expect(h.recorded.isEmpty)
    }

    // MARK: Failed

    @Test(arguments: [RecorderStop.failedTooShort, .failedWriter, .failedCamera, .failedLowStorage, .failedConfiguration])
    func failedShowsTheMessageTryAgainAndClose(stop: RecorderStop) async throws {
        let h = try await RecorderPhases.harness(at: stop)
        let failure = try #require(h.model.phase.failure)
        let v = h.view()
        #expect(v.failureMessage == failure.userMessage)
        #expect(v.failureTitle == (failure == .tooShort ? Copy.recordingTooShortTitle : Copy.recordingFailedTitle))
        #expect(v.tryAgainLabel == Copy.tryAgain)
        #expect(v.showsCloseButton)
    }

    @Test func tryAgainRetries() async throws {
        let h = try await RecorderPhases.harness(at: .failedCamera)
        h.view().retry()
        #expect(h.model.phase == .previewing || h.model.phase == .configuring)
    }

    @Test func noFailureTextOutsideFailed() async throws {
        for stop in [RecorderStop.previewing, .recording, .interruptedWithClip, .finished] {
            let v = try await RecorderPhases.harness(at: stop).view()
            #expect(v.failureMessage == nil && v.failureTitle == nil, "\(stop)")
        }
    }

    @Test(arguments: [RecorderStop.previewing, .failedWriter, .configuring, .permissionRestricted])
    func closeClosesTheModelAndTheCover(stop: RecorderStop) async throws {
        let h = try await RecorderPhases.harness(at: stop)
        let callbacks = RecorderCallbacks()
        h.view(callbacks).close()
        #expect(h.model.phase == .closed)
        #expect(callbacks.closes == 1)
    }

    // MARK: Record button accessibility

    @Test func recordButtonHasLabelHintAndValue() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        let v = h.view()
        #expect(v.recordAccessibilityLabel == Copy.recordButton)
        #expect(v.recordAccessibilityHint == Copy.recordHint)
        #expect(v.recordAccessibilityValue == Copy.recordButtonValue(countdownSeconds: CountdownLength.standard.seconds))
        #expect(!v.recordAccessibilityValue.isEmpty)
        #expect(v.switchCameraLabel == Copy.switchCamera)
        #expect(v.switchCameraHint == Copy.switchCameraHint)
    }

    // MARK: Source checks (one element, reduce motion, prepare on appear)

    static func source(_ name: String) throws -> String {
        try String(contentsOf: CopyLintTests.sources.appendingPathComponent("Views/\(name)"), encoding: .utf8)
    }

    @Test func recorderSourceWiresAccessibilityAndMotion() throws {
        let text = try Self.source("RecorderView.swift")
        #expect(text.contains("accessibilityReduceMotion"), "Reduce Motion is read from the environment")
        #expect(text.contains(".accessibilityValue("), "the elapsed time and record button carry values")
        #expect(text.contains(".accessibilityHint("))
        #expect(text.contains("model.prepare()"), "the view resolves the permission when it appears")
        #expect(text.contains("FramingBanner("))
        #expect(text.contains("PermissionDeniedView("))
        #expect(text.contains("CameraPreview") || text.contains("preview"))
    }

    @Test func bannerSourceIsOneAccessibilityElement() throws {
        let text = try Self.source("FramingBanner.swift")
        #expect(text.contains(".accessibilityElement(children: .ignore)") || text.contains(".accessibilityElement(children: .combine)"))
        #expect(text.contains(".accessibilityLabel("))
        #expect(text.contains("Image(systemName:"), "an icon, so colour is never the only signal")
    }

    @Test func cameraPreviewSourceSetsPortraitRotation() throws {
        let text = try Self.source("CameraPreview.swift")
        #expect(text.contains("AVCaptureVideoPreviewLayer"))
        #expect(text.contains("videoRotationAngle"))
        #expect(text.contains("portraitRotationAngle"))
        #expect(text.contains("UIViewRepresentable"))
    }
}

// MARK: - FramingBanner, PermissionDeniedView, CameraPreview

@MainActor
@Suite("Recorder subviews (C12)")
struct RecorderSubviewTests {
    @Test func bannerReadsThePresentation() {
        for status in RecorderViewTests.allStatuses {
            let p = FramingFormatter.present(status)
            let b = FramingBanner(presentation: p)
            #expect(b.title == p.title, "\(status)")
            #expect(b.detail == p.detail, "\(status)")
            #expect(b.symbolName == p.symbolName, "\(status)")
            #expect(b.accessibilityLabel == p.accessibilityLabel, "\(status): one element, the presentation's label")
            #expect(!b.symbolName.isEmpty && !b.title.isEmpty, "\(status): icon and words, never colour alone")
        }
    }

    @Test func permissionViewLabelsComeFromCopy() {
        let v = PermissionDeniedView(
            title: Copy.cameraDeniedTitle, message: Copy.cameraDeniedMessage, showsSettingsButton: true,
            onOpenSettings: {}, onImportInstead: {})
        #expect(v.settingsLabel == Copy.openSettings)
        #expect(v.importInsteadLabel == Copy.importInstead)
    }

    @Test func cameraPreviewIsAPlaceholderWithoutACamera() {
        #expect(CameraPreview().isPlaceholder)
    }

    @Test func portraitRotationIsNinetyDegrees() {
        #expect(CameraPreview.portraitRotationAngle == 90, "AVCaptureConnection.videoRotationAngle for portrait")
    }
}

// MARK: - Copy (C12/C13)

@Suite("Recorder copy (C12/C13)")
struct RecorderCopyTests {
    @Test func spokenDuration() {
        #expect(Copy.spokenDuration(270) == "4 minutes, 30 seconds")
        #expect(Copy.spokenDuration(0) == "0 seconds")
        #expect(Copy.spokenDuration(1) == "1 second")
        #expect(Copy.spokenDuration(2) == "2 seconds")
        #expect(Copy.spokenDuration(59.9) == "59 seconds", "rounded down, like formatElapsed")
        #expect(Copy.spokenDuration(60) == "1 minute")
        #expect(Copy.spokenDuration(61) == "1 minute, 1 second")
        #expect(Copy.spokenDuration(75) == "1 minute, 15 seconds")
        #expect(Copy.spokenDuration(120) == "2 minutes")
        #expect(Copy.spokenDuration(300) == "5 minutes")
        #expect(Copy.spokenDuration(3600) == "60 minutes", "minutes not capped")
    }

    @Test func spokenDurationIsSafeForBadInput() {
        for bad in [-1.0, -0.5, .nan, .infinity, -.infinity] {
            #expect(Copy.spokenDuration(bad) == "0 seconds", "\(bad)")
        }
    }

    /// Agrees with the visible m:ss readout for every whole second up to 10 minutes.
    @Test func spokenDurationAgreesWithFormatElapsed() {
        for s in 0...600 {
            let t = Double(s) + 0.7
            let shown = FramingFormatter.formatElapsed(t).split(separator: ":").compactMap { Int($0) }
            guard shown.count == 2 else { Issue.record("formatElapsed(\(t))"); continue }
            let (m, sec) = (shown[0], shown[1])
            var parts: [String] = []
            if m > 0 { parts.append("\(m) minute" + (m == 1 ? "" : "s")) }
            if sec > 0 || m == 0 { parts.append("\(sec) second" + (sec == 1 ? "" : "s")) }
            #expect(Copy.spokenDuration(t) == parts.joined(separator: ", "), "\(t)")
        }
    }

    @Test func recordSetButton() {
        #expect(Copy.recordSet == "Record a set")
        #expect(!Copy.recordSetHint.isEmpty)
    }

    @Test func newRecorderCopyIsNonEmptyDistinctAndLiteral() {
        let all = [
            Copy.recordSet, Copy.recordSetHint, Copy.tryAgain, Copy.close, Copy.recordingFailedTitle,
            Copy.startingCamera, Copy.savingRecording, Copy.cameraPausedTitle, Copy.cameraPausedMessage,
            Copy.recordingSaved, Copy.countdownLengthLabel, Copy.cancelCountdownHint,
        ]
        for s in all { #expect(CopySource.containsLiteral(s), "\"\(s)\" must be a non-empty Copy literal") }
        #expect(Set(all).count == all.count, "distinct")
        #expect(Copy.recordingFailedTitle != Copy.recordingTooShortTitle)
        #expect(Copy.cancelCountdownHint != Copy.stopHint)
        #expect(Copy.recordSet != Copy.recordButton, "the import-screen button differs from the recorder's Record")
    }

    @Test func countdownOptionAndRecordValueNameTheNumber() {
        for length in CountdownLength.allCases {
            let n = length.seconds
            #expect(Copy.countdownOption(n).contains("\(n)"), "\(n)")
            #expect(Copy.recordButtonValue(countdownSeconds: n).contains("\(n)"), "\(n)")
        }
        let options = CountdownLength.allCases.map { Copy.countdownOption($0.seconds) }
        #expect(Set(options).count == options.count)
        let values = CountdownLength.allCases.map { Copy.recordButtonValue(countdownSeconds: $0.seconds) }
        #expect(Set(values).count == values.count)
    }
}

// MARK: - Smoke renders: every phase (ImageRenderer runs .onAppear; the model is fake-backed)

extension ViewSmokeTests {
    @Test(arguments: RecorderStop.allCases)
    func recorderViewRendersForEveryPhase(stop: RecorderStop) async throws {
        let h = try await RecorderPhases.harness(at: stop)
        smoke(h.view(), "\(stop)")
    }

    @Test func recorderViewRendersEveryFramingStatusWhilePreviewing() async throws {
        let h = try await RecorderPhases.harness(at: .previewing)
        smoke(h.view(), "waiting")
        for obs in RecordingModelInterruptionTests.noPersonObservations { h.model.handle(obs) }
        smoke(h.view(), "no person")
    }

    @Test func framingBannerRendersEveryStatus() {
        for status in RecorderViewTests.allStatuses {
            smoke(FramingBanner(presentation: FramingFormatter.present(status)), "\(status)")
        }
    }

    @Test func permissionDeniedViewRendersDeniedAndRestricted() {
        smoke(PermissionDeniedView(title: Copy.cameraDeniedTitle, message: Copy.cameraDeniedMessage,
                                   showsSettingsButton: true, onOpenSettings: {}, onImportInstead: {}), "denied")
        smoke(PermissionDeniedView(title: Copy.cameraRestrictedTitle, message: Copy.cameraRestrictedMessage,
                                   showsSettingsButton: false, onOpenSettings: {}, onImportInstead: {}), "restricted")
    }

    @Test func cameraPreviewPlaceholderRenders() { smoke(CameraPreview()) }

    /// Largest Dynamic Type: the outcome and permission screens must scroll so Close / Try again / Discard /
    /// Import instead stay reachable (a smoke render cannot see overflow; `smoke` cannot take modifiers).
    @Test func outcomeAndPermissionScreensScroll() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SquatUI/Views")
        for name in ["PermissionDeniedView.swift", "RecorderView.swift", "ImportView.swift"] {
            let src = try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            #expect(src.contains("ScrollView"), "\(name) scrolls at large text sizes")
        }
    }
}
