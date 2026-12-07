import Foundation
import Observation
import SquatCore
import SquatPipeline
import SwiftUI
import Synchronization

// M5 C9: drives `RecordingReducer` from camera events, user actions, the scene phase and a clock.
// Contract pinned by Tests/SquatUITests/RecordingModelTests.swift. Summary:
//
// Inputs. `handle(_: CameraEvent)` and `handle(_: FramingObservation)` are the single synchronous entry points;
// `prepare()` starts consuming `camera.events`, `camera.observations` and `clock.ticks()` and routes each element to
// them. User actions and `scenePhaseChanged(_:)` are synchronous too. Every phase change goes through the reducer.
//
// Permission (`prepare()`). `.authorized` -> permissionGranted; `.notDetermined` -> `requestAccess()` exactly once
// per model (a second `prepare()` never asks again), false -> permissionDenied; `.denied` -> permissionDenied;
// `.restricted` -> permissionRestricted. On grant: `configure(position: cameraPosition)` then `startPreview()`;
// `.configured` (from the camera) -> previewing.
//
// Countdown. `startCountdown()` (only from previewing): a fresh `storage.freeBytes()` read must pass `limits.canStart`, else
// `.failed(.lowStorage)`. Then `.countdown(countdownLength)`; one `countdownTick` per whole second of clock time
// since Start. In the step that reaches 0: `store.makeRecordingDestination()` then `camera.startRecording(to:)`.
// The destination throwing -> `.failed(.lowStorage)` when free space is below the reserve, else
// `.failed(.writerFailed)`. `cancelCountdown()` / `stop()` / an interruption back out.
// A `recordingStarted(url)` for any URL other than the one awaited at countdown(0) (late after Stop/an
// interruption, or stale) is ignored by the phase, and the model calls `cancelRecording(at: url)` and
// `store.discard(url)` for it. `cancelRecording` is never called for the current writer by that path.
// At countdown(0), `writerFailed(url)`/`writerStopped(url)` of the awaited writer -> `.failed(.writerFailed)`, and the
// awaited writer is cancelled and discarded. Watchdog (checked on ticks): no `recordingStarted` by
// `clock.now >= countdown(0) time + CaptureTimeouts.writerStart` -> the same. The deadline belongs to the awaited
// writer and is cleared with it, so an earlier attempt's deadline never applies to the next one.
//
// Recording. Start time = `clock.now` when `recordingStarted` is handled. On each tick: `.elapsed(now - start)`;
// `showsLimitWarning = limits.shouldWarn(elapsed:)` (false outside recording); `limits.shouldStop(elapsed:freeBytes:)`
// -> `.limitReached` + `stopRecording()` (low space is a NORMAL finish, never `.failed(.lowStorage)`). The free space
// read on ticks is throttled to one per `ThrottledStorageChecker.defaultInterval` (2 s) of clock time, so low space is
// caught within 2 s plus one tick; it is read fresh right after `recordingStarted` (and the throttle restarts, so the
// first recording tick reads too), at Start and at the writer request.
// `stop()` -> `.stopTapped` + `stopRecording()`.
// `thermal(.shutdown)` while recording -> finalize like `limitReached`.
//
// Writers. `writerStopped(url)` of the current writer -> `.failed(.writerFailed)` at once, `cancelRecording(at: url)`,
// `store.discard(url)`. `writerFailed(url)` -> `.failed(.writerFailed)` + discard. `writerFinished`: kept clip ->
// `.finished(url)` + `onRecorded(url)` exactly once (held while the scene is `.background` and delivered on the next
// `.active`; `.inactive` does not release it; closing while held discards the clip); too short -> `.failed(.tooShort)` / `.interrupted(clip: nil)` and
// discard. Events for other URLs change nothing (no discard of the current clip, no `onRecorded`). A writer death
// is never reported as `.cameraUnavailable`.
//
// Interruptions. Sources: capture interruption (`interruptionBegan`/`Ended`) and the scene (`.background` begins,
// `.active` ends; `.inactive` is ignored). The reducer gets `interruptionBegan`/`backgrounded` when the first source
// begins and `interruptionEnded` only when ALL sources have ended. While recording, the first source stops at once:
// `stopRecording()` (once) inside a background task. The task ends on every outcome (writerFinished, writerFailed,
// close, expiry); expiry -> `cancelRecording(at:)`, `store.discard`, `.failed(.writerFailed)`.
// When all sources end in `.previewInterrupted`: session running -> `interruptionEnded`; if the interruption began
// while configuring and the session is not running -> `.failed(.configurationFailed)`.
// `runtimeError`: configuring -> `.failed(.configurationFailed)`; previewing/countdown -> `.failed(.cameraUnavailable)`;
// recording -> `.failed(.cameraUnavailable)` (the reducer keeps what was written) + `stopRecording()`.
//
// After a run. `analyzeInterrupted()` -> `.finished(clip)` + `onRecorded(clip)` once. `discard()` discards the
// interrupted clip; `discard()`/`retry()` -> configuring, then `.configured` at once when `camera.isSessionRunning`,
// otherwise `configure(position:)` again and wait for the camera's `.configured`.
// `close()` from any phase: closed; cancels the countdown/recording (`cancelRecording(at:)` + discard of an
// in-progress or interrupted clip, never of a clip already handed to `onRecorded`), ends background tasks,
// `stopPreview()`, stops consuming. Everything delivered afterwards is ignored.
//
// Guide. Observations feed a `FramingGuide`; `guideStatus` is its output. `guideInterval` =
// `LiveFrameGate.interval(isRecording:thermalState:)` (serious -> 2 Hz); critical/shutdown -> `isGuideActive == false`
// (observations ignored, recording continues). Whenever `guideInterval` or `isGuideActive` changes, the model calls
// `camera.setGuide(interval:isActive:)` once (never repeated without a change, never after close; the controller is
// assumed to start at the preview rate, active).
//
// Implementation choices beyond the pinned contract (C9 engineer):
// - Leaving `countdown(0)` other than into `.recording` (Stop, interruption, failure, close) cancels the writer that
//   was requested and discards its destination right away, without waiting for a late `recordingStarted` (which is
//   still cancelled and discarded if it arrives; both calls are idempotent).
// - When all interruption sources end in `.previewInterrupted` with the session NOT running and the interruption did
//   not begin while configuring, the model calls `startPreview()` and resumes on the camera's next `.configured`
//   (only while no source is on; a new source cancels the pending resume).
// - T4.5 finishing watchdog (checked on ticks): in `.finishing` with the scene not backgrounded, no writer event by
//   `clock.now >= finishing start + CaptureTimeouts.writerFinish` -> `cancelRecording(at:)`, `store.discard`,
//   `.failed(.writerFailed)`. While backgrounded only the background-task expiry applies; returning to `.active`
//   while still finishing restarts the timeout from that moment.
// - A scene `.background` while already finishing a normal Stop or limit finish also holds one background task until
//   the writer is done (expiry: cancel, discard, `.failed(.writerFailed)`).
// - `runtimeError` while the preview is interrupted: `.configurationFailed` if that interruption began while
//   configuring, else `.cameraUnavailable`.
// - Switching the camera restarts the framing guide (`guideStatus` back to `.waiting`).
// - `stopPreview()` on close only when the camera was set up (permission granted).
// - C13 failed camera switch: a `runtimeError` after `switchCamera()` and before the camera's next `.configured`
//   reverts `cameraPosition` to the camera that was working (and restarts the guide); the next `retry()` always calls
//   `configure(position:)` + `startPreview()` with it, even if the session reports running (the controller's last
//   configure was the failed camera). Several switches before a `.configured` revert to the last confirmed camera,
//   including A -> B -> A (the position is unchanged but the retry still reconfigures it).

