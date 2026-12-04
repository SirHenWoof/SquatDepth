import CoreVideo
import Foundation
import SquatCore

// STUB (tester): declarations only, so the tests compile. The cv-engineer implements the behavior
// described in the doc comments; the signatures are the contract the tests are written against.

/// One decoded, orientation-normalized, downsampled frame handed to the per-frame closure.
///
/// CONTRACT: `pixelBuffer` is `kCVPixelFormatType_32BGRA`, upright (display orientation, i.e. the
/// track's preferredTransform already applied), and its longest side is <= `maxLongestSide`.
/// `time` is the normalized presentation time (first kept frame = 0). The processor must not retain
/// frames beyond the call (streaming).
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
public struct VideoProcessor: Sendable {
    public typealias FrameHandler = @Sendable (VideoFrame) async throws -> [Joint: Keypoint]

    public var maxLongestSide: Int
    public var maxFrameRate: Double

    public init(maxLongestSide: Int = 1280, maxFrameRate: Double = 30) {
        self.maxLongestSide = maxLongestSide
        self.maxFrameRate = maxFrameRate
    }

    /// Reads `url`, calls `handler` once per kept frame (in order, one at a time), and returns the
    /// PoseFrames. `progress` receives non-decreasing values in 0...1, ends with 1.0 on success, and
    /// is ALWAYS finished (success, error, or cancellation). Throws `CancellationError` promptly when
    /// the calling task is cancelled, even if the handler ignores cancellation.
    public func process(
        url: URL,
        progress: AsyncStream<Double>.Continuation? = nil,
        handler: FrameHandler
    ) async throws -> VideoProcessingResult {
        throw PipelineStubError.notImplemented
    }
}
