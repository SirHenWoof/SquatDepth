import SwiftUI
import Testing
@testable import SquatUI

/// T3.4 views: smoke renders and the ImportView entry. (`.task`/swipe/confirmation presentation are device-checked.)
@MainActor
@Suite("History list view")
struct HistoryListViewTests {
    private struct Quiet: HistoryManaging {
        func list() async throws -> [HistoryListing] { [] }
        func totalBytes() async throws -> Int64 { 0 }
        func delete(_ id: UUID) async throws {}
        func deleteAll() async throws {}
        func thumbnailURL(for id: UUID) -> URL { URL(fileURLWithPath: "/nonexistent/\(id.uuidString).jpg") }
    }

    private func settings(keep: Bool = false) -> UserDefaultsHistorySettings {
        let suite = "HistoryListViewTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        let s = UserDefaultsHistorySettings(defaults: d)
        s.keepVideos = keep
        return s
    }

    private func smoke<V: View>(_ view: V, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
        _ = view.body
        let r = ImageRenderer(content: view.frame(width: 390, height: 844))
        r.scale = 1
        #expect((r.cgImage?.width ?? 0) > 0, "\(label) failed to render", sourceLocation: sourceLocation)
    }

    private func model(_ listings: [HistoryListing], bytes: Int64 = 0) -> HistoryListModel {
        HistoryListModel(
            store: Quiet(),
            initial: .present(listings: listings, totalBytes: bytes))
    }

    @Test func rendersEmptyState() {
        smoke(HistoryListView(model: model([]), settings: settings()), "empty")
    }

    @Test func rendersRowsWithAndWithoutVideoAndUnreadable() {
        let T = HistoryListPresentationTests.self
        let listings: [HistoryListing] = [
            .entry(T.entry(1, hasVideo: true)), .entry(T.entry(2, hasVideo: false)),
            .entry(T.entry(3, summary: HistoryRepSummary(total: 0, passed: 0, failed: 0, uncertain: 0))),
            .unreadable(UnreadableHistoryEntry(directoryName: "junk", reason: .corrupt, bytes: 4)),
            .unreadable(UnreadableHistoryEntry(directoryName: "new", reason: .unsupportedVersion(9), bytes: 4)),
        ]
        smoke(HistoryListView(model: model(listings, bytes: 123_456_789), settings: settings()), "rows")
        smoke(HistoryListView(model: model(listings), settings: settings(keep: true)), "keep on")
    }

    @Test func rendersManyRows() {
        let listings: [HistoryListing] = (1...60).map { .entry(HistoryListPresentationTests.entry($0, at: 1_800_000_000 + Double($0) * 86_400)) }
        smoke(HistoryListView(model: model(listings, bytes: 9_999_999_999), settings: settings()), "60 rows")
    }

    // MARK: ImportView entry

    @Test func importViewShowsHistoryOnlyWhenAModelIsGiven() {
        let without = ImportView(store: FakeImporter(), onPick: { _, _ in })
        #expect(!without.showsHistoryButton)
        let with = ImportView(store: FakeImporter(), onPick: { _, _ in }, history: model([]))
        #expect(with.showsHistoryButton)
        #expect(with.historyLabel == Copy.historyTitle)
    }

    @Test func importViewWithHistoryStillRenders() {
        smoke(ImportView(store: FakeImporter(), onPick: { _, _ in }, history: model([])), "import with history")
    }

    // MARK: Copy

    @Test func historyCopyIsPresentAndDistinct() {
        let all = [Copy.historyTitle, Copy.historyEmptyTitle, Copy.historyEmptyMessage, Copy.historyDelete,
                   Copy.historyDeleteAll, Copy.historyDeleteAllConfirmTitle, Copy.historyDeleteAllConfirmMessage,
                   Copy.historyUnreadableTitle, Copy.historyUnreadableCorrupt, Copy.historyUnreadableNewer,
                   Copy.historyLoadFailed, Copy.historyActionFailed, Copy.keepVideosToggle, Copy.keepVideosFootnote,
                   Copy.videoNotKept]
        #expect(all.allSatisfy { !$0.isEmpty && !$0.contains("TODO") }, "placeholder copy")
        #expect(Set(all).count == all.count)
        #expect(Copy.keepVideosToggle == "Keep videos in history")
        #expect(Copy.videoNotKept == "Video not kept")
        #expect(Copy.historyTitle == "History")
        #expect(Copy.historyDeleteAll == "Delete all")
    }

    @Test func keepVideosFootnoteMentionsStorage() {
        #expect(Copy.keepVideosFootnote.lowercased().contains("storage") || Copy.keepVideosFootnote.lowercased().contains("space"))
    }

    @Test func storageCopyEmbedsTheSize() {
        #expect(Copy.historyStorageUsed("12 MB").contains("12 MB"))
    }

    @Test func repSummaryCopyHandlesPlurals() {
        #expect(Copy.historyRepSummary(total: 1, passed: 1, failed: 0, uncertain: 0).contains("1 rep"))
        #expect(!Copy.historyRepSummary(total: 1, passed: 1, failed: 0, uncertain: 0).contains("1 reps"))
        #expect(Copy.historyRepSummary(total: 3, passed: 1, failed: 1, uncertain: 1).contains("3 reps"))
    }
}
