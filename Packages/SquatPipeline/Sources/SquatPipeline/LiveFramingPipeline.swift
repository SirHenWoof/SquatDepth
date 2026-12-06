import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import SquatCore
import Synchronization

/// Live camera frames -> `FramingObservation`s for the framing guide.
///
/// Per accepted frame (all on the CALLER's thread, i.e. the capture queue, before `process` returns):
/// `LiveFrameGate.tryAcquire(now: time)`; refused frames are dropped (return false). Then the frame is rotated
/// and downscaled with `UprightDownscaler(maxLongestSide:, allowsPassThrough: false)` inside an
/// `autoreleasepool`, so the capture buffer is NOT retained once `process` returns (the camera pool is
/// tiny). Asynchronously: the injected detector runs on the downscaled frame, then
/// `FramingAssessor.assess(people:aspect: width/height of the downscaled frame, time:, gravity: gravity(),
/// configuration:)`, the gate is released and THEN the result is yielded on `observations`
/// (`.bufferingNewest(1)`), so a consumer that has seen an observation may offer the next frame at once. A
/// detector error drops that frame (the gate is still released). A change of transform or
/// input size rebuilds the downscaler.
public final class LiveFramingPipeline: Sendable {
    /// Every candidate person in an upright frame (Vision's `detectCandidates` by default).
    public typealias Detector = @Sendable (VideoFrame) async throws -> [[Joint: Keypoint]]
    /// The current device gravity, merged into each observation (nil = unknown tilt).
    public typealias GravityProvider = @Sendable () -> GravityVector?

    public static let liveMaxLongestSide = 640

    /// Newest-only observations. Cancelling the consuming loop does NOT stop processing: the owner must
    /// call `finish()` when the session stops or is interrupted (one pipeline per capture session).
    public let observations: AsyncStream<FramingObservation>
    private let continuation: AsyncStream<FramingObservation>.Continuation
    private let gate: LiveFrameGate
    private let maxLongestSide: Int
    private let configuration: FramingConfiguration
    private let gravity: GravityProvider?
    private let detector: Detector

    /// The downscaler and the geometry it was built for. Only touched synchronously inside `process` (the capture
    /// queue), but behind a lock so the class stays honestly Sendable.
    // @unchecked Sendable: the CIContext/CVPixelBufferPool inside are only ever used under `scaler`'s lock; the
    // capture buffer passed to `convert` is not retained past the call, so it never joins this value's region.
    private struct Scaler: @unchecked Sendable {
        var transform: CGAffineTransform
        var width: Int
        var height: Int
        var downscaler: UprightDownscaler
    }
    private let scaler = Mutex<Scaler?>(nil)

    private struct Flags {
        var finished = false
        /// Sequence number of the last accepted frame and of the last yielded observation. Single flight already
        /// orders results; the sequence check makes "never yield an older result after a newer one" structural
        /// (timestamps cannot be used for that, since a capture restart may move them backwards).
        var nextSequence = 0
        var lastYielded = -1
    }
    private let flags = Mutex(Flags())

    public init(maxLongestSide: Int = LiveFramingPipeline.liveMaxLongestSide,
                minInterval: TimeInterval = LiveFrameGate.previewInterval,
                configuration: FramingConfiguration = FramingConfiguration(),
                gravity: GravityProvider? = nil,
                detector: Detector? = nil) {
        (observations, continuation) = AsyncStream.makeStream(of: FramingObservation.self,
                                                              bufferingPolicy: .bufferingNewest(1))
        gate = LiveFrameGate(minInterval: minInterval)
        self.maxLongestSide = max(maxLongestSide, 16)
        self.configuration = configuration
        self.gravity = gravity
        if let detector {
            self.detector = detector
        } else {
            let provider = VisionPoseProvider()
            self.detector = { frame in try await provider.detectCandidates(in: frame) }
        }
    }

    /// Adjustable at runtime (preview 1/8 s, recording 1/4 s, thermal serious 1/2 s); forwards to the gate.
    public var minInterval: TimeInterval {
        get { gate.minInterval }
        set { gate.minInterval = newValue }
    }

