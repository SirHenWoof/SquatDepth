import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import SquatCore
import os

// Subsystem is derived from the module's bundle identifier when available; logs carry only error text.
private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "SquatPipeline", category: "VideoProcessor")

/// One decoded, orientation-normalized, downsampled frame handed to the per-frame closure.
///
/// CONTRACT: `pixelBuffer` is `kCVPixelFormatType_32BGRA`, upright (display orientation, i.e. the
/// track's preferredTransform already applied), and its longest side is <= `maxLongestSide`.
/// `time` is the normalized presentation time (first kept frame = 0). The processor does not retain a
/// delivered frame beyond the call (streaming); only up to `VideoProcessor.lookahead` later frames, decoded
/// ahead and not yet delivered, are alive alongside it.
// @unchecked Sendable: CVPixelBuffer is an immutable-by-contract CF reference here (written once before
// delivery, only read afterwards), and the other fields are value types.
public struct VideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let time: TimeInterval
    public let index: Int

    public init(pixelBuffer: CVPixelBuffer, time: TimeInterval, index: Int) {
        self.pixelBuffer = pixelBuffer
        self.time = time
        self.index = index
    }
}

public enum VideoProcessorError: Error, Equatable {
    /// The file exists and is readable but has no video track (e.g. audio only).
    case noVideoTrack
    /// The file exists but cannot be opened/decoded (corrupt, not a movie).
    case unreadable
    /// No file at the given URL.
    case fileNotFound
}

/// Output of `VideoProcessor.process`.
public struct VideoProcessingResult: Sendable, Equatable {
    /// One PoseFrame per KEPT frame, `time` = normalized PTS (seconds, first = 0, strictly increasing).
    public var poseFrames: [PoseFrame]
    /// width / height of the delivered (post-rotation) frames; < 1 for portrait.
    public var imageAspectRatio: Double
    /// PTS (seconds) of the first kept frame in the source file, before normalization to 0.
    public var originalStartTime: TimeInterval

    public init(poseFrames: [PoseFrame], imageAspectRatio: Double, originalStartTime: TimeInterval) {
        self.poseFrames = poseFrames
        self.imageAspectRatio = imageAspectRatio
        self.originalStartTime = originalStartTime
    }
}

/// Streams a video through a per-frame closure (Vision in production, a stub in tests).
///
/// Design notes:
/// - Frames come from `AVAssetReaderTrackOutput` (BGRA, original PTS preserved). We deliberately do NOT
///   use `AVAssetReaderVideoCompositionOutput`: a video composition resamples to a constant
///   `frameDuration`, which would destroy variable-frame-rate timing.
/// - Orientation (preferredTransform) and downscaling are applied together in one Core Image render
///   into a pooled buffer, BEFORE the handler/Vision sees the frame. When the transform is identity and
///   no downscale is needed, the reader's buffer is passed through untouched.
/// - Colour: SDR tracks are read as plain BGRA with no colour properties and rendered with an
///   unmanaged (nil) colour space, which keeps their pixels byte-stable (known quirk: the nil render
///   shifts saturated SDR colours vs pass-through; left as is to keep pinned values). Tracks tagged
///   HLG/PQ or BT.2020 (iPhone HDR) request BT.709 primaries/transfer/matrix from the reader via
///   `AVVideoColorPropertiesKey`, so AVFoundation tone-maps to SDR before either path sees the
///   pixels, and the Core Image path additionally renders into sRGB. Limitation: Dolby Vision
///   metadata is ignored (the HLG base layer is used) and tone-mapping is the system default.
/// - Streaming with a bounded lookahead (P1): with `lookahead` N > 0 a decode thread reads and converts
///   up to N kept frames ahead of the handler (`FramePrefetcher`), so decode + conversion overlap the
///   handler's Vision call; with N = 0 one frame is decoded, converted, handed to the handler and released
///   before the next is read (the original pull loop). Either way memory stays flat regardless of video
///   length: at most N + 1 frames (N ready, one in the handler) are alive.
public struct VideoProcessor: Sendable {
    public typealias FrameHandler = @Sendable (VideoFrame) async throws -> [Joint: Keypoint]

