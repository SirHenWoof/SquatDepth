#if os(iOS)
import AVFoundation
import CoreMedia
import Foundation
import SquatCore
import Synchronization

// C11: the AVCaptureSession adapter (device only; nothing here runs in `swift test` on macOS).
// The deterministic parts live in the pure helpers next to this file (CaptureFormatChooser, CaptureRotation,
// CaptureEvents, ClipTimeline/CaptureRecordingTracker, StorageReader) and are unit-tested there.
//
// Contract (SquatUI CameraCapturing doc comments + plan notes):
// - Session: front camera by default (D1), no audio input (D3), one AVCaptureVideoDataOutput (D9) feeding BOTH the
//   ClipWriter and the LiveFramingPipeline. Format via CaptureFormatChooser (SDR 8-bit 420v/420f, 30 fps); video HDR
//   off. Buffers stay in sensor orientation; rotation from AVCaptureDevice.RotationCoordinator ->
//   CaptureRotation.writerRotation, transform from CaptureRotation.transform computed ONCE per camera/connection
//   setup (exact equality decides downscaler rebuilds).
// - Delegate order per frame: ClipWriter.append FIRST (results through CaptureRecordingTracker), then
//   pipeline.process(sampleBuffer:transform:) only while the guide is active.
// - Guide: starts at CaptureGuideSettings.initial; changes ONLY via setGuide(interval:isActive:).
// - One LiveFramingPipeline per session run, its observations forwarded into `observations` (single-use, lifetime of
//   the controller); always pipeline.finish() on stop/interruption.
// - startPreview/configure -> exactly one .configured once running (even if already running), then
//   CaptureInterruptionMapper.eventsAfterConfigure(pressure:). isSessionRunning true before .interruptionEnded.
// - Never finishes/cancels a writer unasked. Each startRecording -> exactly one writerFinished/writerFailed unless
//   cancelled (CaptureRecordingTracker.finishEvent). writerFailed/Stopped may precede recordingStarted.
//
// Threading (why `@unchecked Sendable` is sound):
// - `sessionQueue` (serial) owns the AVCaptureSession, the device/input, the rotation coordinator, the KVO
//   observation and every `session*` var below. Every public command and every notification hops onto it.
// - `captureQueue` (serial) runs the sample-buffer delegate. Recording changes (install / stop / cancel) are
//   dispatched sessionQueue -> captureQueue, so (a) they keep the order the commands were issued in and (b) they
//   never interleave with an `append` in flight: a writer is never finished or cancelled mid-append, so an append
//   that raced a Stop can never be misreported as `.writerStopped`, and the tracker sees every accepted frame.
// - `shared` (Mutex) holds what both queues and the finish tasks read: recorder, finishing writers, pipeline,
//   transform, guide. `running` (Mutex) backs `isSessionRunning`.
public final class CaptureSessionController: NSObject, @unchecked Sendable {
    public typealias PipelineFactory = @Sendable () -> LiveFramingPipeline

    /// Controller events. Single-use.
    public let events: AsyncStream<CaptureControllerEvent>
    /// Live framing observations, forwarded from each session's pipeline. Single-use.
    public let observations: AsyncStream<FramingObservation>
    private let eventContinuation: AsyncStream<CaptureControllerEvent>.Continuation
    private let observationContinuation: AsyncStream<FramingObservation>.Continuation

    /// For the preview layer (`AVCaptureVideoPreviewLayer(session:)`). Configure it only through this controller.
    public let session = AVCaptureSession()

    /// A `Sendable` handle for the recorder view (C12), as in Apple's AVCam: the view builds an
    /// `AVCaptureVideoPreviewLayer` on `previewSource.session`. The preview layer's connection mirrors the front
    /// camera automatically (`automaticallyAdjustsVideoMirroring` defaults to true); the recorded file is not mirrored.
    public var previewSource: CapturePreviewSource { CapturePreviewSource(session: session) }

