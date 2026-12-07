import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

/// T3.4 x T3.5: rows push the history detail; Done pops; a delete from the detail pops and reloads the list.
/// `.onChange(of: model.state)` (which calls `onDeleted`) never runs in package tests, so the wiring is checked by
/// calling the closures `HistoryListView.detailView(for:)` hands to `HistoryDetailView` (device check: the real tap).
@MainActor
@Suite("History list navigation")
struct HistoryListNavigationTests {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    private func settings() -> UserDefaultsHistorySettings {
        let suite = "HistoryListNavigationTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return UserDefaultsHistorySettings(defaults: d)
    }

    private func store() async throws -> HistoryStore {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        try await store.prepare()
        return store
    }

    private func session() -> AnalysisSession {
        SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])]))
    }

    private func listModel(_ store: HistoryStore) -> HistoryListModel {
        HistoryListModel(store: store, makeDetail: { id in
            HistoryDetailModel(
                id: id, source: store,
                playback: PlaybackModel(player: FakePlayer(), buildTimeline: { _ in .cancelled }))
        })
    }

    @Test func withoutADetailFactoryNoRowOpens() async throws {
        let s = try await store()
        _ = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let m = HistoryListModel(store: s)
        await m.load()
        let row = try #require(m.presentation.rows.first)
        #expect(!m.canOpen(row))
        m.open(row)
        #expect(m.detail == nil)
    }

    @Test func openingAnEntryRowMakesItsDetail() async throws {
        let s = try await store()
        let entry = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let m = listModel(s)
        await m.load()
        let row = try #require(m.presentation.rows.first)
        #expect(m.canOpen(row))
        m.open(row)
        #expect(m.detail?.id == entry.id)
        m.closeDetail()
        #expect(m.detail == nil)
    }

    @Test func unreadableRowsDoNotOpen() async throws {
        let s = try await store()
        try FileManager.default.createDirectory(
            at: s.root.appendingPathComponent("junk", isDirectory: true), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: s.root.appendingPathComponent("junk").appendingPathComponent("entry.json"))
        let m = listModel(s)
        await m.load()
        let row = try #require(m.presentation.rows.first)
        #expect(row.isUnreadable)
        #expect(!m.canOpen(row))
        m.open(row)
        #expect(m.detail == nil)
    }

    @Test func deletingFromTheDetailPopsAndReloadsTheList() async throws {
        let s = try await store()
        let a = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let b = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let m = listModel(s)
        await m.load()
        #expect(m.presentation.rows.count == 2)
        let row = try #require(m.presentation.rows.first { $0.entryID == a.id })
        m.open(row)
        let detail = try #require(m.detail)

        let view = HistoryListView(model: m, settings: settings())
        let detailView = view.detailView(for: detail)
        await detail.load()
        #expect(detail.state == .loaded)
        await detail.delete()
        #expect(detail.state == .deleted)
        // What `.onChange(of: model.state)` does on `.deleted`.
        detailView.onDeleted()
        #expect(m.detail == nil, "deleting from the detail returns to the list")
        try await waitUntil { m.presentation.rows.map(\.entryID) == [b.id] }
        #expect(m.loadState == .loaded)
    }

    @Test func doneFromTheDetailPops() async throws {
        let s = try await store()
        _ = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let m = listModel(s)
        await m.load()
        m.open(try #require(m.presentation.rows.first))
        let detail = try #require(m.detail)
        let detailView = HistoryListView(model: m, settings: settings()).detailView(for: detail)
        detailView.onDone()
        #expect(m.detail == nil)
    }

    @Test func detailPushedFromTheListRenders() async throws {
        let s = try await store()
        _ = try await s.save(session(), thumbnail: jpeg, videoSource: nil)
        let m = listModel(s)
        await m.load()
        m.open(try #require(m.presentation.rows.first))
        let detail = try #require(m.detail)
        let view = HistoryListView(model: m, settings: settings())
        let pushed = NavigationStack { view.detailView(for: detail) }
        _ = view.body
        let r = ImageRenderer(content: pushed.frame(width: 390, height: 844))
        r.scale = 1
        #expect((r.cgImage?.width ?? 0) > 0)
        await detail.load()
        let r2 = ImageRenderer(content: NavigationStack { view.detailView(for: detail) }.frame(width: 390, height: 844))
        r2.scale = 1
        #expect((r2.cgImage?.width ?? 0) > 0)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition not met in time")
    }
}
