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
    /// Shortest analyzable clip; equals `RecordingLimits.defaultMinClipDuration`.
    public static let minDuration: TimeInterval = RecordingLimits.defaultMinClipDuration
    /// Longest analyzable clip (10 minutes).
    public static let maxDuration: TimeInterval = 600

    /// Probes `url`. Throws `VideoProcessorError` (`.fileNotFound`, `.unreadable`, `.noVideoTrack`);
    /// never returns a partial result. `durationProvider` replaces the asset duration (tests).
    ///
    /// Only container metadata is loaded (readability, duration, track list, video track time
    /// range); no sample is decoded, so this is cheap even for long clips.
    public static func probe(
        _ url: URL,
        durationProvider: (@Sendable (URL) async throws -> TimeInterval)? = nil
    ) async throws -> VideoProbeResult {
        guard FileManager.default.fileExists(atPath: url.path) else { throw VideoProcessorError.fileNotFound }
        let asset = AVURLAsset(url: url)
        let assetDuration: CMTime
        let videoTracks: [AVAssetTrack]
        do {
            guard try await asset.load(.isReadable) else { throw VideoProcessorError.unreadable }
            assetDuration = try await asset.load(.duration)
            videoTracks = try await asset.loadTracks(withMediaType: .video)
        } catch let error as VideoProcessorError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VideoProcessorError.unreadable  // AVFoundation could not open/parse it
        }
        guard let track = videoTracks.first else { throw VideoProcessorError.noVideoTrack }
        // A video track with no time range (e.g. a header without samples) is not analyzable.
        let range: CMTimeRange
        do { range = try await track.load(.timeRange) } catch { throw VideoProcessorError.unreadable }
        guard range.duration.isValid, range.duration.isNumeric, range.duration.seconds > 0 else {
            throw VideoProcessorError.unreadable
        }

        let duration: TimeInterval
        if let durationProvider {
            duration = try await durationProvider(url)
        } else {
            guard assetDuration.isValid, assetDuration.isNumeric else { throw VideoProcessorError.unreadable }
            duration = assetDuration.seconds
        }
        guard duration.isFinite, duration > 0 else { throw VideoProcessorError.unreadable }
        return VideoProbeResult(duration: duration, hasVideo: true)
    }
}
