import Foundation
import SquatPipeline

// M5 C8: the recorder's pure state machine. Transitions happen only through `RecordingReducer.reduce`.
// The API shape and the transition table are pinned by RecordingReducerTests.

/// Countdown length before recording starts (D5: 5 s default; 3/5/10 offered).
public enum CountdownLength: Int, Sendable, Equatable, CaseIterable {
    case three = 3
    case five = 5
    case ten = 10

    /// D5 default.
    public static let standard: CountdownLength = .five

    /// Whole seconds.
    public var seconds: Int { rawValue }
}

/// What the reducer needs to know beyond the phase and the event.
public struct RecordingSettings: Sendable, Equatable {
    public var countdown: CountdownLength
    /// `isTooShort` decides whether a finished clip is kept (D6: under 2 s is discarded).
    public var limits: RecordingLimits

    public static let standard = RecordingSettings()

    public init(countdown: CountdownLength = .standard, limits: RecordingLimits = .standard) {
        self.countdown = countdown
        self.limits = limits
    }
}

/// Why recording ended without a usable clip. Each case has a plain-language message from `Copy`.
public enum RecordingFailure: Error, Sendable, Equatable, CaseIterable {
    /// The clip was shorter than `RecordingLimits.minClipDuration` (or had no finite duration).
    case tooShort
    /// The writer died (ClipWriter reported `.stopped` mid-recording, or finishing failed).
    case writerFailed
    /// No camera, or the camera is in use elsewhere. While recording this is not a failure: the run finishes as
    /// interrupted so what was written can still be analysed.
    case cameraUnavailable
    /// Not enough free space to start (or keep) recording.
    case lowStorage
    /// The capture session could not be set up.
    case configurationFailed

    /// Plain-language explanation (from `Copy`). Never empty.
    public var userMessage: String {
        switch self {
        case .tooShort: Copy.recordingFailureTooShort
        case .writerFailed: Copy.recordingFailureWriterFailed
        case .cameraUnavailable: Copy.recordingFailureCameraUnavailable
        case .lowStorage: Copy.recordingFailureLowStorage
        case .configurationFailed: Copy.recordingFailureConfigurationFailed
        }
    }
}

/// Where the recorder is.
public enum RecordingPhase: Sendable, Equatable {
    /// Waiting for the camera permission answer. The initial phase.
    case checkingPermission
    /// Camera access denied. Terminal apart from `close`.
    case permissionDenied
    /// Camera access restricted (parental controls/MDM). Terminal apart from `close`.
    case permissionRestricted
    /// Setting up the capture session.
    case configuring
    /// Live preview with the framing guide; waiting for Start.
    case previewing
    /// The configuration, preview or countdown was interrupted by the system (call, Siri, another app using the
    /// camera, backgrounding). Back to `previewing` on `interruptionEnded`; a late `configured` is absorbed here.
    /// Nothing was recorded.
    case previewInterrupted
    /// Counting down. `remaining` goes N, N-1, ..., 1, 0; at 0 the model starts the recording and waits for
    /// `recordingStarted` (`countdownCancelled` is ignored at 0, but Stop still returns to the preview).
    case countdown(remaining: Int)
    /// Recording into `destination` (the writer's identity: writer events for any other URL are ignored);
    /// `elapsed` never decreases.
    case recording(elapsed: TimeInterval, destination: URL)
    /// Waiting for the writer of `destination` to finish; once here, only that writer's
    /// `writerFinished`/`writerFailed` (or `close`) move on. `interrupted` is true when the stop came from an
    /// interruption, backgrounding or the camera becoming unavailable (the result then goes to `.interrupted`).
    case finishing(interrupted: Bool, destination: URL)
    /// The recording was cut short by an interruption. `clip` is the usable partial clip ("Analyze what was
    /// recorded" or "Discard"), or nil when it was too short to keep.
    case interrupted(clip: URL?)
    /// Ended with an error.
    case failed(RecordingFailure)
    /// A usable clip, handed to analysis. Terminal apart from `close`.
    case finished(URL)
    /// The recorder was dismissed. Terminal.
    case closed

    /// Where the recorder starts.
    public static let initial: RecordingPhase = .checkingPermission

    /// True from `configuring` through `finishing` (including previewing and an interrupted preview: the phone
    /// sits unattended on a tripod), so the shell keeps the screen awake.
    public var isBusy: Bool {
        switch self {
        case .configuring, .previewing, .previewInterrupted, .countdown, .recording, .finishing:
            true
        case .checkingPermission, .permissionDenied, .permissionRestricted, .interrupted, .failed, .finished, .closed:
            false
        }
    }
}

