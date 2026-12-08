import AVFoundation
import CoreMedia
import Foundation

/// Failures of the trimmed composition / export path (T2). STUB: the cases are the contract the tests use.
enum TrimmedVideoError: Error, Equatable {
    case notImplemented
    case noSegments
    case unreadableSource
    case noVideoTrack
    case durationMismatch
    case transformMismatch
    case exportFailed
}

/// Builds an `AVMutableComposition` that plays only the given source-time ranges back to back (T2).
/// Ranges are seconds on the SOURCE asset's timeline, ascending and non-overlapping; each is clamped to
/// `[0, asset duration]` and ranges that end up empty are skipped. Video and audio tracks are inserted and the
/// video track's `preferredTransform` is copied. STUB.
enum TrimmedAssetBuilder {
    static func build(asset: AVAsset, segments: [Range<TimeInterval>]) async throws -> AVMutableComposition {
        throw TrimmedVideoError.notImplemented
    }
}