    /// Longest side (pixels) of delivered frames; larger sources are downscaled, smaller are never
    /// upscaled. Values below 16 are clamped to 16.
    public var maxLongestSide: Int

    /// Upper bound on kept frames per second, enforced by timestamp gaps (with 5% tolerance), so VFR
    /// sources are thinned correctly. Because frames are dropped, not resampled, the effective rate is
    /// quantized to source_fps / n: a 50 fps source with the default 30 yields 25 fps (every 2nd frame),
    /// i.e. the floor is 25 fps there. Values <= 0 (or NaN) are clamped to 1 fps.
    public var maxFrameRate: Double

    /// Kept frames decoded and converted ahead of the handler (P1 producer/consumer). 0 = fully
    /// synchronous pull on the caller's thread; negative values are treated as 0. Frame order, times,
    /// progress and the results are identical for every value; only the overlap changes.
    public var lookahead: Int = 2

    /// Test hook: called with the frame index right after each kept frame is decoded and converted,
    /// before it is delivered to the handler.
    var decodeObserver: (@Sendable (Int) -> Void)?

    public init(maxLongestSide: Int = 1280, maxFrameRate: Double = 30) {
        self.maxLongestSide = max(maxLongestSide, 16)
        self.maxFrameRate = maxFrameRate > 0 ? maxFrameRate : 1  // NaN compares false -> 1
    }

    /// Reads `url`, calls `handler` once per kept frame (in order, one at a time), and returns the
    /// PoseFrames. `progress` receives non-decreasing values in 0...1, ends with 1.0 on success, and
    /// is ALWAYS finished (success, error, or cancellation). Throws `CancellationError` promptly when
    /// the calling task is cancelled, even if the handler ignores cancellation.
    ///
    /// Failure policy: if the reader fails (`unreadable`) after N good frames, the partial result is
    /// intentionally discarded rather than analyzed, since a truncated set could yield a wrong verdict.
    /// The underlying AVFoundation error is logged (os.Logger) but not part of `VideoProcessorError`.
    ///
    /// Leading-frame policy (measured on macOS): for a clip whose first sample is at 1.5 s (an empty
    /// leading edit 0..1.5 s; track timeRange.start is 0.0), AVAssetReader emits an extra ALL-BLACK frame
    /// at PTS 0.0 covering the empty edit, then the real first image at 1.5 s. We KEEP the black frame:
    /// the timeline stays the container's (originalStartTime = first reader PTS = 0.0, so analysed times
    /// equal player times) and the times stay strictly increasing (no duplicate time is ever emitted).
    /// It is not what a player shows: AVPlayer and AVAssetImageGenerator produce no image inside the
    /// empty edit. No pose is detected on the black frame, so the analyzer just sees one frame with no
    /// keypoints, which is harmless, and an overlay has nothing to draw there.
    ///
    /// Scout and focus (P2b, docs/long-clip-perf-plan.md):
    /// - `range`: closed range in seconds on the NORMALIZED timeline (relative to `timeOrigin`, or to the
    ///   track's start when `timeOrigin` is nil); only frames whose time lies in it (within `rangeTolerance`)
    ///   are delivered. The reader is limited to it (`AVAssetReader.timeRange`, padded by `rangePadding`
    ///   because the reader's end is exclusive and its edges are approximate), so frames outside are not decoded.
    ///   Progress then runs over the range instead of the whole track.
    /// - `stride`: keeps every `stride`-th frame of those the frame-rate cap keeps (values < 1 count as 1), so
    ///   the kept times are exactly every `stride`-th time of a stride-1 decode. Dropped frames are not converted.
    /// - `timeOrigin`: the clip's `originalStartTime` (the source PTS its normalized times are relative to), so a
    ///   range decode reports whole-clip times; `VideoProcessingResult.originalStartTime` is then that origin.
    ///   nil = the first delivered frame is 0, as before.
    /// Frame `index` counts delivered frames from 0 in every mode.
    ///
    /// The frame-rate cap starts at the first frame in `range`, so for a source above the cap a range decode
    /// may keep a different phase than a whole-clip decode; `PosePipeline` seeds the cap from its scout pass
    /// (`DecodePlan.capSeed`) so its focus frames are exactly the whole-clip decode's frames.
    public func process(
        url: URL,
        range: ClosedRange<TimeInterval>? = nil,
        stride: Int = 1,
        timeOrigin: TimeInterval? = nil,
        progress: AsyncStream<Double>.Continuation? = nil,
        handler: FrameHandler
    ) async throws -> VideoProcessingResult {
        defer { progress?.finish() }  // always, on every exit path
        var sink: ProgressSink?
        if let progress { sink = { value in progress.yield(value) } }
        return try await decode(
            url: url, plan: DecodePlan(range: range, stride: stride, timeOrigin: timeOrigin),
            progress: sink, handler: handler
        ).result
    }