/// Inputs to the recorder state machine.
public enum RecordingEvent: Sendable, Equatable {
    /// Permission answers. Valid only from `.checkingPermission`.
    case permissionGranted
    case permissionDenied
    case permissionRestricted
    /// The capture session is running. `.configuring` -> `.previewing`; absorbed by `.previewInterrupted`.
    case configured
    /// Start. Valid only from `.previewing` -> `.countdown(remaining: settings.countdown.seconds)`.
    case startTapped
    /// One second passed. `.countdown(n)` with n > 0 -> `.countdown(n - 1)`; ignored at 0.
    case countdownTick
    /// Cancel the countdown. `.countdown(n)` with n > 0 -> `.previewing`; ignored at 0.
    case countdownCancelled
    /// The writer for `destination` started. Valid only from `.countdown(remaining: 0)`
    /// -> `.recording(elapsed: 0, destination:)`.
    case recordingStarted(destination: URL)
    /// Elapsed recording time. Valid only from `.recording`; never lowers it; NaN/negative/infinite ignored.
    case elapsed(TimeInterval)
    /// Stop. `.recording` -> `.finishing(interrupted: false, ...)`; `.countdown(n)` (any n, including 0)
    /// -> `.previewing`.
    case stopTapped
    /// The duration cap or the free-space reserve was reached. `.recording` -> `.finishing(interrupted: false, ...)`;
    /// ignored during the countdown (the model re-checks after `recordingStarted`).
    case limitReached
    /// The ClipWriter for this URL reported `.stopped` mid-recording (a dead writer).
    /// `.recording` with the same destination -> `.failed(.writerFailed)`; any other URL is ignored.
    case writerStopped(URL)
    /// The writer for this URL finished. Valid only from `.finishing` with the same destination.
    case writerFinished(URL, duration: TimeInterval)
    /// The writer for this URL failed. `.recording`/`.finishing` with the same destination -> `.failed(.writerFailed)`.
    case writerFailed(URL)
    /// A capture/setup failure. `.configuring`, `.previewing`, `.previewInterrupted`, `.countdown` -> `.failed`.
    /// `.recording`: `.cameraUnavailable` -> `.finishing(interrupted: true, ...)` (keep what was written), any
    /// other failure -> `.failed`. Ignored while finishing (the writer decides).
    case failed(RecordingFailure)
    /// System interruption (call, Siri, camera taken by another app). `.configuring`/`.previewing`/`.countdown`
    /// -> `.previewInterrupted` (a late `configured` is absorbed there); `.recording` -> `.finishing(interrupted: true, ...)`.
    case interruptionBegan
    /// The interruption ended (or the app came back to the foreground). `.previewInterrupted` -> `.previewing`.
    case interruptionEnded
    /// The app left the foreground. Same as `interruptionBegan`.
    case backgrounded
    /// "Analyze what was recorded". `.interrupted(clip: url)` -> `.finished(url)`; ignored when clip is nil.
    case analyzeInterrupted
    /// "Discard" after an interruption. `.interrupted` -> `.configuring` (the camera is set up again).
    case discard
    /// Dismiss the recorder. From every phase -> `.closed`.
    case close
    /// "Try again" after a failure. `.failed` -> `.configuring`.
    case retry
}

/// Pure, total transition function. Invalid (phase, event) pairs return the phase unchanged.
public enum RecordingReducer {
    public static func reduce(
        _ phase: RecordingPhase, event: RecordingEvent, settings: RecordingSettings = .standard
    ) -> RecordingPhase {
        if event == .close { return .closed }
        switch (phase, event) {
        // Permission
        case (.checkingPermission, .permissionGranted): return .configuring
        case (.checkingPermission, .permissionDenied): return .permissionDenied
        case (.checkingPermission, .permissionRestricted): return .permissionRestricted

        // Configuring and preview. An interruption while configuring pauses like a preview; a late `configured`
        // is then absorbed by `.previewInterrupted` (default branch) and `interruptionEnded` resumes the preview.
        case (.configuring, .configured): return .previewing
        case (.previewing, .startTapped): return .countdown(remaining: settings.countdown.seconds)
        case (.configuring, .interruptionBegan), (.configuring, .backgrounded),
            (.previewing, .interruptionBegan), (.previewing, .backgrounded),
            (.countdown, .interruptionBegan), (.countdown, .backgrounded):
            return .previewInterrupted
        case (.previewInterrupted, .interruptionEnded): return .previewing

        // Countdown. At 0 the writer has been asked to start: ticks and cancel are ignored, Stop still backs out.
        // `limitReached` is ignored here (the model re-checks after `recordingStarted`).
        case (.countdown(let remaining), .countdownTick) where remaining > 0:
            return .countdown(remaining: remaining - 1)
        case (.countdown(let remaining), .countdownCancelled) where remaining > 0:
            return .previewing
        case (.countdown, .stopTapped): return .previewing
        case (.countdown(0), .recordingStarted(let destination)):
            return .recording(elapsed: 0, destination: destination)

        // Capture/setup failures before recording.
        case (.configuring, .failed(let failure)), (.previewing, .failed(let failure)),
            (.previewInterrupted, .failed(let failure)), (.countdown, .failed(let failure)):
            return .failed(failure)

        // Recording
        case (.recording(let current, let destination), .elapsed(let value)):
            guard value.isFinite, value >= 0 else { return phase }
            return .recording(elapsed: max(current, value), destination: destination)
        case (.recording(_, let destination), .stopTapped), (.recording(_, let destination), .limitReached):
            return .finishing(interrupted: false, destination: destination)
        case (.recording(_, let destination), .interruptionBegan), (.recording(_, let destination), .backgrounded),
            (.recording(_, let destination), .failed(.cameraUnavailable)):
            // Camera loss keeps what was written: offered as an interrupted clip.
            return .finishing(interrupted: true, destination: destination)
        case (.recording, .failed(let failure)):
            return .failed(failure)
        case (.recording(_, let destination), .writerStopped(let url)) where url == destination:
            return .failed(.writerFailed)
        case (.recording(_, let destination), .writerFailed(let url)) where url == destination:
            return .failed(.writerFailed)

        // Finishing: only this destination's writer decides; failures, interruptions and its `.stopped` are ignored.
        case (.finishing(_, let destination), .writerFailed(let url)) where url == destination:
            return .failed(.writerFailed)
        case (.finishing(let interrupted, let destination), .writerFinished(let url, let duration)) where url == destination:
            let tooShort = settings.limits.isTooShort(duration: duration)
            if interrupted { return .interrupted(clip: tooShort ? nil : url) }
            return tooShort ? .failed(.tooShort) : .finished(url)

        // After an interrupted recording
        case (.interrupted(let clip?), .analyzeInterrupted): return .finished(clip)
        case (.interrupted, .discard): return .configuring

        // After a failure
        case (.failed, .retry): return .configuring

        default: return phase
        }
    }
}
