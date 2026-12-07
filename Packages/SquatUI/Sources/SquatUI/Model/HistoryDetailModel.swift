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
///   `isRemeasured` mirrors `LoadedHistoryEntry.remeasured`. Failure: `state = .failed`, no presentation,
///   playback untouched.
/// - `remeasuredNote` is `Copy.remeasuredNote` iff `isRemeasured`; `videoNotKeptNote` is `Copy.videoNotKept` iff
///   loaded without a video.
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

    var remeasuredNote: String? { nil }  // TODO(engineer)
    var videoNotKeptNote: String? { nil }  // TODO(engineer)

    func load() async {}  // TODO(engineer)
    func delete() async {}  // TODO(engineer)
    func tearDown() {}  // TODO(engineer)
}
