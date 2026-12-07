import AVFoundation
import Foundation

/// Result of a cheap asset load: no frames are decoded.
public struct VideoProbeResult: Sendable, Equatable {
    public let duration: TimeInterval
    public let hasVideo: Bool
    public init(duration: TimeInterval, hasVideo: Bool) {
        self.duration = duration
        self.hasVideo = hasVideo
    }
}

/// Cheap pre-flight check of a video file (duration, has-video) before Vision runs.
public enum VideoProbe {
    enum StubError: Error { case notImplemented }  // TODO(engineer): remove with the stub

    /// Shortest analyzable clip; equals `RecordingLimits.defaultMinClipDuration`.
    public static let minDuration: TimeInterval = RecordingLimits.defaultMinClipDuration
    /// Longest analyzable clip (10 minutes).
    public static let maxDuration: TimeInterval = 600

    /// Probes `url`. Throws `VideoProcessorError` (`.fileNotFound`, `.unreadable`, `.noVideoTrack`);
    /// never returns a partial result. `durationProvider` replaces the asset duration (tests).
    public static func probe(
        _ url: URL,
        durationProvider: (@Sendable (URL) async throws -> TimeInterval)? = nil
    ) async throws -> VideoProbeResult {
        // TODO(engineer): implement with AVURLAsset.load(.isReadable, .duration, video tracks).
        throw StubError.notImplemented
    }
}
