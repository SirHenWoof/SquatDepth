import SquatCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

// M5 C12: the recorder, one screen per `RecordingPhase`. Views read the model only through the computed seams below
// (pinned by Tests/SquatUITests/RecorderViewTests.swift; no test runs a camera). Summary:
//
// - `screen` mirrors the phase 1:1 (`Screen`). The view calls `model.prepare()` when it appears.
// - Preview: camera preview, FramingBanner (`banner`), record button, camera switch, countdown picker (3/5/10).
//   The record button is ALWAYS enabled while previewing, whatever the guide says (D4: advice only).
// - Countdown: big number `countdownText` ("5") with accessibility label `Copy.countdownLabel(n)` for n >= 1 (both
//   nil at 0); a Cancel button (`stopLabel == Copy.cancel`) calling `model.stop()`. Reduce Motion: no scale animation.
// - Recording: `elapsedText` (m:ss) with accessibility label `Copy.recordingElapsedLabel` and spoken value
//   `Copy.spokenDuration`; `limitWarningText` iff `model.showsLimitWarning`; Stop (`Copy.stopButton`).
// - Permission: `permissionView` (Settings only when denied; "Import a video instead" closes the recorder).
// - Interrupted: "Analyze what was recorded" only with a clip; Discard always. Failed: `f.userMessage`, Try again, Close.
// - `close()`: `model.close()` then `onClose()` (the cover's dismissal).
struct RecorderView: View {
    /// One case per `RecordingPhase`.
    enum Screen: Equatable {
        case checkingPermission
        case permissionDenied
        case permissionRestricted
        case configuring
        case previewing
        case previewInterrupted
        case countdown(remaining: Int)
        case recording
        case finishing
        case interrupted(hasClip: Bool)
        case failed(RecordingFailure)
        case finished
        case closed
    }

    /// `UIApplication.openSettingsURLString` on iOS; nil on macOS.
    static var systemSettingsURL: URL? {
        #if os(iOS)
        URL(string: UIApplication.openSettingsURLString)
        #else
        nil
        #endif
    }

    let model: RecordingModel
    let preview: CameraPreview
    let settingsURL: URL?
    /// Opens `settingsURL`; nil -> the environment's `openURL`.
    let openURL: (@MainActor (URL) -> Void)?
    let onClose: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var environmentOpenURL

    init(
        model: RecordingModel, preview: CameraPreview = CameraPreview(),
        settingsURL: URL? = RecorderView.systemSettingsURL, openURL: (@MainActor (URL) -> Void)? = nil,
        onClose: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.preview = preview
        self.settingsURL = settingsURL
        self.openURL = openURL
        self.onClose = onClose
    }

    // MARK: Screen

    var screen: Screen {
        switch model.phase {
        case .checkingPermission: .checkingPermission
        case .permissionDenied: .permissionDenied
        case .permissionRestricted: .permissionRestricted
        case .configuring: .configuring
        case .previewing: .previewing
        case .previewInterrupted: .previewInterrupted
        case .countdown(let remaining): .countdown(remaining: remaining)
        case .recording: .recording
        case .finishing: .finishing
        case .interrupted(let clip): .interrupted(hasClip: clip != nil)
        case .failed(let failure): .failed(failure)
        case .finished: .finished
        case .closed: .closed
        }
    }

    /// The camera is live (and the take, if any, is still being written while finishing).
    var showsCameraPreview: Bool {
        switch screen {
        case .previewing, .countdown, .recording, .finishing: true
        default: false
        }
    }

    /// Status title (preview interrupted) and message (configuring, preview interrupted, finishing, finished).
    var statusTitle: String? {
        screen == .previewInterrupted ? Copy.cameraPausedTitle : nil
    }

    var statusMessage: String? {
        switch screen {
        case .checkingPermission, .configuring: Copy.startingCamera
        case .previewInterrupted: Copy.cameraPausedMessage
        case .finishing: Copy.savingRecording
        case .finished: Copy.recordingSaved
        default: nil
        }
    }

    /// True outside recording/finishing (closing then would throw the take away); false when closed.
    var showsCloseButton: Bool {
        switch screen {
        case .recording, .finishing, .closed: false
        default: true
        }
    }

