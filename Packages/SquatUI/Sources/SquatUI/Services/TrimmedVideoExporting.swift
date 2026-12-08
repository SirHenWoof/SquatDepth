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
/// followed by `TrimmedVideoValidator` against the CLAMPED segments (what the composition actually holds).
///
/// - Empty `segments`, or segments that all clamp to nothing, throw `.noSegments` before anything is written.
/// - An existing `destination` throws `.exportFailed` and is left untouched (never overwritten or removed).
/// - An unreadable / non-movie source throws `.unreadableSource` (or `.noVideoTrack`).
/// - An `AVAssetExportSession` failure (e.g. an unwritable destination) throws `.exportFailed`; task
///   cancellation rethrows `CancellationError`.
/// - On every failure after the destination check (including cancellation and a failed validation), whatever
///   the session wrote at `destination` is removed.
/// - No re-encode: the compressed samples are copied. The output keeps the source codec (HEVC/H.264), colour
///   metadata and the video track's `preferredTransform`.
struct LiveTrimmedVideoExporter: TrimmedVideoExporting {
    typealias Validate = @Sendable (_ output: URL, _ source: URL, _ segments: [Range<TimeInterval>]) async throws -> Void

    /// Runs after the export; `TrimmedVideoValidator.validate` in the app. A test seam: its error is rethrown
    /// as is (after the output is removed).
    private let validate: Validate

    init(validate: @escaping Validate = { try await TrimmedVideoValidator.validate(output: $0, source: $1, segments: $2) }) {
        self.validate = validate
    }

    func export(source: URL, segments: [Range<TimeInterval>], to destination: URL) async throws {
        guard !segments.isEmpty else { throw TrimmedVideoError.noSegments }
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw TrimmedVideoError.exportFailed }
        do {
            try await write(source: source, segments: segments, to: destination)
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    private func write(source: URL, segments: [Range<TimeInterval>], to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let duration: CMTime
        do {
            guard try await asset.load(.isReadable) else { throw TrimmedVideoError.unreadableSource }
            duration = try await asset.load(.duration)
        } catch {
            throw TrimmedVideoError.unreadableSource
        }
        let clamped = TrimmedAssetBuilder.clampedRanges(segments, duration: duration)
        guard !clamped.isEmpty else { throw TrimmedVideoError.noSegments }
        try Task.checkCancellation()
        let composition = try await TrimmedAssetBuilder.build(asset: asset, segments: segments)
        try Task.checkCancellation()
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw TrimmedVideoError.exportFailed
        }
        session.shouldOptimizeForNetworkUse = false
        do {
            try await session.export(to: destination, as: .mov)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TrimmedVideoError.exportFailed
        }
        try Task.checkCancellation()
        let held = clamped.map { $0.start.seconds..<$0.end.seconds }
        try await validate(destination, source, held)
    }
}

/// Checks an exported file against its source and the requested segments: a video track is present
/// (`.noVideoTrack`), the duration is within 2 source frame intervals of the sum of the segments
/// (`.durationMismatch`), and the video track's `preferredTransform` equals the source's
/// (`.transformMismatch`). An unreadable output (or source) throws `.unreadableSource`.
///
/// The frame interval is the source video track's `minFrameDuration`, else `1 / nominalFrameRate`, else 1/30 s.
enum TrimmedVideoValidator {
    static func validate(output: URL, source: URL, segments: [Range<TimeInterval>]) async throws {
        let (sourceTrack, _) = try await videoTrack(of: source)
        let (outputTrack, outputDuration) = try await videoTrack(of: output)
        let sourceTransform: CGAffineTransform
        let outputTransform: CGAffineTransform
        let step: TimeInterval
        do {
            sourceTransform = try await sourceTrack.load(.preferredTransform)
            outputTransform = try await outputTrack.load(.preferredTransform)
            step = try await frameInterval(of: sourceTrack)
        } catch {
            throw TrimmedVideoError.unreadableSource
        }
        let expected = segments.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        guard abs(outputDuration - expected) <= 2 * step + 1e-6 else { throw TrimmedVideoError.durationMismatch }
        guard outputTransform == sourceTransform else { throw TrimmedVideoError.transformMismatch }
    }

    private static func videoTrack(of url: URL) async throws -> (AVAssetTrack, TimeInterval) {
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        let duration: CMTime
        do {
            guard try await asset.load(.isReadable) else { throw TrimmedVideoError.unreadableSource }
            duration = try await asset.load(.duration)
            tracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw TrimmedVideoError.unreadableSource
        }
        guard let track = tracks.first else { throw TrimmedVideoError.noVideoTrack }
        guard duration.isNumeric else { throw TrimmedVideoError.unreadableSource }
        return (track, duration.seconds)
    }

    private static func frameInterval(of track: AVAssetTrack) async throws -> TimeInterval {
        let minimum = try await track.load(.minFrameDuration)
        if minimum.isNumeric, minimum.seconds > 0 { return minimum.seconds }
        let rate = try await track.load(.nominalFrameRate)
        if rate > 0 { return 1 / Double(rate) }
        return 1.0 / 30
    }
}