    /// Offers one capture frame. `transform` maps stored -> upright display pixels (preferredTransform
    /// convention). Returns true when the frame was accepted (and downscaled), false when dropped.
    @discardableResult
    public func process(pixelBuffer: CVPixelBuffer, transform: CGAffineTransform, time: TimeInterval) -> Bool {
        guard time.isFinite, !flags.withLock({ $0.finished }) else { return false }
        guard gate.tryAcquire(now: time) else { return false }
        let sequence = flags.withLock { f -> Int? in
            guard !f.finished else { return nil }
            defer { f.nextSequence += 1 }
            return f.nextSequence
        }
        // Synchronous render inside an autoreleasepool: Core Image's per-render objects (which reference the
        // source) are drained here, so the capture buffer is free once we return (the camera pool is tiny).
        guard let sequence,
              let frame = autoreleasepool(invoking: { downscale(pixelBuffer, transform: transform, time: time,
                                                                sequence: sequence) }) else {
            gate.release()
            return false
        }
        let upright = frame.pixelBuffer
        let aspect = Double(CVPixelBufferGetWidth(upright)) / Double(CVPixelBufferGetHeight(upright))
        // Detached: the detector must not run on (or inherit priority/actor context from) the capture queue.
        Task.detached(priority: .userInitiated) { [self] in
            await self.detect(frame, aspect: aspect, sequence: sequence)
        }
        return true
    }

    /// Same, using the sample buffer's image buffer and presentation time (seconds). False when the sample
    /// has no image buffer or a non-finite time.
    @discardableResult
    public func process(sampleBuffer: CMSampleBuffer, transform: CGAffineTransform) -> Bool {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds  // .invalid -> NaN
        guard time.isFinite, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return false }
        return process(pixelBuffer: image, transform: transform, time: time)
    }

    /// Ends `observations`; later frames are refused and an in-flight result is not yielded.
    public func finish() {
        // Under the same lock as the yield, so no observation can slip out after the stream ends.
        flags.withLock { f in
            f.finished = true
            continuation.finish()
        }
    }

    // MARK: - Private

    /// Rotates + downscales into a pooled buffer (never the source: `allowsPassThrough: false`). A new transform
    /// or input size (camera switch) rebuilds the downscaler. Renders unmanaged (SDR) like offline SDR clips:
    /// HDR capture is off for recording, so live buffers are SDR.
    /// Returns a `VideoFrame` (Sendable wrapper) so the pooled buffer can leave the lock.
    private func downscale(_ source: CVPixelBuffer, transform: CGAffineTransform, time: TimeInterval,
                           sequence: Int) -> VideoFrame? {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        return scaler.withLock { current -> VideoFrame? in
            if current == nil || current?.transform != transform || current?.width != width
                || current?.height != height {
                current = Scaler(transform: transform, width: width, height: height,
                                 downscaler: UprightDownscaler(transform: transform, maxLongestSide: maxLongestSide,
                                                               renderColorSpace: nil, allowsPassThrough: false))
            }
            guard let out = try? current?.downscaler.convert(source) else { return nil }
            return VideoFrame(pixelBuffer: out, time: time, index: sequence)
        }
    }

    private func detect(_ frame: VideoFrame, aspect: Double, sequence: Int) async {
        let people: [[Joint: Keypoint]]
        do {
            people = try await detector(frame)
        } catch {
            gate.release()  // a failed detection drops the frame, never the guide
            return
        }
        let observation = FramingAssessor.assess(people: people, aspect: aspect, time: frame.time,
                                                 gravity: gravity?(), configuration: configuration)
        // Release BEFORE yielding: a consumer that has seen this observation may offer the next frame at once.
        gate.release()
        flags.withLock { f in
            guard !f.finished, sequence > f.lastYielded else { return }
            f.lastYielded = sequence
            continuation.yield(observation)
        }
    }
}