    var closeLabel: String { Copy.close }

    // MARK: Framing banner

    /// With a live camera before or during a take (not while saving), and only while the guide runs (thermal
    /// critical stops it).
    var showsFramingBanner: Bool {
        switch screen {
        case .previewing, .countdown, .recording: model.isGuideActive
        default: false
        }
    }

    var framing: FramingPresentation { FramingFormatter.present(model.guideStatus) }

    var banner: FramingBanner? {
        showsFramingBanner ? FramingBanner(presentation: framing) : nil
    }

    // MARK: Record / switch / countdown picker

    /// D4: the guide advises only, so Record is enabled in every guide status while previewing.
    static func isRecordEnabled(phase: RecordingPhase, guideStatus: FramingStatus) -> Bool {
        phase == .previewing
    }

    var showsRecordButton: Bool { screen == .previewing }
    var isRecordEnabled: Bool { Self.isRecordEnabled(phase: model.phase, guideStatus: model.guideStatus) }
    var recordAccessibilityLabel: String { Copy.recordButton }
    var recordAccessibilityHint: String { Copy.recordHint }
    var recordAccessibilityValue: String { Copy.recordButtonValue(countdownSeconds: model.countdownLength.seconds) }
    var isSwitchCameraEnabled: Bool { screen == .previewing }
    var switchCameraLabel: String { Copy.switchCamera }
    var switchCameraHint: String { Copy.switchCameraHint }
    var countdownOptions: [CountdownLength] { CountdownLength.allCases }
    func countdownOptionLabel(_ length: CountdownLength) -> String { Copy.countdownOption(length.seconds) }
    var countdownPickerLabel: String { Copy.countdownLengthLabel }
    var isCountdownPickerEnabled: Bool { screen == .previewing }
    var selectedCountdown: CountdownLength { model.countdownLength }

    // MARK: Countdown

    /// The big number, for n >= 1 only (at 0 the writer is starting).
    var countdownText: String? {
        guard case .countdown(let n) = screen, n >= 1 else { return nil }
        return "\(n)"
    }

    var countdownAccessibilityLabel: String? {
        guard case .countdown(let n) = screen, n >= 1 else { return nil }
        return Copy.countdownLabel(n)
    }

    static func usesScaleAnimation(reduceMotion: Bool) -> Bool { !reduceMotion }

    // MARK: Recording

    private var recordingElapsed: TimeInterval? {
        if case .recording(let elapsed, _) = model.phase { elapsed } else { nil }
    }

    var elapsedText: String? { recordingElapsed.map(FramingFormatter.formatElapsed) }
    var elapsedAccessibilityLabel: String { Copy.recordingElapsedLabel }
    /// Spoken ("1 minute, 15 seconds"), not "1:15".
    var elapsedAccessibilityValue: String? { recordingElapsed.map(Copy.spokenDuration) }

    var limitWarningText: String? {
        screen == .recording && model.showsLimitWarning ? Copy.recordingTimeWarning : nil
    }

    /// Countdown (Cancel) and recording (Stop).
    var showsStopButton: Bool { stopLabel != nil }

    var stopLabel: String? {
        switch screen {
        case .countdown: Copy.cancel
        case .recording: Copy.stopButton
        default: nil
        }
    }

    var stopAccessibilityHint: String? {
        switch screen {
        case .countdown: Copy.cancelCountdownHint
        case .recording: Copy.stopHint
        default: nil
        }
    }

    // MARK: Permission

    var permissionView: PermissionDeniedView? {
        let title: String
        let message: String
        switch screen {
        case .permissionDenied:
            (title, message) = (Copy.cameraDeniedTitle, Copy.cameraDeniedMessage)
        case .permissionRestricted:
            (title, message) = (Copy.cameraRestrictedTitle, Copy.cameraRestrictedMessage)
        default:
            return nil
        }
        return PermissionDeniedView(
            title: title, message: message, showsSettingsButton: model.offersSettings,
            onOpenSettings: { openSettings() }, onImportInstead: { importInstead() })
    }

    // MARK: Interrupted / failed