    /// Receives progress values (see `process`) synchronously, on the processing task.
    typealias ProgressSink = @Sendable (Double) -> Void

    /// Reader padding around a `range` (seconds): `AVAssetReader.timeRange` excludes its end and may start a
    /// frame late, so the reader reads a little more and the decoder filters by PTS.
    static let rangePadding: TimeInterval = 0.1
    /// A frame whose normalized time is within this of a `range` bound counts as inside (float noise only).
    static let rangeTolerance: TimeInterval = 1e-6

    /// What to decode (P2b). The public `process` uses `range`, `stride` and `timeOrigin`; `capSeed` and
    /// `recordsCapKept` are the pipeline's scout/focus plumbing.
    struct DecodePlan: Sendable {
        var range: ClosedRange<TimeInterval>?
        var stride: Int = 1
        var timeOrigin: TimeInterval?
        /// Normalized time (on `timeOrigin`'s timeline) of the last frame the frame-rate cap kept before
        /// `range` in a whole-clip decode. Seeds the cap, so the range decode keeps exactly the frames the
        /// whole-clip decode keeps there (with no seed the first frame in range restarts the cap). Only used
        /// with `range` and `timeOrigin`.
        var capSeed: TimeInterval?
        /// Collect the normalized time of every frame the cap keeps (before the stride) in `DecodeOutput.capKeptTimes`.
        var recordsCapKept = false
    }

    struct DecodeOutput: Sendable {
        var result: VideoProcessingResult
        /// Every frame the frame-rate cap kept (before the stride), normalized, ascending; empty unless
        /// `DecodePlan.recordsCapKept`.
        var capKeptTimes: [TimeInterval]
    }

    /// `process`, with the internal plan options and a progress sink that is NOT finished here (the caller
    /// owns the stream). The sink gets non-decreasing values in 0...1 and 1.0 last, on success only.
    func decode(
        url: URL, plan: DecodePlan, progress: ProgressSink?, handler: FrameHandler
    ) async throws -> DecodeOutput {
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: url.path) else { throw VideoProcessorError.fileNotFound }