    private let pipelineFactory: PipelineFactory
    private let sessionQueue = DispatchQueue(label: "SquatDepth.capture.session", qos: .userInitiated)
    private let captureQueue = DispatchQueue(label: "SquatDepth.capture.frames", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()

    // MARK: Shared state (both queues + finish tasks)

    private struct Recorder {
        let id: UUID
        let writer: ClipWriter
        var tracker: CaptureRecordingTracker
    }

    private struct Finishing {
        let url: URL
        let writer: ClipWriter
        var cancelled = false
    }

    private struct Shared {
        var recorder: Recorder?
        var finishing: [UUID: Finishing] = [:]
        var pipeline: LiveFramingPipeline?
        var transform: CGAffineTransform = .identity
        var guide = CaptureGuideSettings.initial
    }

    private let shared = Mutex(Shared())
    private let running = Mutex(false)

    // MARK: Session-queue state (touched only on `sessionQueue`)

    private struct Geometry {
        /// Stored (sensor-oriented) buffer size = the active format's dimensions.
        let width: Int
        let height: Int
        let rotation: ClipWriter.Rotation
    }

    private var sessionPosition: CaptureCameraPosition = .front
    private var sessionDevice: AVCaptureDevice?
    private var sessionInput: AVCaptureDeviceInput?
    private var sessionGeometry: Geometry?
    private var sessionRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var sessionPressureObservation: NSKeyValueObservation?
    private var sessionOutputAdded = false
    /// startPreview() was called and stopPreview() was not.
    private var sessionWantsRunning = false
    /// One per configure/startPreview not yet answered with `.configured`.
    private var sessionPendingConfigured = 0
    /// AV posted interruptionEnded; `.interruptionEnded` goes out once the session is confirmed running.
    private var sessionInterruptionEndPending = false
    /// The one automatic restart after a runtime error was used (reset by configure/startPreview).
    private var sessionRestartAttempted = false
    /// A `.runtimeError` went out for the current attempt (avoids duplicates from the synchronous check + the
    /// notification); reset by configure/startPreview and by a successful start.
    private var sessionRuntimeErrorReported = false
    /// Last thermal level reported (the model's baseline is nominal).
    private var sessionReportedThermal: CaptureThermalLevel = .nominal

    private var notificationTokens: [NSObjectProtocol] = []

    public init(pipelineFactory: @escaping PipelineFactory = { LiveFramingPipeline() }) {
        (events, eventContinuation) = AsyncStream.makeStream(of: CaptureControllerEvent.self)
        (observations, observationContinuation) = AsyncStream.makeStream(of: FramingObservation.self,
                                                                         bufferingPolicy: .bufferingNewest(1))
        self.pipelineFactory = pipelineFactory
        super.init()
        observeSessionNotifications()
    }

    deinit {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        shared.withLock { $0.pipeline }?.finish()
        eventContinuation.finish()
        observationContinuation.finish()
    }

    public var isSessionRunning: Bool {
        running.withLock { $0 }
    }

    // MARK: Commands (all return at once)

    public func configure(position: CaptureCameraPosition) {
        sessionQueue.async { [self] in
            resetAttemptFlags()
            sessionPendingConfigured += 1
            let switching = position != sessionPosition || sessionInput == nil
            if switching {
                guard configureSession(position: position) else {
                    if sessionInput != nil, session.isRunning {
                        // A failed SWITCH: the old camera was restored, but the model already shows the new
                        // position. Stop the session rather than keep showing a camera the model does not know
                        // about; `.runtimeError` sends the model to a failure whose retry configures its position
                        // again (isSessionRunning is false, so RecordingModel.restartCamera reconfigures).
                        sessionWantsRunning = false
                        session.stopRunning()
                        setRunning(false)
                        finishPipeline()
                    }
                    reportRuntimeError()
                    return
                }
                sessionPosition = position
                // New camera/connection: the old pipeline's in-flight result belongs to the previous camera.
                if session.isRunning { finishPipeline() }
            }
            sessionDidStartIfRunning()
        }
    }

    public func startPreview() {
        sessionQueue.async { [self] in
            resetAttemptFlags()
            sessionPendingConfigured += 1
            sessionWantsRunning = true
            if sessionInput == nil, !configureSession(position: sessionPosition) {
                reportRuntimeError()
                return
            }
            if !session.isRunning { session.startRunning() }  // blocking: why this lives on sessionQueue
            if session.isRunning {
                sessionDidStartIfRunning()
            } else if !session.isInterrupted {
                // Not interrupted (resume is automatic then) and not running: the start failed.
                reportRuntimeError()
            }
        }
    }

    public func stopPreview() {
        sessionQueue.async { [self] in
            sessionWantsRunning = false
            sessionPendingConfigured = 0
            sessionInterruptionEndPending = false
            if session.isRunning { session.stopRunning() }
            setRunning(false)
            finishPipeline()
            // The writer (if any) is left alone: only stopRecording/cancelRecording end it.
        }
    }

    public func startRecording(to url: URL) {
        sessionQueue.async { [self] in
            guard let geometry = sessionGeometry,
                  let writer = try? ClipWriter(url: url, width: geometry.width, height: geometry.height,
                                               rotation: geometry.rotation) else {
                emit(CaptureRecordingTracker.creationFailedEvents(url: url))
                return
            }
            captureQueue.async { [self] in
                let installed = shared.withLock { s -> Bool in
                    guard s.recorder == nil else { return false }
                    s.recorder = Recorder(id: UUID(), writer: writer, tracker: CaptureRecordingTracker(url: url))
                    return true
                }
                if !installed {
                    // A recording is already running (the model never does this). Its writer is not touched;
                    // this request ends here with its single terminal event.
                    writer.cancel()
                    emit([.writerFailed(url)])
                }
            }
        }
    }

    public func stopRecording() {
        sessionQueue.async { [self] in
            captureQueue.async { [self] in finishCurrentRecording() }
        }
    }

    public func cancelRecording(at url: URL) {
        sessionQueue.async { [self] in
            captureQueue.async { [self] in
                let writer = shared.withLock { s -> ClipWriter? in
                    if let recorder = s.recorder, recorder.tracker.url == url {
                        s.recorder = nil
                        return recorder.writer
                    }
                    // Already finishing (close while finishing): cancel it too, and silence its terminal event.
                    if let id = s.finishing.first(where: { $0.value.url == url })?.key {
                        s.finishing[id]?.cancelled = true
                        return s.finishing[id]?.writer
                    }
                    return nil
                }
                writer?.cancel()  // deletes the file (deferred until finishWriting returns when finishing)
            }
        }
    }

    public func setGuide(interval: TimeInterval, isActive: Bool) {
        let pipeline = shared.withLock { s -> LiveFramingPipeline? in
            s.guide = CaptureGuideSettings(interval: interval, isActive: isActive)
            return s.pipeline
        }
        pipeline?.minInterval = interval
    }

    // MARK: Recording (captureQueue)

    private func finishCurrentRecording() {
        guard let recorder = shared.withLock({ s -> Recorder? in
            guard let recorder = s.recorder else { return nil }
            s.recorder = nil
            s.finishing[recorder.id] = Finishing(url: recorder.tracker.url, writer: recorder.writer)
            return recorder
        }) else { return }
        Task.detached(priority: .userInitiated) { [self] in
            let result: Result<URL, ClipWriterError>
            do {
                result = .success(try await recorder.writer.finish())
            } catch let error as ClipWriterError {
                result = .failure(error)
            } catch {
                result = .failure(.writingFailed)
            }
            let cancelled = shared.withLock { $0.finishing.removeValue(forKey: recorder.id)?.cancelled ?? false }
            if let event = recorder.tracker.finishEvent(result, wasCancelled: cancelled) { emit([event]) }
        }
    }

    // MARK: Session lifecycle (sessionQueue)

    private func resetAttemptFlags() {
        sessionRestartAttempted = false
        sessionRuntimeErrorReported = false
    }

    /// Called whenever the session may have (re)started. Idempotent: flags the session running, makes sure a
    /// pipeline exists, then answers pending interruption ends and configure/startPreview requests, in that order.
    private func sessionDidStartIfRunning() {
        guard session.isRunning, !session.isInterrupted else { return }
        sessionRuntimeErrorReported = false
        setRunning(true)  // BEFORE .interruptionEnded / .configured (contract)
        ensurePipeline()
        if sessionInterruptionEndPending {
            sessionInterruptionEndPending = false
            emit(CaptureInterruptionMapper.eventsForInterruptionEnded())
        }
        while sessionPendingConfigured > 0 {
            sessionPendingConfigured -= 1
            let pressure = sessionDevice.map { Self.pressureLevel($0.systemPressureState.level) } ?? .unknown
            var after = CaptureInterruptionMapper.eventsAfterConfigure(pressure: pressure)
            // The mapper reports non-nominal levels only; a level back at nominal since the last report must still
            // reach the model, or a camera switch could leave the guide at the 2 Hz thermal rate.
            if pressure.thermalLevel == .nominal, sessionReportedThermal != .nominal { after.append(.thermal(.nominal)) }
            if let level = pressure.thermalLevel { sessionReportedThermal = level }
            emit(after)
        }
    }

    private func handleInterruption(_ reason: CaptureInterruptionReason) {
        setRunning(false)
        finishPipeline()
        let events = CaptureInterruptionMapper.events(forInterruption: reason)
        for case .thermal(let level) in events { sessionReportedThermal = level }
        emit(events)
    }

    private func handleInterruptionEnded() {
        sessionInterruptionEndPending = true
        guard sessionWantsRunning else {
            // stopPreview() was called (the model closed): nothing resumes the session, and `.interruptionEnded`
            // may only go out while it runs. A later startPreview() answers with `.configured` as usual.
            sessionInterruptionEndPending = false
            return
        }
        // AV resumes an interrupted session on its own; startRunning() is a no-op if it already did, and makes the
        // outcome definite if it did not (never leave the model waiting on an interruption end that never comes).
        if !session.isRunning { session.startRunning() }
        if session.isRunning {
            sessionDidStartIfRunning()
        } else if !session.isInterrupted {
            reportRuntimeError()
        }
    }

    private func handleRuntimeError() {
        setRunning(false)
        finishPipeline()
        guard sessionWantsRunning else { return }
        if !sessionRestartAttempted {
            sessionRestartAttempted = true
            session.startRunning()
            if session.isRunning { sessionDidStartIfRunning(); return }
            if session.isInterrupted { return }  // interruptionEnded will settle it
        }
        reportRuntimeError()
    }

    private func handleDidStopRunning() {
        guard !session.isRunning else { return }
        setRunning(false)
        finishPipeline()
    }

    private func handlePressure(_ pressure: CaptureSystemPressureLevel) {
        guard let level = pressure.thermalLevel, level != sessionReportedThermal else { return }
        sessionReportedThermal = level
        emit([.thermal(level)])
    }

    /// Also drops every pending `.configured` / `.interruptionEnded`: the failure answers them, and a stale count
    /// would add extra `.configured` events to the next configure/startPreview.
    private func reportRuntimeError() {
        sessionPendingConfigured = 0
        sessionInterruptionEndPending = false
        guard !sessionRuntimeErrorReported else { return }
        sessionRuntimeErrorReported = true
        emit([.runtimeError])
    }

    // MARK: Configuration (sessionQueue)

    /// Sets up the camera at `position`. False when no camera/format/input could be set up.
    private func configureSession(position: CaptureCameraPosition) -> Bool {
        let avPosition: AVCaptureDevice.Position = position == .front ? .front : .back
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: avPosition),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let candidates = Self.candidates(for: device)
        guard let choice = CaptureFormatChooser.choose(from: candidates),
              device.formats.indices.contains(choice.index) else { return false }
        let format = device.formats[choice.index]

        // Center Stage would crop/reframe the athlete and move the depth geometry: take it from the user (app
        // control) and keep it off. Reaction effects and Studio Light have no app-control API on iOS (their class
        // properties are read-only, user-controlled); they stay a device check.
        if AVCaptureDevice.centerStageControlMode != .app { AVCaptureDevice.centerStageControlMode = .app }
        if AVCaptureDevice.isCenterStageEnabled { AVCaptureDevice.isCenterStageEnabled = false }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // We pick the format ourselves; never let the session (or wide colour) override it.
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.automaticallyConfiguresApplicationAudioSession = false  // no audio (D3)
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }

