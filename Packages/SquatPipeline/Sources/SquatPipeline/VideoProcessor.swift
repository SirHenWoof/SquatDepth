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
/// `time` is the normalized presentation time (first kept frame = 0). The processor must not retain
/// frames beyond the call (streaming).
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
/// - Everything is pull-based: one frame is decoded, converted, handed to the handler, and released
///   before the next is read, so memory stays flat regardless of video length.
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

    /// Frames decoded ahead of the handler (P1 producer/consumer). 0 = fully synchronous pull.
    /// STUB (tests first): not yet honoured.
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
    public func process(
        url: URL,
        progress: AsyncStream<Double>.Continuation? = nil,
        handler: FrameHandler
    ) async throws -> VideoProcessingResult {
        defer { progress?.finish() }  // always, on every exit path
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
        // false: avoid a copy per frame. We never keep buffers past the handler call.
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
                          trackRange: trackRange, progress: progress, handler: handler)
        } onCancel: {
            box.reader.cancelReading()  // unblocks a pending copyNextSampleBuffer immediately
        }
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
        progress: AsyncStream<Double>.Continuation?,
        handler: FrameHandler
    ) async throws -> VideoProcessingResult {
        // Orientation + downscale (UprightDownscaler.swift). Pass-through allowed: offline buffers are only
        // held for the handler call, and keeping the reader's buffer keeps SDR pixels byte-stable.
        var converter = UprightDownscaler(transform: transform, maxLongestSide: max(maxLongestSide, 16),
                                          renderColorSpace: isHDR ? CGColorSpace(name: CGColorSpace.sRGB) : nil,
                                          allowsPassThrough: true)
        let fps = maxFrameRate > 0 ? maxFrameRate : 1  // properties are mutable: re-validate
        let minGap = (1.0 / fps) * 0.95  // 5% tolerance for jittery gaps just under 1/fps
        let trackStart = trackRange.start.seconds
        let trackDuration = trackRange.duration.seconds

        var poseFrames: [PoseFrame] = []
        var originalStart: TimeInterval?
        var lastKeptPTS: TimeInterval?
        var lastProgress = 0.0
        var index = 0

        func report(_ pts: TimeInterval) {
            guard let progress, trackDuration > 0 else { return }
            // Capped below 1 while reading; the final 1.0 is only sent on success.
            let p = min(max((pts - trackStart) / trackDuration, 0), 0.999)
            if p > lastProgress {
                lastProgress = p
                progress.yield(p)
            }
        }

        while true {
            try Task.checkCancellation()

            struct Step { var pts: TimeInterval; var buffer: CVPixelBuffer? }
            // autoreleasepool: CoreMedia/ObjC objects created here are released per frame instead of
            // piling up until the (long-lived) async task unwinds.
            let step: Step? = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return nil }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard let image = CMSampleBufferGetImageBuffer(sample), pts.isFinite else {
                    return Step(pts: pts, buffer: nil)
                }
                if let last = lastKeptPTS {
                    // Cap by timestamp (not a fixed stride) so VFR sources are thinned correctly.
                    if pts - last < minGap { return Step(pts: pts, buffer: nil) }
                }
                return Step(pts: pts, buffer: try converter.convert(image))
            }

            guard let step else { break }
            report(step.pts)
            guard let buffer = step.buffer else { continue }

            let start = originalStart ?? step.pts
            originalStart = start
            lastKeptPTS = step.pts
            let time = step.pts - start
            decodeObserver?(index)
            let keypoints = try await handler(VideoFrame(pixelBuffer: buffer, time: time, index: index))
            poseFrames.append(PoseFrame(time: time, keypoints: keypoints))
            index += 1
            // The handler may ignore cancellation; stop here rather than decode another frame.
            try Task.checkCancellation()
        }

        switch reader.status {
        case .cancelled: throw CancellationError()
        case .failed:
            logger.error("reader failed after \(index) frames: \(String(describing: reader.error), privacy: .public)")
            throw VideoProcessorError.unreadable
        default: break
        }
        try Task.checkCancellation()
        guard let originalStart, let size = converter.outputSize else {
            throw VideoProcessorError.unreadable  // zero decodable frames
        }
        progress?.yield(1.0)
        return VideoProcessingResult(
            poseFrames: poseFrames,
            imageAspectRatio: Double(size.width) / Double(size.height),
            originalStartTime: originalStart)
    }
}

// @unchecked Sendable: only used to call cancelReading(), which AVAssetReader documents as thread-safe.
private final class ReaderBox: @unchecked Sendable {
    let reader: AVAssetReader
    init(_ reader: AVAssetReader) { self.reader = reader }
}