        let asset = AVURLAsset(url: url)
        let track: AVAssetTrack
        let preferredTransform: CGAffineTransform
        let trackRange: CMTimeRange
        do {
            guard try await asset.load(.isReadable) else { throw VideoProcessorError.unreadable }
            guard let first = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoProcessorError.noVideoTrack
            }
            track = first
            (preferredTransform, trackRange) = try await first.load(.preferredTransform, .timeRange)
        } catch let error as VideoProcessorError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            logger.error("asset load failed: \(String(describing: error), privacy: .public)")
            throw VideoProcessorError.unreadable  // AVFoundation could not open/parse it
        }

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw VideoProcessorError.unreadable }
        // Source-PTS window of `plan.range` (nil = the whole track).
        let window = Self.sourceWindow(plan: plan, trackRange: trackRange)
        if let window {
            let start = max(window.lower - Self.rangePadding, trackRange.start.seconds)
            let end = window.upper + Self.rangePadding
            guard start.isFinite, !(end <= start) else { throw VideoProcessorError.unreadable }
            let scale: CMTimeScale = 1_000_000
            reader.timeRange = end.isFinite
                ? CMTimeRange(start: CMTime(seconds: start, preferredTimescale: scale),
                              end: CMTime(seconds: end, preferredTimescale: scale))
                : CMTimeRange(start: CMTime(seconds: start, preferredTimescale: scale), duration: .positiveInfinity)
        }
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let isHDR = await Self.isWideGamutOrHDR(track)
        if isHDR {
            // Ask the reader to convert (tone-map HLG/PQ, gamut-map BT.2020) to BT.709 so BOTH the
            // pass-through and the Core Image paths receive SDR-correct BGRA. Without this the raw
            // HLG code values are read as SDR (crushed shadows, blown highlights).
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        // false: avoid a copy per frame. Buffers are never modified and never kept past the handler call
        // (pass-through frames decoded ahead are held only until delivered).
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoProcessorError.unreadable }
        reader.add(output)
        guard reader.startReading() else {
            logger.error("startReading failed: \(String(describing: reader.error), privacy: .public)")
            throw VideoProcessorError.unreadable
        }
        // Every exit (handler/converter throws, cancellation, success) deterministically stops the reader.
        defer { reader.cancelReading() }

        let box = ReaderBox(reader)
        return try await withTaskCancellationHandler {
            try await run(reader: reader, output: output, transform: preferredTransform, isHDR: isHDR,
                          trackRange: trackRange, window: window, plan: plan, progress: progress, handler: handler)
        } onCancel: {
            box.reader.cancelReading()  // unblocks a pending copyNextSampleBuffer immediately
        }
    }

    /// The source-PTS bounds of `plan.range` (nil when there is no range): the range shifted by `timeOrigin`,
    /// or by the track start when there is no origin.
    private static func sourceWindow(
        plan: DecodePlan, trackRange: CMTimeRange
    ) -> (lower: TimeInterval, upper: TimeInterval)? {
        guard let range = plan.range else { return nil }
        let base = plan.timeOrigin ?? (trackRange.start.isNumeric ? trackRange.start.seconds : 0)
        return (base + range.lowerBound, base + range.upperBound)
    }

    /// Duration (seconds) of the first video track's time range, from container metadata only (no decode); nil
    /// when the file is missing, unreadable, has no video track or no numeric duration. The pipeline's scout
    /// decision reads it; errors are left to `process`, which reports them precisely.
    static func videoTrackDuration(of url: URL) async -> TimeInterval? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let range = try? await track.load(.timeRange), range.duration.isNumeric else { return nil }
        let seconds = range.duration.seconds
        return seconds.isFinite ? seconds : nil
    }

    /// True when the track is tagged HLG/PQ transfer or BT.2020 primaries. SDR tracks are left
    /// untouched so their pixels stay byte-stable.
    private static func isWideGamutOrHDR(_ track: AVAssetTrack) async -> Bool {
        guard let descriptions = try? await track.load(.formatDescriptions) else { return false }
        for fd in descriptions {
            let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
            let transfer = ext[kCVImageBufferTransferFunctionKey as String] as? String
            let primaries = ext[kCVImageBufferColorPrimariesKey as String] as? String
            if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
                || transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
                || primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
                return true
            }
        }
        return false
    }

    // MARK: - Frame loop

    private func run(
        reader: AVAssetReader,
        output: AVAssetReaderTrackOutput,
        transform: CGAffineTransform,
        isHDR: Bool,
        trackRange: CMTimeRange,
        window: (lower: TimeInterval, upper: TimeInterval)?,
        plan: DecodePlan,
        progress: ProgressSink?,
        handler: FrameHandler
    ) async throws -> DecodeOutput {
        // Orientation + downscale (UprightDownscaler.swift). Pass-through allowed: offline buffers are only
        // held until the handler call returns, and keeping the reader's buffer keeps SDR pixels byte-stable.
        let converter = UprightDownscaler(transform: transform, maxLongestSide: max(maxLongestSide, 16),
                                          renderColorSpace: isHDR ? CGColorSpace(name: CGColorSpace.sRGB) : nil,
                                          allowsPassThrough: true)
        let fps = maxFrameRate > 0 ? maxFrameRate : 1  // properties are mutable: re-validate
        let tolerance = Self.rangeTolerance
        let seedPTS: TimeInterval? = window != nil ? plan.timeOrigin.flatMap { o in plan.capSeed.map { o + $0 } } : nil
        let decoder = FrameDecoder(output: output, converter: converter,
                                   minGap: (1.0 / fps) * 0.95,  // 5% tolerance for jittery gaps just under 1/fps
                                   observer: decodeObserver,
                                   stride: plan.stride,
                                   window: window.map { ($0.lower - tolerance, $0.upper + tolerance) },
                                   capSeedPTS: seedPTS,
                                   recordsCapKept: plan.recordsCapKept)
        // Progress runs over the decoded span: the range (clamped to the track) or the whole track.
        let trackStart = trackRange.start.seconds
        let trackEnd = trackStart + trackRange.duration.seconds
        let spanStart = window.map { max($0.lower, trackStart) } ?? trackStart
        let spanEnd = window.map { $0.upper.isFinite ? min($0.upper, trackEnd) : trackEnd } ?? trackEnd
        let spanDuration = spanEnd - spanStart

        var poseFrames: [PoseFrame] = []
        var originalStart: TimeInterval? = plan.timeOrigin
        var lastProgress = 0.0
        var index = 0

        func report(_ pts: TimeInterval) {
            guard let progress, spanDuration > 0 else { return }
            // Capped below 1 while reading; the final 1.0 is only sent on success.
            let p = min(max((pts - spanStart) / spanDuration, 0), 0.999)
            if p > lastProgress {
                lastProgress = p
                progress(p)
            }
        }

        // lookahead 0: decode inline on this task (the original loop). Otherwise the decoder belongs to the
        // prefetcher's thread until `join()` returns, and this task only consumes its queue.
        let prefetcher = lookahead > 0 ? FramePrefetcher(decoder: decoder, capacity: lookahead) : nil
        prefetcher?.start()
        do {
            while true {
                try Task.checkCancellation()
                let step: DecodedStep
                if let prefetcher { step = try await prefetcher.next() } else { step = try decoder.next() }
                // Every sample read (dropped ones too) moves progress, in read order, as before the prefetch.
                for pts in step.readPTS { report(pts) }
                guard let kept = step.kept else { break }

                let start = originalStart ?? kept.pts
                originalStart = start
                let time = kept.pts - start
                // A frame decoded ahead must not reach the handler once the task is cancelled.
                try Task.checkCancellation()
                let keypoints = try await handler(VideoFrame(pixelBuffer: kept.buffer, time: time, index: index))
                poseFrames.append(PoseFrame(time: time, keypoints: keypoints))
                index += 1
                // The handler may ignore cancellation; stop here rather than take another frame.
                try Task.checkCancellation()
            }
            // The producer delivered its end and is exiting: wait for it so the reader status and the
            // converter's output size below are read after its last write.
            await prefetcher?.join()
        } catch {
            if let prefetcher {
                // Stop and wait for the decode thread before rethrowing, so nothing is decoded or delivered
                // after `process` returns. cancelReading unblocks a pending copyNextSampleBuffer.
                prefetcher.stop()
                reader.cancelReading()
                await prefetcher.join()
            }
            throw error
        }

        switch reader.status {
        case .cancelled: throw CancellationError()
        case .failed:
            logger.error("reader failed after \(index) frames: \(String(describing: reader.error), privacy: .public)")
            throw VideoProcessorError.unreadable
        default: break
        }
        try Task.checkCancellation()
        guard let originalStart, !poseFrames.isEmpty, let size = decoder.outputSize else {
            throw VideoProcessorError.unreadable  // zero decodable frames (in the range)
        }
        progress?(1.0)
        return DecodeOutput(
            result: VideoProcessingResult(
                poseFrames: poseFrames,
                imageAspectRatio: Double(size.width) / Double(size.height),
                originalStartTime: originalStart),
            capKeptTimes: decoder.capKeptPTS.map { $0 - originalStart })
    }
}

