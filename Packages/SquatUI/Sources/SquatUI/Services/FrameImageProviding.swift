import AVFoundation
import CoreGraphics
import Foundation

/// Extracts one still frame of a video, upright, for the person picker cards and full frame (milestone 5, P7;
/// picker cards T4) and the history thumbnail.
///
/// Contract:
/// - `playerTime` is a PLAYER time (asset timeline), used as given. Callers pass
///   `PersonPickerPresentation.Card.time` / `FullFrame.time`, which already include
///   `candidates.originalStartTime`; the provider never adds it again.
/// - The image is upright (the track's preferredTransform is applied) and its long side never exceeds 1280 px
///   (`maximumDimension` px for the three-argument call).
/// - The frame is the exact one displayed at `playerTime` (zero tolerance before/after).
/// - A file that does not exist throws `FrameImageError.missingFile`; any other failure throws
///   `FrameImageError.unreadable`.
/// - A task that is already cancelled throws `CancellationError` without returning an image.
protocol FrameImageProviding: Sendable {
    func image(at playerTime: TimeInterval, in url: URL) async throws -> CGImage
    /// Same, with the long side capped at `maximumDimension` px (cards use 2560).
    func image(at playerTime: TimeInterval, in url: URL, maximumDimension: Int) async throws -> CGImage
}

extension FrameImageProviding {
    /// Default for fakes that only implement the two-argument call: ignores `maximumDimension` and forwards to the
    /// 1280 call. `LiveFrameImageProvider` implements it for real.
    func image(at playerTime: TimeInterval, in url: URL, maximumDimension: Int) async throws -> CGImage {
        try await image(at: playerTime, in: url)
    }
}

enum FrameImageError: Error, Equatable {
    /// No file at the URL.
    case missingFile
    /// The file exists but no image could be produced (not a video, no video track, decode failure).
    case unreadable
}

/// `AVAssetImageGenerator` with `appliesPreferredTrackTransform = true`, zero tolerances and
/// `maximumSize` 1280x1280 (or `maximumDimension` squared), using the async `image(at:)` API.
struct LiveFrameImageProvider: FrameImageProviding {
    static let maximumDimension: CGFloat = 1280

    init() {}

    func image(at playerTime: TimeInterval, in url: URL) async throws -> CGImage {
        try await image(at: playerTime, in: url, maximumDimension: Int(Self.maximumDimension))
    }

    func image(at playerTime: TimeInterval, in url: URL, maximumDimension: Int) async throws -> CGImage {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: url.path) else { throw FrameImageError.missingFile }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let side = CGFloat(max(1, maximumDimension))
        generator.maximumSize = CGSize(width: side, height: side)
        generator.dynamicRangePolicy = .forceSDR  // HDR/HLG clips are tone-mapped, not washed out
        // Negative (and NaN) times clamp to the first frame. 600_000 is exact for the common track
        // timescales (600, 24000, 30000, 60000); the generator snaps to the track's own timescale.
        let time = CMTime(seconds: max(0, playerTime), preferredTimescale: 600_000)
        let image: CGImage
        do {
            image = try await generator.image(at: time).image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FrameImageError.unreadable
        }
        try Task.checkCancellation()
        return image
    }
}
