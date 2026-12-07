import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline

/// What `AnalysisViewModel` needs from history (T3.3). The production adapter wraps `HistoryStore`.
/// Contract: both calls may throw; the view model swallows the error and leaves phase and playback untouched.
public protocol HistoryRecording: Sendable {
    /// Saves a new entry; `videoSource` (the working copy) is non-nil only when videos are kept.
    func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?) async throws -> UUID
    /// Updates the choice of an entry created by `save` after a re-pick.
    func updateChoice(id: UUID, session: AnalysisSession) async throws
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
        // TODO(engineer)
        -1
    }

    /// Grabs the frame via `frames` (from `session.videoURL`) and encodes a JPEG whose longest side is
    /// `maxDimension` (aspect kept). Throws if the frame or the encoding fails.
    static func jpegData(for session: AnalysisSession, frames: any FrameImageProviding) async throws -> Data {
        // TODO(engineer)
        throw CancellationError()
    }
}