/// What one `FrameDecoder.next()` read: the PTS of every sample it consumed (dropped ones first, in read
/// order), and the kept frame, or nil at the end of the stream.
// @unchecked Sendable: same reasoning as `VideoFrame` (the buffer is written once before it is handed over,
// only read afterwards).
struct DecodedStep: @unchecked Sendable {
    var readPTS: [TimeInterval]
    var kept: (buffer: CVPixelBuffer, pts: TimeInterval)?
}

/// Reads samples, thins them by timestamp (frame-rate cap), then by `stride`, filters to `window`, and converts
/// the kept ones. Blocking.
// @unchecked Sendable: single owner at a time, never concurrent. Either the processing task calls `next()`
// (lookahead 0), or the prefetcher's decode thread does until `FramePrefetcher.join()` returns, after which
// the task reads `outputSize` and `capKeptPTS`; the prefetcher's lock orders those accesses.
final class FrameDecoder: @unchecked Sendable {
    private let output: AVAssetReaderTrackOutput
    private var converter: UprightDownscaler
    private let minGap: TimeInterval
    private let observer: (@Sendable (Int) -> Void)?
    private let stride: Int
    private let window: (lower: TimeInterval, upper: TimeInterval)?
    private let recordsCapKept: Bool
    private var lastKeptPTS: TimeInterval?
    /// Frames the cap kept so far (the stride counts these).
    private var capKeptCount = 0
    private var keptCount = 0
    /// Source PTS of every frame the cap kept (only when `recordsCapKept`).
    private(set) var capKeptPTS: [TimeInterval] = []

