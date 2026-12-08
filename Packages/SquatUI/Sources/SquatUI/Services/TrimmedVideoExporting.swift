import AVFoundation
import CoreMedia
import Foundation

/// Writes a video holding only `segments` (source-time ranges, seconds) of `source` to `destination` (T2).
/// Throws `TrimmedVideoError` on empty `segments`, an unreadable source, an export failure or a failed
/// validation; on any failure nothing is left at `destination`. `destination` must not exist yet.
protocol TrimmedVideoExporting: Sendable {
    func export(source: URL, segments: [Range<TimeInterval>], to destination: URL) async throws
}

/// Passthrough (`AVAssetExportPresetPassthrough`, `.mov`) export of a `TrimmedAssetBuilder` composition,
/// followed by `TrimmedVideoValidator`. STUB.
struct LiveTrimmedVideoExporter: TrimmedVideoExporting {
    init() {}
    func export(source: URL, segments: [Range<TimeInterval>], to destination: URL) async throws {
        throw TrimmedVideoError.notImplemented
    }
}

/// Checks an exported file against its source and the requested segments: a video track is present
/// (`.noVideoTrack`), the duration is within 2 source frame intervals of the sum of the segments
/// (`.durationMismatch`), and the video track's `preferredTransform` equals the source's
/// (`.transformMismatch`). An unreadable output throws `.unreadableSource`. STUB.
enum TrimmedVideoValidator {
    static func validate(output: URL, source: URL, segments: [Range<TimeInterval>]) async throws {
        throw TrimmedVideoError.notImplemented
    }
}
