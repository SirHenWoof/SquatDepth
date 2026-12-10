import CoreGraphics
import Foundation
import ImageIO
import SquatCore
import SquatPipeline

/// What `AnalysisViewModel` needs from history (T3.3). The production adapter wraps `HistoryStore`.
/// Contract: both calls may throw; the view model swallows the error and leaves phase and playback untouched.
/// The view model calls both off the main actor. `thumbnail` is empty when no frame could be grabbed (the result is
/// still saved; the list shows its placeholder).
public protocol HistoryRecording: Sendable {
    /// Saves a new entry; `videoSource` (the working copy) is non-nil only when videos are kept.
    func save(_ session: AnalysisSession, thumbnail: Data, video: HistoryVideoSource?) async throws -> UUID
    /// Updates the choice of an entry created by `save` after a re-pick. `video` (non-nil only when videos are
    /// kept) is the source for re-exporting the saved video for the new person's windows; nil leaves it alone.
    func updateChoice(id: UUID, session: AnalysisSession, video: HistoryVideoSource?) async throws
}

extension HistoryRecording {
    public func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?) async throws -> UUID {
        try await save(session, thumbnail: thumbnail, video: videoSource.map(HistoryVideoSource.full))
    }
    public func updateChoice(id: UUID, session: AnalysisSession) async throws {
        try await updateChoice(id: id, session: session, video: nil)
    }
}

/// "Keep videos in history" (D3), read at save time. Default off.
public protocol HistorySettings: Sendable {
    var keepVideos: Bool { get }
}

/// The default setting: videos are not kept.
public struct KeepVideosOff: HistorySettings {
    public init() {}
    public var keepVideos: Bool { false }
}

/// History thumbnails: a 320 px (longest side) JPEG of the frame at the first rep's bottom, else mid-clip.
enum HistoryThumbnail {
    static let maxDimension = 320

    /// Player time of the frame to grab: with reps, `reps[0].bottomTime + candidates.originalStartTime`;
    /// otherwise `originalStartTime + (times.first + times.last) / 2` (0 offset if there are no times).
    static func playerTime(for session: AnalysisSession) -> TimeInterval {
        let offset = session.candidates.originalStartTime
        if let rep = session.report.analysis.reps.first { return offset + rep.bottomTime }
        guard let first = session.candidates.times.first, let last = session.candidates.times.last else { return offset }
        return offset + (first + last) / 2
    }

    /// Grabs the frame via `frames` (from `session.videoURL`) and encodes a JPEG whose longest side is
    /// `maxDimension` (aspect kept). Throws if the frame or the encoding fails.
    static func jpegData(for session: AnalysisSession, frames: any FrameImageProviding) async throws -> Data {
        let image = try await frames.image(at: playerTime(for: session), in: session.videoURL)
        return try jpeg(scaling: image)
    }

    enum EncodingError: Error { case failed }

    /// Scales `image` so its longest side is `maxDimension` (never upscales), then encodes it as JPEG.
    static func jpeg(scaling image: CGImage, quality: Double = 0.75) throws -> Data {
        let longest = max(image.width, image.height)
        guard longest > 0 else { throw EncodingError.failed }
        let scale = min(1, Double(maxDimension) / Double(longest))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw EncodingError.failed }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { throw EncodingError.failed }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else { throw EncodingError.failed }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw EncodingError.failed }
        return data as Data
    }
}

/// Production `HistoryRecording`: saves into a `HistoryStore`, preparing it (root, backup exclusion, staging sweep)
/// once before the first write.
public actor HistoryStoreRecorder: HistoryRecording {
    private let store: HistoryStore
    private var prepared = false

    public init(store: HistoryStore) { self.store = store }

    /// The store at `HistoryStore.defaultRoot()`; nil if Application Support is unavailable (history is then off).
    public static func live() -> HistoryStoreRecorder? {
        guard let root = try? HistoryStore.defaultRoot() else { return nil }
        return HistoryStoreRecorder(store: HistoryStore(root: root))
    }

    private func prepareOnce() async throws {
        guard !prepared else { return }
        try await store.prepare()
        prepared = true
    }

    public func save(_ session: AnalysisSession, thumbnail: Data, video: HistoryVideoSource?) async throws -> UUID {
        try await prepareOnce()
        return try await store.save(session, thumbnail: thumbnail, video: video).id
    }

    public func updateChoice(id: UUID, session: AnalysisSession, video: HistoryVideoSource?) async throws {
        try await prepareOnce()
        _ = try await store.updateChoice(id: id, session: session, video: video)
    }
}