@MainActor @Observable
public final class RecordingModel {
    public private(set) var phase: RecordingPhase = .initial
    /// D5. Applies to the next `startCountdown()`.
    public var countdownLength: CountdownLength = .standard
    public private(set) var cameraPosition: CameraPosition = .front
    /// True inside `[warnAt, maxDuration)` while recording.
    public private(set) var showsLimitWarning = false
    public private(set) var guideStatus: FramingStatus = .waiting
    /// False under thermal critical/shutdown (the guide is stopped).
    public private(set) var isGuideActive = true
    /// The live-pipeline interval C11 applies (`LiveFramingPipeline.minInterval`).
    public private(set) var guideInterval: TimeInterval = LiveFrameGate.previewInterval

    /// True from configuring through finishing.
    public var isBusy: Bool { phase.isBusy }
    /// Permission denied: offer a link to Settings.
    public var offersSettings: Bool { phase == .permissionDenied }
    /// Permission denied or restricted: offer importing a video instead.
    public var offersImport: Bool { phase == .permissionDenied || phase == .permissionRestricted }

    @ObservationIgnored private let camera: any CameraCapturing
    @ObservationIgnored private let authorizer: any CameraAuthorizing
    @ObservationIgnored private let store: any VideoStore
    /// Free-space reads: throttled on ticks (`ThrottledStorageChecker.defaultInterval`), fresh at Start, at the
    /// writer request and right after `recordingStarted`.
    @ObservationIgnored private let storage: ThrottledStorageChecker
    @ObservationIgnored private let backgroundTasks: any BackgroundTaskRunning
    @ObservationIgnored private let clock: any RecordingClock
    @ObservationIgnored private let limits: RecordingLimits
    @ObservationIgnored private let framing: FramingConfiguration
    @ObservationIgnored private let onRecorded: @MainActor (URL) -> Void

