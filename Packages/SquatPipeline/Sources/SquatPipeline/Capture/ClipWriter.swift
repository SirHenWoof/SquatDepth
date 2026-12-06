import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// C6: AVAssetWriter wrapper for recorded sets. Contract pinned by ClipWriterTests:
// - Output: a QuickTime .mov, ONE video track, HEVC (D8), NO audio (D3). HEVC only, no H.264
//   fallback: every iOS 18 device encodes HEVC; tests skip on a machine without an HEVC encoder.
// - `width`/`height` are the STORED (encoded, sensor-oriented) dimensions. The input transform is the
//   rotation's display transform (same matrices as an iPhone recording, translation included), so the
//   file's preferredTransform maps stored -> upright display.
// - expectsMediaDataInRealTime = true: a frame that arrives while the input is not ready is DROPPED
//   (append returns .dropped), never queued or blocked on. A PTS not after the last accepted PTS is
//   also .dropped and the writer keeps working. After finish/cancel/failure (or while finish() is in
//   flight) append returns .stopped. `isWriting` mirrors "append would not return .stopped".
// - Encoder settings: `outputSettings(width:height:)` (bit rate scaled from 10 Mbps at 1080p, 2 Mbps
//   floor, expected 30 fps, a key frame at least every 1 s so a scrubbing player seeks quickly).
// - The session starts at the FIRST ACCEPTED buffer's timestamp (capture clock / host time), so the
//   file's timeline starts at 0 with the first frame (no empty leading edit, no black frame).
// - append after finish/cancel (or after a failure) is a no-op returning .stopped, never a crash.
// - finish(): zero frames -> .noFrames; a writer failure -> .writingFailed; after cancel(), after a
//   previous failed finish(), or while another finish() is in flight -> .notWriting. Any error leaves
//   no file behind. The AVAssetWriter error behind a failure is kept in `underlyingError`.
// - cancel(): stops writing and deletes the file. After a successful finish() the caller owns the
//   file: cancel() is then a no-op and does NOT delete it.
// - Unwritable destination (missing or read-only directory, existing file) -> .cannotCreateFile from
//   init. Missing directories are never created; a pre-existing file at `url` is never deleted.

public enum ClipWriterError: Error, Equatable, Sendable {
    /// The destination cannot be created or written (missing/read-only directory, writer cannot start).
    case cannotCreateFile
    /// finish() was called before any frame was accepted.
    case noFrames
    /// The writer failed while writing or finishing.
    case writingFailed
    /// finish() after cancel() (or after a previous failure).
    case notWriting
}

/// Writes captured frames to a .mov file.
///
/// Thread safety (`@unchecked Sendable`): `append` runs on the capture queue while `finish`/`cancel`
/// come from the recording model. Every read or write of `state`, `lastAcceptedTime`, `acceptedFrames`,
/// `cancelRequested`, `failure` and every call into `writer`/`input`/`adaptor` happens while holding `lock`, with one exception:
/// the `finishWriting()` await in `finish()`. That one is safe because `finish()` first moves `state` to
/// `.finishing` under the lock, so no other path touches the writer until it completes (`append`
/// rejects, `cancel` only records `cancelRequested`). AVAssetWriter forbids `cancelWriting()`
/// concurrently with `finishWriting()`, hence the deferred cancel.
public final class ClipWriter: @unchecked Sendable {
    /// Clockwise display rotation carried in the track transform.
    public enum Rotation: Int, Sendable, CaseIterable {
        case none = 0
        case clockwise90 = 90
        case clockwise180 = 180
        case clockwise270 = 270
    }

    /// Codec of every written clip (D8). Pinned: no fallback.
    public static let codec: AVVideoCodecType = .hevc

    public let url: URL
    public let width: Int
    public let height: Int
    public let rotation: Rotation

    private enum State {
        /// Accepting frames.
        case writing
        /// finish() is awaiting finishWriting(); frames are rejected.
        case finishing
        /// A file was produced; the caller owns it.
        case finished
        /// cancel() ran, or finish() failed; the file (if any) has been deleted.
        case closed
    }

    private let lock = NSLock()
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    // Guarded by `lock`.
    private var state = State.writing
    /// PTS of the last accepted frame; nil until the session has started.
    private var lastAcceptedTime: CMTime?
    private var acceptedFrames = 0
    private var cancelRequested = false
    private var failure: (any Error)?

    public init(url: URL, width: Int, height: Int, rotation: Rotation) throws {
        self.url = url
        self.width = width
        self.height = height
        self.rotation = rotation

        // AVAssetWriter refuses an existing file. Reject it up front so the cleanup below can never
        // delete a file this writer did not create.
        guard url.isFileURL, width > 0, height > 0,
              !FileManager.default.fileExists(atPath: url.path) else {
            throw ClipWriterError.cannotCreateFile
        }
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else {
            throw ClipWriterError.cannotCreateFile
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: Self.outputSettings(width: width, height: height))
        input.expectsMediaDataInRealTime = true
        input.transform = Self.displayTransform(width: width, height: height, rotation: rotation)
        guard writer.canAdd(input) else { throw ClipWriterError.cannotCreateFile }
        writer.add(input)
        // nil attributes: buffers come straight from the capture output (420v or BGRA), no pool needed.
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        // startWriting() is where a missing or read-only directory surfaces (it never creates directories).
        guard writer.startWriting() else {
            try? FileManager.default.removeItem(at: url)
            throw ClipWriterError.cannotCreateFile
        }
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }

    /// iPhone-style display transform for a stored `width` x `height` frame: rotation plus the
    /// translation that brings the rotated image back into the positive quadrant.
    static func displayTransform(width: Int, height: Int, rotation: Rotation) -> CGAffineTransform {
        let w = CGFloat(width), h = CGFloat(height)
        switch rotation {
        case .none: return .identity
        case .clockwise90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case .clockwise180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .clockwise270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        }
    }

    /// Outcome of one `append`.
    public enum AppendResult: Sendable, Equatable {
        /// Handed to the encoder.
        case accepted
        /// This frame was skipped (input not ready, or PTS not after the last accepted one); the writer
        /// keeps working.
        case dropped
        /// The writer no longer takes frames: finished, cancelled, failed, or finish() in progress.
        case stopped
    }

    /// Encoder settings (pinned by ClipWriterTests): HEVC, average bit rate 10 Mbps at 1920x1080 scaled
    /// by pixel count with a 2 Mbps floor, expected source frame rate 30, max key-frame interval 1 s.
    public static func outputSettings(width: Int, height: Int) -> [String: Any] {
        [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: averageBitRate(width: width, height: height),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
            ] as [String: Any],
        ]
    }

    static let referenceBitRate = 10_000_000
    static let minimumBitRate = 2_000_000

    /// 10 Mbps at 1920x1080, scaled by pixel count (so rotation-independent), rounded, 2 Mbps floor.
    /// Computed in Double: w*h*1e7 overflows nothing at real sizes, but the division must not truncate.
    static func averageBitRate(width: Int, height: Int) -> Int {
        let scaled = Double(referenceBitRate) * Double(width) * Double(height) / Double(1920 * 1080)
        return max(minimumBitRate, Int(scaled.rounded()))
    }

    /// True while frames can still be accepted (not finished, cancelled, failed, or finishing). Locked.
    public var isWriting: Bool {
        lock.withLock { isWritingLocked }
    }

    /// The AVAssetWriter error behind the last failure, for diagnostics only (the public error enum stays
    /// Equatable). Locked.
    var underlyingError: (any Error)? {
        lock.withLock { failure }
    }

    private var isWritingLocked: Bool {
        state == .writing && writer.status == .writing
    }

    /// Hands a captured frame (420v or BGRA image buffer) to the encoder.
    @discardableResult
    public func append(_ sampleBuffer: CMSampleBuffer) -> AppendResult {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return isWriting ? .dropped : .stopped
        }
        return append(pixelBuffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    /// Same as `append(_:)` for a bare pixel buffer stamped with `time`.
    @discardableResult
    public func append(_ pixelBuffer: CVPixelBuffer, at time: CMTime) -> AppendResult {
        lock.withLock {
            guard isWritingLocked else {
                recordWriterFailureLocked()
                return .stopped
            }
            // AVAssetWriter fails the WHOLE writer on a non-increasing PTS (and on one before the session
            // start), so such frames are filtered here and only that frame is lost.
            guard time.isNumeric else { return .dropped }
            if let last = lastAcceptedTime, CMTimeCompare(time, last) <= 0 { return .dropped }
            // Check readiness BEFORE starting the session: starting it with a frame that is then
            // dropped would put an empty edit before the first frame that actually lands.
            guard input.isReadyForMoreMediaData else { return .dropped }
            if lastAcceptedTime == nil { writer.startSession(atSourceTime: time) }
            guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
                // The writer has failed (encoder/disk error); every later append is .stopped and
                // finish() reports .writingFailed.
                recordWriterFailureLocked()
                return .stopped
            }
            lastAcceptedTime = time
            acceptedFrames += 1
            return .accepted
        }
    }

    /// Finishes the file and returns its URL.
    public func finish() async throws -> URL {
        let frames: Int = try lock.withLock {
            switch state {
            case .writing: break
            case .finished: return -1  // second finish: same file, untouched
            case .finishing, .closed: throw ClipWriterError.notWriting
            }
            if acceptedFrames == 0 {
                discardLocked()
                throw ClipWriterError.noFrames
            }
            if writer.status != .writing {
                recordWriterFailureLocked()
                discardLocked()
                throw ClipWriterError.writingFailed
            }
            state = .finishing
            input.markAsFinished()
            return acceptedFrames
        }
        if frames < 0 { return url }

        await writer.finishWriting()

        return try lock.withLock {
            if cancelRequested {
                discardLocked()
                throw ClipWriterError.notWriting
            }
            guard writer.status == .completed else {
                recordWriterFailureLocked()
                discardLocked()
                throw ClipWriterError.writingFailed
            }
            state = .finished
            return url
        }
    }

    /// Stops writing and deletes the partial file. No-op after a successful finish(). During an
    /// in-flight finish() the cancel is applied when finishing completes (that finish() then throws
    /// `.notWriting` and deletes the file).
    public func cancel() {
        lock.withLock {
            switch state {
            case .writing: discardLocked()
            case .finishing: cancelRequested = true
            case .finished, .closed: break
            }
        }
    }

    /// Keeps the first AVAssetWriter error seen. Caller holds `lock`.
    private func recordWriterFailureLocked() {
        if failure == nil, writer.status == .failed, let error = writer.error { failure = error }
    }

    /// Cancels the writer if it is still running, deletes the file and closes. Caller holds `lock`.
    private func discardLocked() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
        state = .closed
    }
}