        let previousInput = sessionInput
        if let previousInput { session.removeInput(previousInput) }
        /// Puts the previous camera back after a failed switch. Re-adding an input creates a NEW connection with
        /// default settings (mirroring/stabilization on for the front camera), so the settings are applied again.
        func restorePrevious() {
            if session.inputs.contains(input) { session.removeInput(input) }
            guard let previousInput, session.canAddInput(previousInput) else { return }
            session.addInput(previousInput)
            applyConnectionSettings()
        }
        guard session.canAddInput(input) else {
            restorePrevious()
            return false
        }
        session.addInput(input)
        applyConnectionSettings()

        if !sessionOutputAdded {
            guard session.canAddOutput(output) else {
                restorePrevious()
                return false
            }
            let v420 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let pixelFormat = output.availableVideoPixelFormatTypes.contains(v420)
                ? v420 : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: captureQueue)
            session.addOutput(output)
            sessionOutputAdded = true
            applyConnectionSettings()  // the output's connection exists only now
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(CaptureFormatChooser.targetFrameRate))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                         min(1, device.maxAvailableVideoZoomFactor))
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            // SDR: the live render is colour-unmanaged and the guide/analysis assume SDR.
            if format.supportedColorSpaces.contains(.sRGB) { device.activeColorSpace = .sRGB }
            // Setting either HDR property on a format without video HDR raises an exception.
            if format.isVideoHDRSupported {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
            device.unlockForConfiguration()
        } catch {
            restorePrevious()
            return false
        }

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        let rotation = CaptureRotation.writerRotation(
            rotationAngleDegrees: Double(coordinator.videoRotationAngleForHorizonLevelCapture))
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let geometry = Geometry(width: Int(dimensions.width), height: Int(dimensions.height), rotation: rotation)
        // Computed once per camera/connection setup: the pipeline rebuilds its downscaler only when this changes.
        let transform = CaptureRotation.transform(for: rotation, width: geometry.width, height: geometry.height)
        shared.withLock { $0.transform = transform }

        sessionDevice = device
        sessionInput = input
        sessionGeometry = geometry
        sessionRotationCoordinator = coordinator
        sessionPressureObservation = device.observe(\.systemPressureState, options: [.new]) { [weak self] device, _ in
            let level = Self.pressureLevel(device.systemPressureState.level)
            guard let self else { return }
            self.sessionQueue.async { self.handlePressure(level) }
        }
        return true
    }

    /// The video data output's connection settings. A connection is rebuilt (with defaults) whenever an input or the
    /// output is added, so this runs after EVERY such add, including the restore after a failed switch.
    private func applyConnectionSettings() {
        guard let connection = output.connection(with: .video) else { return }
        // Sensor orientation (D9 one data path): the rotation lives in the file's track transform and in the
        // pipeline transform, never in the buffers.
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false  // the file is never mirrored, even on the front camera
        }
        if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
    }

    /// `device.formats` as plain candidates (index = position in `device.formats`).
    private static func candidates(for device: AVCaptureDevice) -> [FormatCandidate] {
        device.formats.enumerated().map { index, format in
            let description = format.formatDescription
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            let subtype = CMFormatDescriptionGetMediaSubType(description)
            return FormatCandidate(
                index: index, width: Int(dimensions.width), height: Int(dimensions.height), pixelFormat: subtype,
                frameRateRanges: format.videoSupportedFrameRateRanges.map {
                    FrameRateRange(minFrameRate: $0.minFrameRate, maxFrameRate: $0.maxFrameRate)
                },
                isHDR: isHDRFormat(format, subtype: subtype),
                isBinned: format.isVideoBinned,
                isMultiCamSupported: format.isMultiCamSupported)
        }
    }

    /// 10-bit pixel formats, or formats whose only colour space is HLG. NOT `isVideoHDRSupported` (8-bit EDR,
    /// which is switched off on the device instead).
    private static func isHDRFormat(_ format: AVCaptureDevice.Format, subtype: FourCharCode) -> Bool {
        let tenBit: Set<FourCharCode> = [
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
        ]
        if tenBit.contains(subtype) { return true }
        let spaces = format.supportedColorSpaces
        return spaces.contains(.HLG_BT2020) && !spaces.contains(.sRGB) && !spaces.contains(.P3_D65)
    }

    private static func pressureLevel(_ level: AVCaptureDevice.SystemPressureState.Level) -> CaptureSystemPressureLevel {
        switch level {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        case .shutdown: .shutdown
        default: .unknown
        }
    }

    // MARK: Pipeline (one per session run)

    /// sessionQueue only (so check-then-install cannot race another ensurePipeline). The factory (Vision setup) runs
    /// OUTSIDE `shared`, which the capture queue takes on every frame; only the install is locked.
    private func ensurePipeline() {
        guard shared.withLock({ $0.pipeline == nil }) else { return }
        let pipeline = pipelineFactory()
        let installed = shared.withLock { s -> Bool in
            guard s.pipeline == nil else { return false }
            pipeline.minInterval = s.guide.interval  // under the lock: a concurrent setGuide cannot be lost
            s.pipeline = pipeline
            return true
        }
        guard installed else { pipeline.finish(); return }
        let created = pipeline
        let continuation = observationContinuation
        Task.detached(priority: .userInitiated) {
            for await observation in created.observations { continuation.yield(observation) }
        }
    }

    /// `finish()` is final for a pipeline (and stops its forwarding task); the next run gets a fresh one.
    private func finishPipeline() {
        shared.withLock { s -> LiveFramingPipeline? in
            defer { s.pipeline = nil }
            return s.pipeline
        }?.finish()
    }

    // MARK: Plumbing

    private func setRunning(_ value: Bool) {
        running.withLock { $0 = value }
    }

    /// Hops a notification onto `sessionQueue` (keeps a strong reference only for the hop).
    private func onSessionQueue(_ work: @escaping @Sendable (CaptureSessionController) -> Void) {
        sessionQueue.async { [self] in work(self) }
    }

    private func emit(_ events: [CaptureControllerEvent]) {
        for event in events { eventContinuation.yield(event) }
    }

    private func observeSessionNotifications() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ handler: @escaping @Sendable (Notification) -> Void) {
            notificationTokens.append(center.addObserver(forName: name, object: session, queue: nil, using: handler))
        }
        observe(AVCaptureSession.wasInterruptedNotification) { [weak self] note in
            let raw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let reason = CaptureInterruptionReason(avRawValue: raw)
            self?.onSessionQueue { $0.handleInterruption(reason) }
        }
        observe(AVCaptureSession.interruptionEndedNotification) { [weak self] _ in
            self?.onSessionQueue { $0.handleInterruptionEnded() }
        }
        observe(AVCaptureSession.runtimeErrorNotification) { [weak self] _ in
            self?.onSessionQueue { $0.handleRuntimeError() }
        }
        observe(AVCaptureSession.didStartRunningNotification) { [weak self] _ in
            self?.onSessionQueue { $0.sessionDidStartIfRunning() }
        }
        observe(AVCaptureSession.didStopRunningNotification) { [weak self] _ in
            self?.onSessionQueue { $0.handleDidStopRunning() }
        }
    }
}

extension CaptureSessionController: AVCaptureVideoDataOutputSampleBufferDelegate {
    /// captureQueue. ClipWriter first (the clip must not lose a frame to the guide), then the framing pipeline.
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        let (writer, pipeline, transform, guideActive) = shared.withLock { s in
            (s.recorder?.writer, s.pipeline, s.transform, s.guide.isActive)
        }
        if let writer {
            let result = writer.append(sampleBuffer)
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            let events = shared.withLock { s -> [CaptureControllerEvent] in
                guard s.recorder?.writer === writer else { return [] }
                return s.recorder?.tracker.record(result, at: time) ?? []
            }
            emit(events)
        }
        if guideActive, let pipeline {
            pipeline.process(sampleBuffer: sampleBuffer, transform: transform)
        }
    }
}

/// `Sendable` handle on the capture session for the preview layer (C12). `AVCaptureSession` is thread-safe for the
/// one thing the view does with it (handing it to `AVCaptureVideoPreviewLayer.session`); all configuration stays
/// inside `CaptureSessionController`.
public struct CapturePreviewSource: @unchecked Sendable {
    public let session: AVCaptureSession
}
#endif
