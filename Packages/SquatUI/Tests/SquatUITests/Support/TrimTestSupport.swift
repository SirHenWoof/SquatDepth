import AVFoundation
import CoreGraphics
import Foundation

/// Shared helpers for the trimmed composition / export tests (T2): a clip whose frame `i` is a unique
/// colour, and reading the colour (hence the source frame index) back at a time.
enum TrimTestSupport {
    /// Eight colours at the corners of the RGB cube: pairwise at least 255 apart in one channel, so a frame
    /// survives H.264 and still classifies unambiguously. Frame `i` of a palette clip has colour `palette[i]`.
    static let palette: [ColorClipWriter.RGB] = [
        .black, .red, .green, .blue, .yellow, .magenta, .cyan, .white,
    ]

    /// `palette.count` frames at `fps` (default 10: 0.8 s), frame `i` covering `[i/fps, (i+1)/fps)`.
    static func paletteClip(fps: Double = 10, rotationDegrees: Int = 0) async throws -> URL {
        try await ColorClipWriter.solid(colors: palette, fps: fps, rotationDegrees: rotationDegrees)
    }

    /// Index of the palette colour nearest to `color` (squared RGB distance).
    static func paletteIndex(of color: ColorClipWriter.RGB) -> Int {
        palette.indices.min { distance(palette[$0], color) < distance(palette[$1], color) } ?? -1
    }

    private static func distance(_ a: ColorClipWriter.RGB, _ b: ColorClipWriter.RGB) -> Int {
        (a.r - b.r) * (a.r - b.r) + (a.g - b.g) * (a.g - b.g) + (a.b - b.b) * (a.b - b.b)
    }

    /// The frame of `asset` at `seconds` (zero tolerance, transform applied), or nil when it cannot be made.
    static func image(of asset: AVAsset, at seconds: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    /// The palette index of the frame of `asset` at `seconds`, or nil when no frame can be read.
    static func paletteFrame(of asset: AVAsset, at seconds: Double) async -> Int? {
        guard let image = await image(of: asset, at: seconds),
              let color = ColorClipWriter.centerColor(of: image)
        else { return nil }
        return paletteIndex(of: color)
    }

    static func sum(_ segments: [Range<TimeInterval>]) -> TimeInterval {
        segments.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    /// The source time of display time `d` for back-to-back `segments` (the reference mapping).
    static func sourceTime(forDisplay d: Double, segments: [Range<TimeInterval>]) -> Double {
        var remaining = d
        for s in segments {
            let length = s.upperBound - s.lowerBound
            if remaining < length { return s.lowerBound + remaining }
            remaining -= length
        }
        return segments.last?.upperBound ?? d
    }

    static func transform(of asset: AVAsset) async throws -> CGAffineTransform? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        return try await track.load(.preferredTransform)
    }

    /// A fresh unique, not yet existing, .mov path in a new temp directory (caller removes the directory).
    static func newDestination() throws -> URL {
        try Fixtures.tempDirectory().appendingPathComponent("out-\(UUID().uuidString).mov")
    }
}

/// A thread-safe boolean set once from any isolation (exporter validator seams in the T2 tests).
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