    private var isInterrupted: Bool {
        if case .interrupted = screen { true } else { false }
    }

    var interruptedTitle: String? { isInterrupted ? Copy.recordingInterruptedTitle : nil }
    var interruptedMessage: String? { isInterrupted ? Copy.recordingInterruptedMessage : nil }
    var offersAnalyzeRecorded: Bool { screen == .interrupted(hasClip: true) }
    var offersDiscard: Bool { isInterrupted }
    var analyzeRecordedLabel: String { Copy.analyzeRecorded }
    var discardLabel: String { Copy.discardRecording }

    private var failure: RecordingFailure? {
        if case .failed(let failure) = screen { failure } else { nil }
    }

    var failureTitle: String? {
        failure.map { $0 == .tooShort ? Copy.recordingTooShortTitle : Copy.recordingFailedTitle }
    }

    var failureMessage: String? { failure?.userMessage }
    var tryAgainLabel: String { Copy.tryAgain }

    // MARK: Actions

    func record() { model.startCountdown() }
    func stopOrCancel() { model.stop() }
    func switchCamera() { model.switchCamera() }
    func selectCountdown(_ length: CountdownLength) { model.countdownLength = length }

    func openSettings() {
        guard let settingsURL else { return }
        if let openURL {
            openURL(settingsURL)
        } else {
            environmentOpenURL(settingsURL)
        }
    }

    func importInstead() { close() }
    func analyzeRecorded() { model.analyzeInterrupted() }
    func discardRecording() { model.discard() }
    func retry() { model.retry() }

    func close() {
        model.close()
        onClose()
    }