    /// - Parameters:
    ///   - stride: every `stride`-th cap-kept frame is delivered (< 1 counts as 1).
    ///   - window: source-PTS bounds (inclusive); samples outside are read but neither kept nor counted by the cap.
    ///   - capSeedPTS: the cap's last kept PTS before the first sample (a whole-clip decode's state at the window).
    init(output: AVAssetReaderTrackOutput, converter: UprightDownscaler, minGap: TimeInterval,
         observer: (@Sendable (Int) -> Void)?, stride: Int = 1,
         window: (lower: TimeInterval, upper: TimeInterval)? = nil, capSeedPTS: TimeInterval? = nil,
         recordsCapKept: Bool = false) {
        self.output = output
        self.converter = converter
        self.minGap = minGap
        self.observer = observer
        self.stride = max(1, stride)
        self.window = window
        self.lastKeptPTS = capSeedPTS
        self.recordsCapKept = recordsCapKept
    }

    /// Output size, fixed by the first converted buffer.
    var outputSize: (width: Int, height: Int)? { converter.outputSize }

    /// Reads up to and including the next kept frame (or to the end). Throws when a buffer cannot be converted.
    func next() throws -> DecodedStep {
        var read: [TimeInterval] = []
        while true {
            // autoreleasepool: CoreMedia/ObjC objects created here are released per sample instead of
            // piling up until the (long-lived) task or decode thread unwinds.
            let sample: (pts: TimeInterval, buffer: CVPixelBuffer?)? = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return nil }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard let image = CMSampleBufferGetImageBuffer(sample), pts.isFinite else { return (pts, nil) }
                // Outside the range: not a frame of this decode at all (the cap state is the seed's).
                if let window, pts < window.lower || pts > window.upper { return (pts, nil) }
                if let last = lastKeptPTS {
                    // Cap by timestamp (not a fixed stride) so VFR sources are thinned correctly.
                    if pts - last < minGap { return (pts, nil) }
                }
                lastKeptPTS = pts
                if recordsCapKept { capKeptPTS.append(pts) }
                capKeptCount += 1
                // Stride after the cap, before the (costly) conversion.
                if (capKeptCount - 1) % stride != 0 { return (pts, nil) }
                return (pts, try converter.convert(image))
            }
            guard let sample else { return DecodedStep(readPTS: read, kept: nil) }
            read.append(sample.pts)
            guard let buffer = sample.buffer else { continue }
            observer?(keptCount)
            keptCount += 1
            return DecodedStep(readPTS: read, kept: (buffer, sample.pts))
        }
    }
}

