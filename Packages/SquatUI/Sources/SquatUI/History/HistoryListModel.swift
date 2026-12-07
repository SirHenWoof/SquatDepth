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

/// State behind `HistoryListView`. Store calls run on the store's own actor; state changes stay on the main actor.
@MainActor @Observable
public final class HistoryListModel {
    public enum LoadState: Equatable, Sendable { case idle, loading, loaded, failed }

    public private(set) var presentation: HistoryListPresentation
    public private(set) var loadState: LoadState = .idle
    /// Non-nil after a failed delete / delete all (rows are kept); cleared by the next successful operation.
    public private(set) var actionError: String?
    @ObservationIgnored public let store: any HistoryManaging
    /// Builds the detail of an entry (T3.5). nil: rows do not open.
    @ObservationIgnored private let makeDetail: (@MainActor (UUID) -> HistoryDetailModel)?
    /// The detail pushed on the list's NavigationStack (nil = the list is on top).
    private(set) var detail: HistoryDetailModel?

    public convenience init(store: any HistoryManaging, initial: HistoryListPresentation = .empty) {
        self.init(store: store, initial: initial, makeDetail: nil)
    }

    init(
        store: any HistoryManaging, initial: HistoryListPresentation = .empty,
        makeDetail: (@MainActor (UUID) -> HistoryDetailModel)?
    ) {
        self.store = store
        self.presentation = initial
        self.makeDetail = makeDetail
    }

    /// Production wiring: the list and its details read the same store actor; details play through
    /// `AVPlayerAdapter` (iOS) or a no-op player (macOS).
    static func live(store: HistoryStore) -> HistoryListModel {
        HistoryListModel(store: store, makeDetail: { id in
            #if os(iOS)
            let player: any PlayerControlling = AVPlayerAdapter()
            #else
            let player: any PlayerControlling = NoOpPlayer()
            #endif
            return HistoryDetailModel(id: id, source: store, playback: PlaybackModel(player: player))
        })
    }

    /// True for entry rows when details can be built; unreadable rows never open.
    func canOpen(_ row: HistoryListPresentation.Row) -> Bool {
        makeDetail != nil && row.opensDetail && row.entryID != nil
    }

    /// Pushes the detail of `row` (ignored when `canOpen(row)` is false).
    func open(_ row: HistoryListPresentation.Row) {
        guard canOpen(row), let id = row.entryID, let makeDetail else { return }
        detail = makeDetail(id)
    }

    /// Pops the detail ("Done", or the back button). The detail view tears its player down when it goes away.
    func closeDetail() { detail = nil }

    /// The open entry was deleted from its detail: pops at once, then reloads so the row and storage line update.
    @discardableResult
    func detailDeleted() -> Task<Void, Never> {
        detail = nil
        return Task { await load() }
    }

    /// Lists entries and total bytes, then rebuilds `presentation`. On failure: `loadState == .failed`, rows kept.
    public func load() async {
        loadState = .loading
        do {
            let listings = try await store.list()
            let bytes = try await store.totalBytes()
            presentation = HistoryListPresentation.present(listings: listings, totalBytes: bytes)
            loadState = .loaded
        } catch {
            loadState = .failed
        }
    }
    /// Deletes one entry, then reloads. On failure keeps the rows and sets `actionError`.
    public func delete(id: UUID) async {
        do {
            try await store.delete(id)
            actionError = nil
        } catch {
            actionError = Copy.historyActionFailed
            return
        }
        await load()
    }
    /// Deletes everything (unreadable rows too), then reloads. On failure keeps the rows and sets `actionError`.
    public func deleteAll() async {
        do {
            try await store.deleteAll()
            actionError = nil
        } catch {
            actionError = Copy.historyActionFailed
            return
        }
        await load()
    }

    /// The thumbnail file of a row (nil for unreadable rows). The file may be missing or empty.
    public func thumbnailURL(for row: HistoryListPresentation.Row) -> URL? {
        row.entryID.map { store.thumbnailURL(for: $0) }
    }
}