    // MARK: Body

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if showsCameraPreview {
                preview.ignoresSafeArea()
            }
            content
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task { await model.prepare() }
        .onChange(of: model.showsLimitWarning) { _, warns in
            if warns { AccessibilityNotification.Announcement(Copy.recordingTimeWarning).post() }
        }
    }

    @ViewBuilder private var content: some View {
        if let permissionView {
            VStack(spacing: 0) {
                topBar
                permissionView
            }
        } else if isInterrupted {
            outcome(title: interruptedTitle, message: interruptedMessage, symbol: "exclamationmark.triangle.fill") {
                if offersAnalyzeRecorded {
                    wideButton(analyzeRecordedLabel, prominent: true, action: analyzeRecorded)
                }
                wideButton(discardLabel, prominent: !offersAnalyzeRecorded, action: discardRecording)
            }
        } else if failure != nil {
            outcome(title: failureTitle, message: failureMessage, symbol: "xmark.octagon.fill") {
                wideButton(tryAgainLabel, prominent: true, action: retry)
                wideButton(closeLabel, prominent: false, action: close)
            }
        } else {
            cameraOverlay
        }
    }

    // MARK: Camera screens (checking, configuring, preview, countdown, recording, finishing, finished)

    private var cameraOverlay: some View {
        VStack(spacing: 16) {
            topBar
            if let banner {
                banner.padding(.horizontal)
            }
            Spacer(minLength: 0)
            centre
            Spacer(minLength: 0)
            bottomControls
        }
        .padding(.bottom)
    }

    private var topBar: some View {
        HStack {
            if showsCloseButton {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.title2.bold())
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel(closeLabel)
            }
            Spacer()
            if showsRecordButton {
                Button(action: switchCamera) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.title2.bold())
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.5), in: Circle())
                }
                .disabled(!isSwitchCameraEnabled)
                .accessibilityLabel(switchCameraLabel)
                .accessibilityHint(switchCameraHint)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .frame(minHeight: 52)
    }

    @ViewBuilder private var centre: some View {
        if let countdownText {
            Text(countdownText)
                .font(.system(size: 180, weight: .bold, design: .rounded))
                .monospacedDigit()
                .shadow(radius: 8)
                .id(countdownText)
                .transition(Self.usesScaleAnimation(reduceMotion: reduceMotion)
                    ? .scale(scale: 1.6).combined(with: .opacity) : .opacity)
                .animation(Self.usesScaleAnimation(reduceMotion: reduceMotion) ? .easeOut(duration: 0.35) : nil,
                           value: countdownText)
                .accessibilityLabel(countdownAccessibilityLabel ?? countdownText)
                .accessibilityAddTraits(.updatesFrequently)
        } else if let statusMessage {
            VStack(spacing: 12) {
                if screen == .previewInterrupted {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 56))
                        .accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
                if let statusTitle {
                    Text(statusTitle).font(.title.bold()).accessibilityAddTraits(.isHeader)
                }
                Text(statusMessage)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding()
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var bottomControls: some View {
        if showsRecordButton {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text(countdownPickerLabel)
                        .font(.headline)
                        .accessibilityHidden(true)
                    Picker(countdownPickerLabel, selection: Binding(
                        get: { selectedCountdown }, set: { selectCountdown($0) }
                    )) {
                        ForEach(countdownOptions, id: \.self) { length in
                            Text(countdownOptionLabel(length)).tag(length)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!isCountdownPickerEnabled)
                    .accessibilityLabel(countdownPickerLabel)
                }
                .padding(.horizontal, 40)
                Button(action: record) {
                    ZStack {
                        Circle().strokeBorder(.white, lineWidth: 6).frame(width: 84, height: 84)
                        Circle().fill(.red).frame(width: 66, height: 66)
                    }
                }
                .disabled(!isRecordEnabled)
                .accessibilityLabel(recordAccessibilityLabel)
                .accessibilityHint(recordAccessibilityHint)
                .accessibilityValue(recordAccessibilityValue)
            }
        } else if showsStopButton {
            VStack(spacing: 12) {
                if let elapsedText {
                    HStack(spacing: 8) {
                        Image(systemName: "record.circle")
                            .foregroundStyle(.red)
                            .accessibilityHidden(true)
                        Text(elapsedText)
                            .font(.system(.largeTitle, design: .rounded).bold())
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(elapsedAccessibilityLabel)
                    .accessibilityValue(elapsedAccessibilityValue ?? "")
                    .accessibilityAddTraits(.updatesFrequently)
                }
                if let limitWarningText {
                    Label(limitWarningText, systemImage: "exclamationmark.triangle.fill")
                        .font(.title3.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.7), in: Capsule())
                        .overlay(Capsule().strokeBorder(.yellow, lineWidth: 2))
                }
                if let stopLabel {
                    Button(action: stopOrCancel) {
                        if screen == .recording {
                            ZStack {
                                Circle().strokeBorder(.white, lineWidth: 6).frame(width: 84, height: 84)
                                RoundedRectangle(cornerRadius: 8).fill(.red).frame(width: 36, height: 36)
                            }
                        } else {
                            Text(stopLabel)
                                .font(.title3.bold())
                                .padding(.horizontal, 28)
                                .padding(.vertical, 12)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                    }
                    .accessibilityLabel(stopLabel)
                    .accessibilityHint(stopAccessibilityHint ?? "")
                }
            }
        }
    }

    // MARK: Outcome screens (interrupted, failed)

    private func outcome<Buttons: View>(
        title: String?, message: String?, symbol: String, @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        // The top bar stays fixed; the rest scrolls so the buttons stay reachable at the largest Dynamic Type sizes.
        let buttonViews = buttons()
        return VStack(spacing: 0) {
            topBar
            GeometryReader { proxy in
                ScrollView {
                    outcomeContent(title: title, message: message, symbol: symbol) { buttonViews }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        }
    }

    private func outcomeContent<Buttons: View>(
        title: String?, message: String?, symbol: String, @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: symbol)
                .font(.system(size: 56))
                .accessibilityHidden(true)
            if let title {
                Text(title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            if let message {
                Text(message)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            VStack(spacing: 12) { buttons() }
        }
        .padding()
    }

    private func wideButton(_ label: String, prominent: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(label).frame(maxWidth: .infinity)
        }
        .buttonStyle(ProminenceStyle(prominent: prominent))
        .controlSize(.large)
    }
}

/// Bordered-prominent or bordered, chosen at run time.
private struct ProminenceStyle: PrimitiveButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        if prominent {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.borderedProminent)
        } else {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.bordered)
        }
    }
}