    // MARK: Bookkeeping (not observed)

    /// The stream consumers (events, observations, ticks). Cancelled by `close()`, or when the model is released.
    @ObservationIgnored private let streamTasks = StreamTasks()
    @ObservationIgnored private var isConsuming = false
    /// `requestAccess()` is asked at most once per model.
    @ObservationIgnored private var permissionRequested = false
    /// True once permission was granted and the camera was asked to configure (so close stops the preview).
    @ObservationIgnored private var cameraActive = false
    /// `clock.now` at Start, and the countdown length it started with.
    @ObservationIgnored private var countdownStart: TimeInterval?
    @ObservationIgnored private var countdownTotal = CountdownLength.standard.seconds
    /// The destination handed to `startRecording(to:)` at countdown(0), until its `recordingStarted` arrives.
    @ObservationIgnored private var awaitedDestination: URL?
    /// Writer-start watchdog: `clock.now` at countdown(0) + `CaptureTimeouts.writerStart`. Tied to
    /// `awaitedDestination` (cleared with it), so a deadline from an earlier attempt never applies to the next.
    @ObservationIgnored private var writerStartDeadline: TimeInterval?
    /// Finishing watchdog (T4.5): `clock.now` when `.finishing` began (or the scene last became `.active` while
    /// finishing) + `CaptureTimeouts.writerFinish`. Checked on ticks only while the scene is not backgrounded;
    /// cleared whenever the phase leaves `.finishing`.
    @ObservationIgnored private var writerFinishDeadline: TimeInterval?
    /// `clock.now` when the current writer's `recordingStarted` was handled.
    @ObservationIgnored private var recordingStart: TimeInterval?
    @ObservationIgnored private var thermal: ThermalLevel = .nominal
    @ObservationIgnored private var guide: FramingGuide
    /// Interruption sources currently on.
    @ObservationIgnored private var captureInterrupted = false
    @ObservationIgnored private var sceneBackgrounded = false
    /// The current interruption began while configuring.
    @ObservationIgnored private var interruptedWhileConfiguring = false
    /// All sources ended with the session not running: resume on the camera's next `.configured`.
    @ObservationIgnored private var resumeOnConfigured = false
    /// The background task held while a writer finishes (at most one).
    @ObservationIgnored private var backgroundTask: BackgroundTaskToken?
    /// Clips handed to `onRecorded`: never handed over twice, never discarded by the model.
    @ObservationIgnored private var handedOver: Set<URL> = []
    /// A finished clip whose `onRecorded` waits for the scene to become `.active` again.
    @ObservationIgnored private var heldHandOver: URL?
    /// The guide settings last sent to the camera (the controller starts at the preview rate, active).
    @ObservationIgnored private var sentGuide = GuideSetting(interval: LiveFrameGate.previewInterval, isActive: true)
    /// The last camera confirmed by `.configured` while a switch away from it awaits its own `.configured`.
    @ObservationIgnored private var switchedFrom: CameraPosition?
    /// A failed switch was reverted: the next restart must configure the working camera again.
    @ObservationIgnored private var needsReconfigure = false

