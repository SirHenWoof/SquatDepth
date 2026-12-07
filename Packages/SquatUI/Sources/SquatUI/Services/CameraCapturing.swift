import Foundation
import SquatCore

// M5 C9: the recorder's service seams. Protocols and plain values only: no AVFoundation/UIKit here, so
// `RecordingModel` is driven by fakes in `swift test` (Tests/SquatUITests/Support/FakeCamera.swift).
// The iOS implementations arrive with C11 (CaptureSessionController) and C13 (wiring).

/// Which camera records (D1: front by default, switchable to the back camera).
public enum CameraPosition: Sendable, Equatable, CaseIterable {
    case front
    case back
}

/// The camera's system-pressure / thermal level. Mirrors `AVCaptureDevice.SystemPressureState.Level`
/// (which, unlike `ProcessInfo.ThermalState`, has `shutdown`).
public enum ThermalLevel: Sendable, Equatable, CaseIterable {
    case nominal
    case fair
    /// The framing guide drops to 2 Hz (`LiveFrameGate.thermalSeriousInterval`).
    case serious
    /// The framing guide stops; recording continues.
    case critical
    /// The camera is about to shut down: the clip is finalized like a normal stop.
    case shutdown
}

/// Capture timing the model enforces on the controller.
public enum CaptureTimeouts {
    /// Writer-start watchdog: if `.recordingStarted` for the awaited destination has not arrived this many seconds
    /// of clock time after countdown(0), the model gives the writer up (`cancelRecording(at:)`, discard,
    /// `.failed(.writerFailed)`).
    public static let writerStart: TimeInterval = 5
    /// Finishing watchdog (T4.5): in the foreground, no writer event this many seconds after `.finishing` began
    /// -> cancel the writer, discard the clip, `.failed(.writerFailed)`.
    /// TODO(engineer): must be 15 (stub value so the tests compile and fail).
    public static let writerFinish: TimeInterval = 0
}

/// What the capture controller reports. Writer events carry the writer's destination URL, so the model can tell
/// the current writer from a stale one.
public enum CameraEvent: Sendable, Equatable {
    /// The capture session is running. Emitted once per `configure`/`startPreview` as soon as the session runs,
    /// EVEN IF it was already running (the model may wait for it after any `startPreview()`).
    case configured
    /// The writer for this URL accepted its first frame.
    case recordingStarted(URL)
    /// The writer for this URL finished. `duration` = last accepted timestamp - first accepted timestamp + one
    /// frame duration (measured by the controller from the frames it appended).
    case writerFinished(URL, duration: TimeInterval)
    /// `ClipWriter.append` returned `.stopped`: the writer for this URL is dead. May arrive BEFORE
    /// `.recordingStarted` for that URL (the writer died before accepting a frame).
    case writerStopped(URL)
    /// Finishing (or creating/starting) the writer for this URL failed. May arrive BEFORE `.recordingStarted` for
    /// that URL (e.g. the ClipWriter could not be created).
    case writerFailed(URL)
    /// The capture session was interrupted (call, Siri, camera taken by another app).
    case interruptionBegan
    /// The capture interruption ended. `isSessionRunning` is already true when this is emitted.
    case interruptionEnded
    /// `AVCaptureSessionRuntimeError` (or the session could not be configured).
    case runtimeError
    /// The camera's system pressure changed.
    case thermal(ThermalLevel)
}

