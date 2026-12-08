import AVFoundation
import CoreMedia
import Foundation

/// Failures of the trimmed composition / export path (T2).
enum TrimmedVideoError: Error, Equatable {
    /// Kept for source compatibility with the T2 test stubs; never thrown by the implementation.
    case notImplemented
    /// No segments were given to the exporter (the caller clones the working copy when nothing is trimmed),
    /// or every segment clamped to nothing.
    case noSegments
    /// The source (or an exported output being validated) cannot be read as a movie.
    case unreadableSource
    /// The source or the output has no video track.
    case noVideoTrack
    /// The exported duration is more than 2 source frame intervals away from the sum of the segments.
    case durationMismatch
    /// The exported video track's `preferredTransform` differs from the source's.
    case transformMismatch
    /// The export could not be set up (destination exists, no export session) or `AVAssetExportSession` failed.
    case exportFailed
}

/// Builds an `AVMutableComposition` that plays only the given source-time ranges back to back (T2).
///
/// - Ranges are seconds on the SOURCE asset's timeline (the timeline `AVAsset` reports, i.e. the player time
///   of a plain `AVPlayerItem(url:)`), ascending and non-overlapping. Each is clamped to
///   `[0, asset duration]`; ranges that end up empty are skipped (no error).
/// - The FIRST video track is inserted (the one the analysis reads; extra Cinematic / spatial video tracks
///   are not carried) and its `preferredTransform` is copied onto the composition track, so the composition
///   renders upright exactly like the source.
/// - Every audio track is inserted for the same ranges at the matching display offsets (A/V sync kept; a
///   shorter audio track leaves silence). Audio is best effort: an audio track that cannot be inserted is
///   dropped rather than failing the build.
/// - Only the source track's media is inserted: a stretch of a range that falls in an empty edit (or past
///   the track's end) becomes empty time at the same display offset, so display time D always shows what the
///   source shows at `sourceTime(D)` (nothing, in an empty edit).
/// - Times are converted at `timescale` (60 000). Segment boundaries are midpoints between analysed frames
///   (plan design item 2), so the rounding (< 10 us) can never move a frame across a boundary.
/// - Track properties are loaded with the async `load` API.
///
/// Throws `.unreadableSource` when the asset's duration / tracks cannot be loaded, `.noVideoTrack` when it
/// has no video track, and rethrows the AVFoundation error when the video insertion itself fails.
enum TrimmedAssetBuilder {
    static let timescale: CMTimeScale = 60_000

    /// Runs on the caller's actor (`isolation`), so the non-Sendable composition never crosses an isolation
    /// boundary: `AVPlayerAdapter` builds on the main actor, the exporter off it. Only the awaited property
    /// loads suspend; the insertions are edit-list operations (no sample data is read).
    static func build(
        asset: AVAsset, segments: [Range<TimeInterval>], isolation: isolated (any Actor)? = #isolation
    ) async throws -> AVMutableComposition {
        let duration: CMTime
        let videoTracks: [AVAssetTrack]
        let audioTracks: [AVAssetTrack]
        let transform: CGAffineTransform
        do {
            duration = try await asset.load(.duration)
            videoTracks = try await asset.loadTracks(withMediaType: .video)
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw TrimmedVideoError.unreadableSource
        }
        guard let sourceVideo = videoTracks.first else { throw TrimmedVideoError.noVideoTrack }
        do {
            transform = try await sourceVideo.load(.preferredTransform)
        } catch {
            throw TrimmedVideoError.unreadableSource
        }
        var audioSources: [Source] = []
        for track in audioTracks {
            if let edits = try? await mediaRanges(of: track) { audioSources.append(Source(track: track, media: edits)) }
        }
        let video: Source
        do {
            video = Source(track: sourceVideo, media: try await mediaRanges(of: sourceVideo))
        } catch {
            throw TrimmedVideoError.unreadableSource
        }

        let ranges = clampedRanges(segments, duration: duration)
        let composition = AVMutableComposition()
        guard let videoTarget = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw TrimmedVideoError.exportFailed }
        videoTarget.preferredTransform = transform
        var videoEnd = CMTime.zero