    public init(
        camera: any CameraCapturing,
        authorizer: any CameraAuthorizing,
        store: any VideoStore,
        storage: any StorageChecking,
        backgroundTasks: any BackgroundTaskRunning,
        clock: any RecordingClock,
        limits: RecordingLimits = .standard,
        framing: FramingConfiguration = FramingConfiguration(),
        onRecorded: @escaping @MainActor (URL) -> Void
    ) {
        self.camera = camera
        self.authorizer = authorizer
        self.store = store
        self.storage = ThrottledStorageChecker(storage: storage, clock: clock)
        self.backgroundTasks = backgroundTasks
        self.clock = clock
        self.limits = limits
        self.framing = framing
        self.onRecorded = onRecorded
        self.guide = FramingGuide(configuration: framing)
    }

    // MARK: Permission

    /// Resolves the permission, configures the camera and starts consuming events, observations and ticks.
    public func prepare() async {
        guard phase == .checkingPermission else { return }
        startConsuming()
        switch authorizer.status() {
        case .authorized:
            grantAccess()
        case .denied:
            send(.permissionDenied)
        case .restricted:
            send(.permissionRestricted)
        case .notDetermined:
            guard !permissionRequested else { return }
            permissionRequested = true
            let granted = await authorizer.requestAccess()
            guard phase == .checkingPermission else { return }  // closed while the prompt was up
            if granted { grantAccess() } else { send(.permissionDenied) }
        }
    }

    private func grantAccess() {
        send(.permissionGranted)
        guard phase == .configuring else { return }
        cameraActive = true
        camera.configure(position: cameraPosition)
        camera.startPreview()
    }