/// Bounded producer/consumer between decode and the handler (P1): one decode thread runs
/// `FrameDecoder.next()` and keeps at most `capacity` steps ready; the processing task takes them in order.
///
/// - Bound: the decode thread waits for a free slot BEFORE decoding, so at most `capacity` frames exist
///   that are decoded but not yet taken (plus the one in the handler).
/// - Order: one producer appends, one consumer takes from the front, and a direct hand-off to a waiting
///   consumer only happens when the queue is empty.
/// - Errors and the end of the stream are queued after the frames before them, so the handler still sees
///   every frame decoded before a failure, as with the inline loop.
/// - Stop: `stop()` drops the ready frames and makes the decode thread exit at its next check (a step it is
///   decoding is discarded, never delivered); `join()` waits for that exit. The caller must also cancel
///   the reader so a blocked `copyNextSampleBuffer` returns.
/// - Cancellation: a consumer waiting in `next()` throws `CancellationError` as soon as its task is cancelled.
// @unchecked Sendable: all mutable state is guarded by `condition`.
final class FramePrefetcher: @unchecked Sendable {
    private let decoder: FrameDecoder
    private let capacity: Int
    private let condition = NSCondition()
    // A dedicated serial queue, not the cooperative pool: the decode loop blocks (copyNextSampleBuffer, the
    // slot wait). Same QoS as the Vision calls; `.utility` measured no faster on the Mac (IMG_7327).
    private let queue = DispatchQueue(label: "SquatPipeline.VideoProcessor.decode", qos: .userInitiated)
    // Guarded by `condition`.
    private var ready: [Result<DecodedStep, any Error>] = []
    private var waiting: CheckedContinuation<DecodedStep, any Error>?
    private var stopped = false
    private var exited = false
    private var joiner: CheckedContinuation<Void, Never>?

    init(decoder: FrameDecoder, capacity: Int) {
        self.decoder = decoder
        self.capacity = max(1, capacity)
    }

    func start() {
        queue.async { self.produce() }
    }

    private func produce() {
        defer { markExited() }
        while true {
            condition.lock()
            while !stopped && ready.count >= capacity { condition.wait() }
            let stop = stopped
            condition.unlock()
            if stop { return }

            let result = Result { try decoder.next() }
            let isLast: Bool
            switch result {
            case .success(let step): isLast = step.kept == nil
            case .failure: isLast = true
            }

            condition.lock()
            if stopped {
                condition.unlock()
                return  // `result` is dropped here: nothing is delivered after stop
            }
            if let consumer = waiting {
                waiting = nil
                condition.unlock()
                consumer.resume(with: result)
            } else {
                ready.append(result)
                condition.unlock()
            }
            if isLast { return }
        }
    }

    /// The next step in decode order. Throws the decoder's error in its place in the sequence, or
    /// `CancellationError` when the calling task is cancelled (or the prefetcher was stopped).
    func next() async throws -> DecodedStep {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<DecodedStep, any Error>) in
                condition.lock()
                if !ready.isEmpty {
                    let first = ready.removeFirst()
                    condition.signal()  // a slot is free
                    condition.unlock()
                    c.resume(with: first)
                } else if stopped || Task.isCancelled {
                    // If the cancellation handler already ran it found no waiter; Task.isCancelled is true here.
                    condition.unlock()
                    c.resume(throwing: CancellationError())
                } else {
                    waiting = c
                    condition.unlock()
                }
            }
        } onCancel: {
            condition.lock()
            let c = waiting
            waiting = nil
            condition.unlock()
            c?.resume(throwing: CancellationError())
        }
    }

    /// Makes the decode thread exit and releases the frames it had ready. Idempotent.
    func stop() {
        condition.lock()
        stopped = true
        let dropped = ready
        ready.removeAll()
        let c = waiting
        waiting = nil
        condition.broadcast()
        condition.unlock()
        c?.resume(throwing: CancellationError())
        _ = dropped  // released outside the lock
    }

    /// Returns once the decode thread has exited (after the end of the stream, an error, or `stop()`).
    func join() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            condition.lock()
            if exited {
                condition.unlock()
                c.resume()
            } else {
                joiner = c
                condition.unlock()
            }
        }
    }

    private func markExited() {
        condition.lock()
        exited = true
        let j = joiner
        joiner = nil
        condition.unlock()
        j?.resume()
    }
}

// @unchecked Sendable: only used to call cancelReading(), which AVAssetReader documents as thread-safe.
private final class ReaderBox: @unchecked Sendable {
    let reader: AVAssetReader
    init(_ reader: AVAssetReader) { self.reader = reader }
}