        var audio: [(source: Source, target: AVMutableCompositionTrack, end: CMTime)] = []
        for source in audioSources {
            guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            audio.append((source, target, .zero))
        }

        var cursor = CMTime.zero
        for range in ranges {
            try insert(range, of: video, into: videoTarget, at: cursor, trackEnd: &videoEnd)
            for index in audio.indices.reversed() {
                do {
                    try insert(range, of: audio[index].source, into: audio[index].target, at: cursor, trackEnd: &audio[index].end)
                } catch {
                    composition.removeTrack(audio[index].target)
                    audio.remove(at: index)
                }
            }
            cursor = cursor + range.duration
        }
        // The video track spans the whole display timeline, even when the last range ends in an empty edit.
        if cursor > videoEnd {
            videoTarget.insertEmptyTimeRange(CMTimeRange(start: videoEnd, end: cursor))
        }
        // An audio track that received nothing is removed: an empty track only confuses the exporter.
        for entry in audio where entry.end == .zero {
            composition.removeTrack(entry.target)
        }
        return composition
    }

    /// A source track and the track-time ranges where it has media (its non-empty edits).
    private struct Source {
        var track: AVAssetTrack
        var media: [CMTimeRange]
    }

    /// The track-time ranges of `track`'s non-empty edits. An empty edit (e.g. a first frame whose timestamp
    /// is not zero) has no media: inserting it with `insertTimeRange(_:of:at:)` would pull in media from
    /// outside the range, so those stretches are inserted as empty time instead.
    private static func mediaRanges(
        of track: AVAssetTrack, isolation: isolated (any Actor)? = #isolation
    ) async throws -> [CMTimeRange] {
        let segments = try await track.load(.segments)
        if segments.isEmpty {
            let range = try await track.load(.timeRange)
            return range.duration > .zero ? [range] : []
        }
        return segments.filter { !$0.isEmpty }.map(\.timeMapping.target).filter { $0.duration > .zero }
    }

    /// Inserts the part of `range` (source track time) where `source` has media into `target` at display
    /// time `at` plus the offset into `range`. Stretches without media become empty time (video) / silence
    /// (audio); `trackEnd` is where `target` currently ends, so a gap before an insertion is filled with empty
    /// time first and the track's edits stay aligned with the display timeline.
    private static func insert(
        _ range: CMTimeRange, of source: Source, into target: AVMutableCompositionTrack, at displayStart: CMTime,
        trackEnd: inout CMTime
    ) throws {
        for media in source.media {
            let piece = range.intersection(media)
            guard piece.duration > .zero else { continue }
            let at = displayStart + (piece.start - range.start)
            if at > trackEnd {
                target.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: at))
            }
            try target.insertTimeRange(piece, of: source.track, at: at)
            trackEnd = at + piece.duration
        }
    }

    /// `segments` at `timescale`, clamped to `[0, duration]`, non-finite or empty results dropped.
    static func clampedRanges(_ segments: [Range<TimeInterval>], duration: CMTime) -> [CMTimeRange] {
        let end = duration.isNumeric ? duration.convertScale(timescale, method: .roundHalfAwayFromZero) : .zero
        let bounds = CMTimeRange(start: .zero, end: end)
        return segments.compactMap { segment in
            guard segment.lowerBound.isFinite, segment.upperBound.isFinite else { return nil }
            let start = CMTimeClampToRange(cmTime(segment.lowerBound), range: bounds)
            let stop = CMTimeClampToRange(cmTime(segment.upperBound), range: bounds)
            guard stop > start else { return nil }
            return CMTimeRange(start: start, end: stop)
        }
    }

    static func cmTime(_ seconds: TimeInterval) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: timescale)
    }
}
