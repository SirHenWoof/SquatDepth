import Foundation
import Testing
@testable import SquatUI

private actor ListFakeHistory: HistoryManaging {
    var listings: [HistoryListing]
    var bytes: Int64
    var failList = false
    var failDelete = false
    private(set) var deleted: [UUID] = []
    private(set) var deletedAllCount = 0

    init(_ listings: [HistoryListing] = [], bytes: Int64 = 0) { self.listings = listings; self.bytes = bytes }
    func setFailList(_ v: Bool) { failList = v }
    func setFailDelete(_ v: Bool) { failDelete = v }

    struct Boom: Error {}
    func list() async throws -> [HistoryListing] { if failList { throw Boom() }; return listings }
    func totalBytes() async throws -> Int64 { bytes }
    func delete(_ id: UUID) async throws {
        if failDelete { throw Boom() }
        deleted.append(id)
        listings.removeAll { if case let .entry(e) = $0 { return e.id == id } else { return false } }
    }
    func deleteAll() async throws {
        if failDelete { throw Boom() }
        deletedAllCount += 1
        listings = []
        bytes = 0
    }
    nonisolated func thumbnailURL(for id: UUID) -> URL { URL(fileURLWithPath: "/tmp/\(id.uuidString)/thumb.jpg") }
}

@MainActor
@Suite("HistoryListModel")
struct HistoryListModelTests {
    typealias T = HistoryListPresentationTests

    @Test func startsIdleAndEmpty() {
        let m = HistoryListModel(store: ListFakeHistory())
        #expect(m.loadState == .idle)
        #expect(m.presentation == .empty)
        #expect(m.actionError == nil)
    }

    @Test func loadPublishesRowsAndStorage() async {
        let a = T.entry(1), b = T.entry(2)
        let m = HistoryListModel(store: ListFakeHistory([.entry(a), .entry(b)], bytes: 5_000_000))
        await m.load()
        #expect(m.loadState == .loaded)
        #expect(m.presentation.rows.map(\.entryID) == [a.id, b.id])
        #expect(m.presentation.storageText != nil)
    }

    @Test func loadOfNothingIsLoadedAndEmpty() async {
        let m = HistoryListModel(store: ListFakeHistory())
        await m.load()
        #expect(m.loadState == .loaded)
        #expect(m.presentation.isEmpty)
    }

    @Test func loadFailureSetsFailedAndKeepsPreviousRows() async {
        let store = ListFakeHistory([.entry(T.entry(1))])
        let m = HistoryListModel(store: store)
        await m.load()
        await store.setFailList(true)
        await m.load()
        #expect(m.loadState == .failed)
        #expect(m.presentation.rows.count == 1)
    }

    @Test func deleteRemovesTheEntryAndReloads() async {
        let a = T.entry(1), b = T.entry(2)
        let store = ListFakeHistory([.entry(a), .entry(b)])
        let m = HistoryListModel(store: store)
        await m.load()
        await m.delete(id: a.id)
        #expect(await store.deleted == [a.id])
        #expect(m.presentation.rows.map(\.entryID) == [b.id])
        #expect(m.actionError == nil)
    }

    @Test func deleteFailureKeepsRowsAndReportsAnError() async {
        let a = T.entry(1)
        let store = ListFakeHistory([.entry(a)])
        let m = HistoryListModel(store: store)
        await m.load()
        await store.setFailDelete(true)
        await m.delete(id: a.id)
        #expect(m.presentation.rows.count == 1)
        #expect(m.actionError == Copy.historyActionFailed)
    }

    @Test func aLaterSuccessClearsTheActionError() async {
        let a = T.entry(1)
        let store = ListFakeHistory([.entry(a)])
        let m = HistoryListModel(store: store)
        await m.load()
        await store.setFailDelete(true)
        await m.delete(id: a.id)
        await store.setFailDelete(false)
        await m.delete(id: a.id)
        #expect(m.actionError == nil)
        #expect(m.presentation.isEmpty)
    }

    @Test func deleteAllClearsEverythingIncludingUnreadable() async {
        let store = ListFakeHistory([.entry(T.entry(1)), .unreadable(UnreadableHistoryEntry(directoryName: "x", reason: .corrupt, bytes: 3))], bytes: 99)
        let m = HistoryListModel(store: store)
        await m.load()
        await m.deleteAll()
        #expect(await store.deletedAllCount == 1)
        #expect(m.presentation.isEmpty)
        #expect(m.presentation.storageText == nil)
    }

    @Test func deleteAllFailureKeepsRowsAndReportsAnError() async {
        let store = ListFakeHistory([.entry(T.entry(1))])
        let m = HistoryListModel(store: store)
        await m.load()
        await store.setFailDelete(true)
        await m.deleteAll()
        #expect(m.presentation.rows.count == 1)
        #expect(m.actionError == Copy.historyActionFailed)
    }
}
