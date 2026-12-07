import Foundation
import Observation

/// What the history list needs from storage. `HistoryStore` conforms.
public protocol HistoryManaging: Sendable {
    func list() async throws -> [HistoryListing]
    func totalBytes() async throws -> Int64
    func delete(_ id: UUID) async throws
    func deleteAll() async throws
    func thumbnailURL(for id: UUID) -> URL
}

extension HistoryStore: HistoryManaging {}

/// State behind `HistoryListView`.
// TODO(engineer): implement.
@MainActor @Observable
public final class HistoryListModel {
    public enum LoadState: Equatable, Sendable { case idle, loading, loaded, failed }

    public private(set) var presentation: HistoryListPresentation
    public private(set) var loadState: LoadState = .idle
    /// Non-nil after a failed delete / delete all (rows are kept); cleared by the next successful operation.
    public private(set) var actionError: String?
    @ObservationIgnored public let store: any HistoryManaging

    public init(store: any HistoryManaging, initial: HistoryListPresentation = .empty) {
        self.store = store
        self.presentation = initial
    }

    /// Lists entries and total bytes, then rebuilds `presentation`. On failure: `loadState == .failed`, rows kept.
    public func load() async {}
    /// Deletes one entry, then reloads. On failure keeps the rows and sets `actionError`.
    public func delete(id: UUID) async {}
    /// Deletes everything (unreadable rows too), then reloads. On failure keeps the rows and sets `actionError`.
    public func deleteAll() async {}
}