    private func startConsuming() {
        guard !isConsuming, phase != .closed else { return }
        isConsuming = true
        let events = camera.events
        let observations = camera.observations
        let ticks = clock.ticks()
        streamTasks.add(Task { @MainActor [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        })
        streamTasks.add(Task { @MainActor [weak self] in
            for await observation in observations {
                guard let self else { return }
                self.handle(observation)
            }
        })
        streamTasks.add(Task { @MainActor [weak self] in
            for await _ in ticks {
                guard let self else { return }
                self.tick()
            }
        })
    }

    // MARK: User actions

    public func startCountdown() {
        guard phase == .previewing else { return }
        guard limits.canStart(freeBytes: storage.freshFreeBytes()) else {
            send(.failed(.lowStorage))
            return
        }
        countdownStart = clock.now
        countdownTotal = countdownLength.seconds
        send(.startTapped)
    }

    public func cancelCountdown() {
        send(.countdownCancelled)
    }

    public func stop() {
        switch phase {
        case .recording:
            send(.stopTapped)
            camera.stopRecording()
        case .countdown:
            send(.stopTapped)
        default:
            break
        }
    }

    public func analyzeInterrupted() {
        guard case .interrupted(let clip?) = phase else { return }
        send(.analyzeInterrupted)
        if phase == .finished(clip) { handOver(clip) }
    }

    public func discard() {
        guard case .interrupted(let clip) = phase else { return }
        if let clip { discardClip(clip) }
        send(.discard)
        restartCamera()
    }

    public func retry() {
        guard case .failed = phase else { return }
        send(.retry)
        restartCamera()
    }

    /// After discard/retry (now configuring): back to the preview at once when the session still runs, otherwise
    /// set the camera up again and wait for its `.configured`.
    private func restartCamera() {
        guard phase == .configuring else { return }
        cameraActive = true
        if camera.isSessionRunning, !needsReconfigure {
            send(.configured)
        } else {
            needsReconfigure = false
            camera.configure(position: cameraPosition)
            camera.startPreview()
        }
    }

    public func close() {
        guard phase != .closed else { return }
        switch phase {
        case .recording(_, let destination), .finishing(_, let destination):
            camera.cancelRecording(at: destination)
            discardClip(destination)
        case .interrupted(let clip?):
            discardClip(clip)
        default:
            break
        }
        if let held = heldHandOver {  // finished but never handed over
            heldHandOver = nil
            discardClip(held)
        }
        send(.close)  // also cancels a writer requested at countdown(0) and ends a background task
        if cameraActive { camera.stopPreview() }
        cameraActive = false
        streamTasks.cancelAll()
    }

    /// Previewing only: toggles front/back and reconfigures.
    public func switchCamera() {
        guard phase == .previewing else { return }
        if switchedFrom == nil { switchedFrom = cameraPosition }
        // Kept even when this lands back on the confirmed camera: that configure is unconfirmed too (A -> B -> A),
        // so a failure before its `.configured` must still reconfigure on retry.
        cameraPosition = cameraPosition == .front ? .back : .front
        restartGuide()
        camera.configure(position: cameraPosition)
    }

    private func restartGuide() {
        guide = FramingGuide(configuration: framing)
        guideStatus = .waiting
    }

    /// A `runtimeError` while a switch is unconfirmed: the switch failed, go back to the camera that worked.
    private func revertFailedSwitch() {
        guard let previous = switchedFrom else { return }
        switchedFrom = nil
        cameraPosition = previous
        needsReconfigure = true
        restartGuide()
    }

    public func scenePhaseChanged(_ scenePhase: ScenePhase) {
        guard phase != .closed else { return }
        switch scenePhase {
        case .background:
            guard !sceneBackgrounded else { return }
            sceneBackgrounded = true
            interruptionSourceBegan(.backgrounded)
        case .active:
            guard sceneBackgrounded else { return }
            sceneBackgrounded = false
            // Back in the foreground while still finishing: a full watchdog timeout from now.
            if case .finishing = phase { writerFinishDeadline = clock.now + CaptureTimeouts.writerFinish }
            releaseHeldHandOver()
            interruptionSourceEnded()
        default:
            break  // `.inactive` (Control Center, notification pull-down) is not backgrounding
        }
    }

    // MARK: Inputs

    func handle(_ event: CameraEvent) {
        guard phase != .closed else { return }
        switch event {
        case .configured:
            switchedFrom = nil
            if phase == .previewInterrupted, resumeOnConfigured, !captureInterrupted, !sceneBackgrounded {
                resumeOnConfigured = false
                send(.interruptionEnded)
            } else {
                send(.configured)
            }

        case .recordingStarted(let url):
            if isAwaitedWriter(url) {
                awaitedDestination = nil
                writerStartDeadline = nil
                recordingStart = clock.now
                send(.recordingStarted(destination: url))
                evaluateLimits(elapsed: 0, freeBytes: storage.freshFreeBytes())
                // The tick throttle starts at the first recording tick, so a drop right after Start is seen on it.
                storage.invalidate()
            } else if url != currentDestination {
                camera.cancelRecording(at: url)
                discardClip(url)
            }

        case .writerFinished(let url, let duration):
            guard case .finishing(_, let destination) = phase, destination == url else { return }
            send(.writerFinished(url, duration: duration))
            switch phase {
            case .finished(let clip): handOver(clip)
            case .failed(.tooShort), .interrupted(clip: nil): discardClip(url)
            default: break
            }

        case .writerStopped(let url):
            if isAwaitedWriter(url) { giveUpAwaitedWriter(); return }
            guard case .recording(_, let destination) = phase, destination == url else { return }
            send(.writerStopped(url))
            camera.cancelRecording(at: url)
            discardClip(url)

        case .writerFailed(let url):
            if isAwaitedWriter(url) { giveUpAwaitedWriter(); return }
            guard url == currentDestination else { return }
            send(.writerFailed(url))
            discardClip(url)

        case .interruptionBegan:
            guard !captureInterrupted else { return }
            captureInterrupted = true
            interruptionSourceBegan(.interruptionBegan)

        case .interruptionEnded:
            guard captureInterrupted else { return }
            captureInterrupted = false
            interruptionSourceEnded()

        case .runtimeError:
            revertFailedSwitch()
            switch phase {
            case .configuring:
                send(.failed(.configurationFailed))
            case .previewInterrupted:
                send(.failed(interruptedWhileConfiguring ? .configurationFailed : .cameraUnavailable))
            case .previewing, .countdown:
                send(.failed(.cameraUnavailable))
            case .recording:
                send(.failed(.cameraUnavailable))  // -> finishing(interrupted: true): keep what was written
                camera.stopRecording()
            default:
                break
            }

        case .thermal(let level):
            thermal = level
            updateGuide()
            if level == .shutdown, case .recording = phase {
                send(.limitReached)
                camera.stopRecording()
            }
        }
    }

    func handle(_ observation: FramingObservation) {
        guard phase != .closed, isGuideActive else { return }
        let status = guide.update(observation)
        if status != guideStatus { guideStatus = status }
    }

    // MARK: Clock

    private func tick() {
        guard phase != .closed else { return }
        let now = clock.now
        switch phase {
        case .countdown(let remaining) where remaining > 0:
            guard let start = countdownStart, now.isFinite else { return }
            let wholeSeconds = Int(max(0, (now - start).rounded(.down)))
            let target = max(0, countdownTotal - wholeSeconds)
            while case .countdown(let current) = phase, current > target {
                send(.countdownTick)
                if phase == .countdown(remaining: 0) { requestWriter() }
            }
        case .countdown(0):
            if let deadline = writerStartDeadline, awaitedDestination != nil, now >= deadline {
                giveUpAwaitedWriter()
            }
        case .finishing(_, let destination):
            if !sceneBackgrounded, let deadline = writerFinishDeadline, now >= deadline {
                giveUpFinishingWriter(destination)
            }
        case .recording:
            guard let start = recordingStart else { return }
            let elapsed = now - start
            send(.elapsed(elapsed))
            if let value = phase.elapsed { evaluateLimits(elapsed: value, freeBytes: storage.throttledFreeBytes()) }
        default:
            break
        }
    }

    /// countdown(0): a fresh destination, then the writer.
    private func requestWriter() {
        do {
            let url = try store.makeRecordingDestination()
            awaitedDestination = url
            writerStartDeadline = clock.now + CaptureTimeouts.writerStart
            camera.startRecording(to: url)
        } catch {
            send(.failed(limits.canStart(freeBytes: storage.freshFreeBytes()) ? .writerFailed : .lowStorage))
        }
    }

    /// While recording: the warning, then the duration cap / free-space reserve (a normal finish).
    private func evaluateLimits(elapsed: TimeInterval, freeBytes: @autoclosure () -> Int64) {
        guard case .recording = phase else { return }
        let warn = limits.shouldWarn(elapsed: elapsed)
        if warn != showsLimitWarning { showsLimitWarning = warn }
        if limits.shouldStop(elapsed: elapsed, freeBytes: freeBytes()) {
            send(.limitReached)
            camera.stopRecording()
        }
    }

    // MARK: Interruptions

    /// A source turned on (its flag is already set). Only the first active source reaches the reducer.
    private func interruptionSourceBegan(_ event: RecordingEvent) {
        let othersActive = (captureInterrupted ? 1 : 0) + (sceneBackgrounded ? 1 : 0) > 1
        if event == .backgrounded, case .finishing = phase {
            beginBackgroundTaskIfNeeded()  // a Stop still finishing: keep the app alive for the writer
        }
        guard !othersActive else { return }
        resumeOnConfigured = false
        switch phase {
        case .configuring:
            interruptedWhileConfiguring = true
            send(event)
        case .recording:
            beginBackgroundTaskIfNeeded()
            send(event)  // -> finishing(interrupted: true)
            camera.stopRecording()
        default:
            send(event)
        }
    }

    /// A source turned off (its flag is already cleared). Resumes only when every source has ended.
    private func interruptionSourceEnded() {
        guard !captureInterrupted, !sceneBackgrounded else { return }
        let fromConfiguring = interruptedWhileConfiguring
        interruptedWhileConfiguring = false
        guard phase == .previewInterrupted else { return }
        if camera.isSessionRunning {
            send(.interruptionEnded)
        } else if fromConfiguring {
            send(.failed(.configurationFailed))
        } else {
            resumeOnConfigured = true
            camera.startPreview()
        }
    }

    private func beginBackgroundTaskIfNeeded() {
        guard backgroundTask == nil else { return }
        backgroundTask = backgroundTasks.begin { [weak self] in
            self?.backgroundTaskExpired()
        }
    }

    /// The system is about to suspend the app before the writer finished: give the clip up.
    private func backgroundTaskExpired() {
        guard backgroundTask != nil else { return }
        if case .finishing(_, let destination) = phase {
            camera.cancelRecording(at: destination)
            discardClip(destination)
            send(.writerFailed(destination))  // -> failed(.writerFailed); afterTransition ends the task
        }
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard let token = backgroundTask else { return }
        backgroundTask = nil
        backgroundTasks.end(token)
    }

    // MARK: Helpers

    /// The only place `phase` changes.
    private func send(_ event: RecordingEvent) {
        let settings = RecordingSettings(countdown: countdownLength, limits: limits)
        let next = RecordingReducer.reduce(phase, event: event, settings: settings)
        if next != phase { phase = next }
        afterTransition()
    }

    private func afterTransition() {
        // A writer requested at countdown(0) that will never be recorded into.
        if let awaited = awaitedDestination, phase != .countdown(remaining: 0) {
            awaitedDestination = nil
            writerStartDeadline = nil
            camera.cancelRecording(at: awaited)
            discardClip(awaited)
        }
        if case .recording = phase {} else {
            recordingStart = nil
            if showsLimitWarning { showsLimitWarning = false }
        }
        if case .finishing = phase {
            if writerFinishDeadline == nil { writerFinishDeadline = clock.now + CaptureTimeouts.writerFinish }
        } else {
            writerFinishDeadline = nil
            endBackgroundTask()
        }
        if phase != .previewInterrupted { resumeOnConfigured = false }
        updateGuide()
    }

    /// Recomputes `guideInterval`/`isGuideActive` from the phase and thermal level, and sends them to the camera
    /// once when either changed (never after close).
    private func updateGuide() {
        let isRecording: Bool
        if case .recording = phase { isRecording = true } else { isRecording = false }
        let interval = LiveFrameGate.interval(isRecording: isRecording, thermalState: thermal.processThermalState)
        let active = !(thermal == .critical || thermal == .shutdown)
        if interval != guideInterval { guideInterval = interval }
        if active != isGuideActive { isGuideActive = active }
        let setting = GuideSetting(interval: interval, isActive: active)
        guard phase != .closed, setting != sentGuide else { return }
        sentGuide = setting
        camera.setGuide(interval: interval, isActive: active)
    }

    /// countdown(0) and `url` is the writer asked for there.
    private func isAwaitedWriter(_ url: URL) -> Bool {
        guard case .countdown(0) = phase, let awaited = awaitedDestination else { return false }
        return awaited == url
    }

    /// The awaited writer died, or never started in time: `afterTransition` cancels and discards it.
    private func giveUpAwaitedWriter() {
        send(.failed(.writerFailed))
    }

    /// Foreground finishing watchdog fired: the writer never reported. Same outcome as a background-task expiry.
    private func giveUpFinishingWriter(_ destination: URL) {
        camera.cancelRecording(at: destination)
        discardClip(destination)
        send(.writerFailed(destination))  // -> failed(.writerFailed); afterTransition clears the deadline
    }

    /// The writer the phase is tied to (recording or finishing).
    private var currentDestination: URL? {
        switch phase {
        case .recording(_, let destination), .finishing(_, let destination): destination
        default: nil
        }
    }

    /// Delivers `onRecorded` exactly once; held while the scene is in the background.
    private func handOver(_ clip: URL) {
        guard !handedOver.contains(clip) else { return }
        if sceneBackgrounded {
            heldHandOver = clip
            return
        }
        heldHandOver = nil
        handedOver.insert(clip)
        onRecorded(clip)
    }

    private func releaseHeldHandOver() {
        guard let clip = heldHandOver else { return }
        heldHandOver = nil
        if phase == .finished(clip) { handOver(clip) }
    }

    private func discardClip(_ clip: URL) {
        guard !handedOver.contains(clip) else { return }
        store.discard(clip)
    }
}

private extension RecordingPhase {
    var elapsed: TimeInterval? {
        if case .recording(let elapsed, _) = self { elapsed } else { nil }
    }
}

private extension ThermalLevel {
    var processThermalState: ProcessInfo.ThermalState {
        switch self {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical, .shutdown: .critical
        }
    }
}

private struct GuideSetting: Equatable {
    var interval: TimeInterval
    var isActive: Bool
}

/// Holds the model's stream-consuming tasks; cancels them on `cancelAll()` or when released with the model
/// (so an un-closed model never leaves a task parked on a camera stream).
private final class StreamTasks: Sendable {
    private let tasks = Mutex<[Task<Void, Never>]>([])

    func add(_ task: Task<Void, Never>) {
        tasks.withLock { $0.append(task) }
    }

    func cancelAll() {
        let all = tasks.withLock { tasks in
            defer { tasks = [] }
            return tasks
        }
        all.forEach { $0.cancel() }
    }

    deinit { cancelAll() }
}
