import Foundation
import SquatCore
import SquatPipeline

// TODO(engineer): T3.2 stub. Layout: <root>/<uuid>/{entry.json, candidates.sqdc, thumb.jpg, video.mov?},
// atomic writes via <root>/.staging/<uuid> + rename.

public actor HistoryStore {
    public nonisolated let root: URL

    /// - Parameters:
    ///   - pipelineVersion: the "current" version (injectable for tests).
    ///   - now: clock for `createdAt`/`updatedAt`.
    public init(
        root: URL, pipelineVersion: Int = PipelineVersion.current, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.root = root
    }

    /// Application Support/History.
    public static func defaultRoot() throws -> URL { throw HistoryStoreError.notImplemented }

    /// Creates the root, marks it excluded from backup, deletes everything under `.staging`.
    public func prepare() throws { throw HistoryStoreError.notImplemented }

    /// Saves a finished session as a new entry (`id` new unless given). `videoSource` (if any) is copied to
    /// `video.mov`; `thumbnail` is JPEG data. Atomic: either the whole entry appears or nothing does.
    @discardableResult
    public func save(_ session: AnalysisSession, thumbnail: Data, videoSource: URL?, id: UUID = UUID()) throws -> HistoryEntry {
        throw HistoryStoreError.notImplemented
    }

    /// Reads `entry.json` files only. Newest `createdAt` first, then unreadable ones (by directory name).
    /// `.staging` and stray files are ignored. Nothing is deleted.
    public func list() throws -> [HistoryListing] { throw HistoryStoreError.notImplemented }

    /// Decodes the candidates and rebuilds the session with `PosePipeline` off the main thread.
    public func load(_ id: UUID) async throws -> LoadedHistoryEntry { throw HistoryStoreError.notImplemented }

    /// Stores `session.choice` (+ anchor, summary, updatedAt) for an existing entry after a re-pick.
    @discardableResult
    public func updateChoice(id: UUID, session: AnalysisSession) throws -> HistoryEntry {
        throw HistoryStoreError.notImplemented
    }

    public func delete(_ id: UUID) throws { throw HistoryStoreError.notImplemented }
    public func deleteAll() throws { throw HistoryStoreError.notImplemented }

    /// Sum of file sizes under the root (including unreadable entries, excluding nothing).
    public func totalBytes() throws -> Int64 { throw HistoryStoreError.notImplemented }

    public nonisolated func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public nonisolated func thumbnailURL(for id: UUID) -> URL { directory(for: id).appendingPathComponent("thumb.jpg") }
}
