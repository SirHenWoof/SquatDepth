import Foundation
import Observation

/// What `HistoryDetailModel` needs from the store (`HistoryStore` conforms). Lets tests inject failures.
protocol HistoryDetailSource: Sendable {
    func load(_ id: UUID) async throws -> LoadedHistoryEntry
    func delete(_ id: UUID) async throws
}

extension HistoryStore: HistoryDetailSource {}

/// One saved result opened from the history list (T3.5, D13). Owns its own `PlaybackModel`.
///
/// Contract (main actor): see HistoryDetailModelTests.
/// - `load()`: `state = .loading`, then `source.load(id)`. Success: `state = .loaded`, `session`, and
///   `presentation = ResultsFormatter.present(session)` with `canChangePerson == false` always (D13), and
///   `playback.load(session:)` (video kept -> player loads `video.mov`; not kept -> `.unavailable`, no player load).
///   `isRemeasured` mirrors `LoadedHistoryEntry.remeasured`. T4b: the player load is
///   `playback.load(session:savedSegments: loaded.savedSegments)` (also on the failed-delete reload): a saved
///   trimmed video plays as a plain file on the stored segments' timeline (they win over re-measured windows;
///   reps outside them get no marker and no jump), with no "Show full video". Failure: `state = .failed`, no presentation,
///   playback untouched.
/// - `remeasuredNote` is `Copy.remeasuredNote` iff `isRemeasured`; `videoNotKeptNote` is `Copy.videoNotKept` iff
///   loaded without a video. `isVideoTrimmed` == `savedSegments != nil` (false before load, after a failure and
///   without a video); `trimmedVideoNote` is `Copy.historyVideoTrimmedNote` iff loaded and `isVideoTrimmed`.
/// - `delete()`: tears playback down, then `source.delete(id)`; success -> `state = .deleted` (the view returns to
///   the list). A throwing delete leaves `state == .loaded`, sets `deleteFailed`, and playback stays usable.
/// - `tearDown()`: `playback.tearDown()` (idempotent).
@MainActor @Observable
final class HistoryDetailModel {
    enum State: Equatable, Sendable { case idle, loading, loaded, failed, deleted }

    let id: UUID
    let playback: PlaybackModel
    private(set) var state: State = .idle
    private(set) var session: AnalysisSession?
    private(set) var presentation: ResultsPresentation?
    private(set) var isRemeasured = false
    private(set) var hasVideo = false
    private(set) var deleteFailed = false
    @ObservationIgnored private let source: any HistoryDetailSource

    init(id: UUID, source: any HistoryDetailSource, playback: PlaybackModel) {
        self.id = id
        self.source = source
        self.playback = playback
    }

    /// Set by `tearDown()`: a load that finishes afterwards must not start the player again.
    @ObservationIgnored private var isTornDown = false

    var remeasuredNote: String? { isRemeasured ? Copy.remeasuredNote : nil }
    /// T4b: the source-time ranges the saved `video.mov` holds (`LoadedHistoryEntry.savedSegments`); nil = the whole
    /// clip (an older entry), no video, not loaded or failed.
    @ObservationIgnored private var savedSegments: [Range<TimeInterval>]?
    /// True iff the loaded entry's video holds only the analysed part.
    private(set) var isVideoTrimmed = false
    /// `Copy.historyVideoTrimmedNote` iff loaded and `isVideoTrimmed`.
    var trimmedVideoNote: String? { state == .loaded && isVideoTrimmed ? Copy.historyVideoTrimmedNote : nil }
    var videoNotKeptNote: String? { state == .loaded && !hasVideo ? Copy.videoNotKept : nil }

    /// Reads the entry (re-measured off main by the store) and shows it. Ignored while a load is in flight or
    /// after the entry was deleted.
    func load() async {
        switch state {
        case .loading, .deleted: return
        case .idle, .loaded, .failed: break
        }
        isTornDown = false
        state = .loading
        do {
            let loaded = try await source.load(id)
            guard state == .loading else { return }
            var shown = ResultsFormatter.present(loaded.session)
            shown.canChangePerson = false  // D13: no Change person inside history.
            session = loaded.session
            presentation = shown
            isRemeasured = loaded.remeasured
            hasVideo = loaded.videoURL != nil
            savedSegments = hasVideo ? loaded.savedSegments : nil
            isVideoTrimmed = savedSegments != nil
            state = .loaded
            if !isTornDown { playback.load(session: loaded.session, savedSegments: savedSegments) }
        } catch {
            guard state == .loading else { return }
            session = nil
            presentation = nil
            isRemeasured = false
            hasVideo = false
            savedSegments = nil
            isVideoTrimmed = false
            state = .failed
        }
    }

    /// Releases the player (the video file is about to go), then deletes the entry. On failure the result stays
    /// open, `deleteFailed` is set and the player is loaded again.
    func delete() async {
        guard state == .loaded || state == .failed else { return }
        deleteFailed = false
        let previous = state
        playback.tearDown()
        do {
            try await source.delete(id)
            state = .deleted
        } catch {
            state = previous
            deleteFailed = true
            if let session, !isTornDown { playback.load(session: session, savedSegments: savedSegments) }
        }
    }

    /// The user saw the delete failure.
    func acknowledgeDeleteFailure() { deleteFailed = false }

    /// Leaving the detail: stop and release the player. Repeatable.
    func tearDown() {
        isTornDown = true
        playback.tearDown()
    }
}