/// The capture controller. Every command returns at once (the work happens on the controller's own queue);
/// outcomes arrive on `events`.
///
/// Contract (C11 implements it; `RecordingModel` relies on it):
/// - One controller per `RecordingModel`. `events` and `observations` are single-use streams: each is iterated by
///   exactly one consumer for the controller's lifetime and is never recreated.
/// - `startPreview()` (and `configure(position:)`) always lead to exactly one `.configured` once the session runs,
///   even when it was already running.
/// - `isSessionRunning` is true by the time `.interruptionEnded` is emitted.
/// - The controller never finishes or cancels a writer unasked: only `stopRecording()` finishes and only
///   `cancelRecording(at:)` cancels. (A writer may still die on its own: `.writerStopped`/`.writerFailed`.)
/// - Every `startRecording(to:)` ends in exactly one `.writerFinished(url, ...)` or `.writerFailed(url)` unless it is
///   cancelled with `cancelRecording(at: url)`. `.writerFailed`/`.writerStopped` may arrive before `.recordingStarted`.
/// - `setGuide(interval:isActive:)` is applied to the live framing pipeline (`LiveFramingPipeline.minInterval`;
///   `isActive == false` stops feeding frames to it).
/// - The controller starts with the guide at `LiveFrameGate.previewInterval`, active (the model's baseline), and
///   emits `.thermal(current)` right after configuring when the current level is not nominal.
public protocol CameraCapturing: Sendable {
    /// Controller events. Single-use: consumed by exactly one `RecordingModel`.
    var events: AsyncStream<CameraEvent> { get }
    /// Live framing observations (from `LiveFramingPipeline`). Single-use: consumed by exactly one `RecordingModel`.
    var observations: AsyncStream<FramingObservation> { get }
    /// True while the capture session is running (not interrupted, not stopped). True when `.interruptionEnded`
    /// is emitted.
    var isSessionRunning: Bool { get }
    /// Sets up (or switches) the camera. `.configured` follows once the session runs, `.runtimeError` on failure.
    func configure(position: CameraPosition)
    /// Starts (or restarts) the session. Always followed by one `.configured` once running, even if already running.
    func startPreview()
    func stopPreview()
    /// Creates a ClipWriter at `url` and starts appending; `.recordingStarted(url)` follows the first frame. Ends in
    /// exactly one `.writerFinished(url, ...)` or `.writerFailed(url)` unless cancelled.
    func startRecording(to url: URL)
    /// Stops appending and finishes the current writer; `.writerFinished`/`.writerFailed` follow.
    func stopRecording()
    /// Cancels the writer for `url` (deleting its file) if it is the current one; no-op for any other URL.
    func cancelRecording(at url: URL)
    /// The framing guide's rate and on/off state. The model calls this whenever either value changes (recording
    /// start/stop, thermal level); the controller applies `interval` as `LiveFramingPipeline.minInterval` and stops
    /// feeding the pipeline while `isActive` is false.
    func setGuide(interval: TimeInterval, isActive: Bool)
}

/// Camera permission.
public enum CameraAuthorizationStatus: Sendable, Equatable, CaseIterable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

public protocol CameraAuthorizing: Sendable {
    func status() -> CameraAuthorizationStatus
    /// Shows the system prompt (only meaningful while `.notDetermined`). True when access was granted.
    func requestAccess() async -> Bool
}

/// Identifies one background task.
public struct BackgroundTaskToken: Hashable, Sendable {
    public let id: Int
    public init(id: Int) { self.id = id }
}

/// `UIApplication.beginBackgroundTask(expirationHandler:)` / `endBackgroundTask(_:)`.
public protocol BackgroundTaskRunning: Sendable {
    /// `expiration` runs on the main actor when the system is about to suspend the app.
    @MainActor func begin(expiration: @escaping @MainActor @Sendable () -> Void) -> BackgroundTaskToken
    /// Must be called exactly once per `begin`, on every path (including after expiration).
    @MainActor func end(_ token: BackgroundTaskToken)
}

/// Free space on the volume holding the recording workspace.
public protocol StorageChecking: Sendable {
    func freeBytes() -> Int64
}

/// The recorder's time source.
public protocol RecordingClock: Sendable {
    /// Monotonic seconds (any origin).
    var now: TimeInterval { get }
    /// Periodic wake-ups (a few per second in production). The model consumes this ONE stream for its lifetime and
    /// derives everything from `now` on each tick: the countdown from whole seconds since Start, the elapsed
    /// recording time from `now - start`.
    func ticks() -> AsyncStream<Void>
}
