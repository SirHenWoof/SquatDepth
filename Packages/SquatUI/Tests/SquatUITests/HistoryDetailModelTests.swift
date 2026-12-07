import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// T3.5: history detail (D13 no Change person, "Video not kept", re-measured note, delete returns to list).
// Uses a real HistoryStore on a temp root and a FakePlayer. Contract: HistoryDetailModel's doc comment.

/// Forwards to a real store; optionally fails `delete`.
private struct Source: HistoryDetailSource {
    var store: HistoryStore
    var failDelete = false
    struct Boom: Error {}
    func load(_ id: UUID) async throws -> LoadedHistoryEntry { try await store.load(id) }
    func delete(_ id: UUID) async throws {
        if failDelete { throw Boom() }
        try await store.delete(id)
    }
}

@MainActor
@Suite("HistoryDetailModel")
struct HistoryDetailModelTests {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    private func makeStore(version: Int = PipelineVersion.current) async throws -> HistoryStore {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, pipelineVersion: version)
        try await store.prepare()
        return store
    }

    private func videoFile() throws -> URL {
        let url = try Fixtures.tempDirectory().appendingPathComponent("clip.mov")
        try Data([1, 2, 3, 4]).write(to: url)
        return url
    }

    private func twoPeople() -> AnalysisSession {
        let set = SyntheticScene.candidates([
            SyntheticLifter(depths: [0.4, 0.4], cx: 0.25), SyntheticLifter(depths: [-0.3, -0.3], cx: 0.75),
        ])
        return SyntheticScene.session(set)
    }

    private func oneLifter() -> AnalysisSession {
        SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])]))
    }

    private func model(
        _ store: HistoryStore, id: UUID, failDelete: Bool = false
    ) -> (HistoryDetailModel, FakePlayer) {
        let player = FakePlayer()
        let playback = PlaybackModel(player: player, buildTimeline: { _ in .cancelled })
        return (HistoryDetailModel(id: id, source: Source(store: store, failDelete: failDelete), playback: playback), player)
    }

    // MARK: Copy

    @Test func copyStrings() {
        #expect(Copy.historyDone == "Done")
        #expect(Copy.videoNotKept == "Video not kept")
        #expect(Copy.remeasuredNote.contains("re-measured"))
        #expect(Copy.remeasuredNote.contains("current version"))
    }

    // MARK: load

    @Test func startsIdleWithNothingShown() async throws {
        let store = try await makeStore()
        let (m, player) = model(store, id: UUID())
        #expect(m.state == .idle)
        #expect(m.presentation == nil)
        #expect(player.calls.isEmpty)
    }

    @Test func loadShowsTheStoredResultsAndLoadsTheKeptVideo() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: try videoFile())
        let (m, player) = model(store, id: entry.id)
        await m.load()
        #expect(m.state == .loaded)
        let loaded = try await store.load(entry.id)
        #expect(m.presentation?.summary == ResultsFormatter.present(loaded.session).summary)
        #expect(m.presentation?.rows.count == entry.summary.total)
        #expect(player.loads == [store.directory(for: entry.id).appendingPathComponent("video.mov")])
        #expect(m.videoNotKeptNote == nil)
        #expect(m.remeasuredNote == nil)
        #expect(m.isRemeasured == false)
    }

    @Test func noChangePersonEvenWhenTwoPeopleArePickable() async throws {
        let store = try await makeStore()
        let session = twoPeople()
        #expect(ResultsFormatter.present(session).canChangePerson, "precondition: the scene offers a choice live")
        let entry = try await store.save(session, thumbnail: jpeg, videoSource: nil)
        let (m, _) = model(store, id: entry.id)
        await m.load()
        #expect(m.presentation != nil)
        #expect(m.presentation?.canChangePerson == false)
    }

    @Test func videoNotKeptShowsResultsAndUnavailablePlayback() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let (m, player) = model(store, id: entry.id)
        await m.load()
        #expect(m.state == .loaded)
        #expect(m.presentation?.rows.count == entry.summary.total)
        #expect(m.videoNotKeptNote == Copy.videoNotKept)
        #expect(m.playback.state == .unavailable)
        #expect(player.loads.isEmpty)
    }

    @Test func differentPipelineVersionShowsTheRemeasuredNote() async throws {
        let store = try await makeStore(version: 41)
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let newer = HistoryStore(root: store.root, pipelineVersion: 42)
        let (m, _) = model(newer, id: entry.id)
        await m.load()
        #expect(m.state == .loaded)
        #expect(m.isRemeasured)
        #expect(m.remeasuredNote == Copy.remeasuredNote)
        #expect(m.presentation?.canChangePerson == false)
    }

    @Test func missingEntryFailsWithoutTouchingPlayback() async throws {
        let store = try await makeStore()
        let (m, player) = model(store, id: UUID())
        await m.load()
        #expect(m.state == .failed)
        #expect(m.presentation == nil)
        #expect(m.session == nil)
        #expect(player.calls.isEmpty)
        #expect(m.playback.state == .idle)
    }

    // MARK: delete, tearDown

    @Test func deleteTearsPlaybackDownThenRemovesTheEntryAndEndsDeleted() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: try videoFile())
        let (m, player) = model(store, id: entry.id)
        await m.load()
        await m.delete()
        #expect(m.state == .deleted)
        #expect(player.calls.contains(.tearDown))
        #expect(m.playback.state == .idle)
        #expect(try await store.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: entry.id).path))
    }

    @Test func deleteOnlyRemovesThisEntry() async throws {
        let store = try await makeStore()
        let a = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let b = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let (m, _) = model(store, id: a.id)
        await m.load()
        await m.delete()
        let ids = try await store.list().compactMap { if case let .entry(e) = $0 { e.id } else { nil } }
        #expect(ids == [b.id])
    }

    @Test func failedDeleteKeepsTheDetailOpenAndFlagsIt() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let (m, _) = model(store, id: entry.id, failDelete: true)
        await m.load()
        await m.delete()
        #expect(m.state == .loaded)
        #expect(m.deleteFailed)
        #expect(m.presentation != nil)
        #expect(try await store.list().count == 1)
    }

    @Test func tearDownReleasesThePlayerAndIsRepeatable() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: try videoFile())
        let (m, player) = model(store, id: entry.id)
        await m.load()
        m.tearDown()
        m.tearDown()
        #expect(player.calls.filter { $0 == .tearDown }.count >= 1)
        #expect(m.playback.state == .idle)
    }

    // MARK: ResultsView configuration

    private func results(_ session: AnalysisSession) -> ResultsPresentation { ResultsFormatter.present(session) }

    @Test func resultsViewBottomActionDefaultsToChooseAnotherVideo() {
        let v = ResultsView(presentation: results(oneLifter()), onChooseAnother: {})
        #expect(v.bottomActionLabel == Copy.chooseAnotherVideo)
    }

    @Test func resultsViewBottomActionIsConfigurable() {
        let v = ResultsView(
            presentation: results(oneLifter()), onChooseAnother: {}, bottomActionTitle: Copy.historyDone)
        #expect(v.bottomActionLabel == "Done")
    }

    @Test func resultsViewShowsRemeasuredAndVideoNotKeptNotesOnlyWhenGiven() {
        let plain = ResultsView(presentation: results(oneLifter()), onChooseAnother: {})
        #expect(plain.remeasuredNoteText == nil)
        #expect(plain.videoNotKeptText == nil)
        let noted = ResultsView(
            presentation: results(oneLifter()), onChooseAnother: {}, remeasuredNote: Copy.remeasuredNote,
            videoNotKeptNote: Copy.videoNotKept)
        #expect(noted.remeasuredNoteText == Copy.remeasuredNote)
        #expect(noted.videoNotKeptText == Copy.videoNotKept)
    }

    @Test func historyConfigurationHasNoChangePersonButton() {
        let p = ResultsPresentation(summary: "s", banners: [], rows: [], footnotes: [], canChangePerson: false)
        let v = ResultsView(presentation: p, onChooseAnother: {}, bottomActionTitle: Copy.historyDone)
        #expect(v.showsChangePersonButton == false)
    }

    // MARK: smoke

    @Test func historyDetailViewBuildsInEveryState() async throws {
        let store = try await makeStore()
        let entry = try await store.save(oneLifter(), thumbnail: jpeg, videoSource: nil)
        let (m, _) = model(store, id: entry.id)
        func render() {
            let view = HistoryDetailView(model: m, onDone: {}, onDeleted: {})
            let renderer = ImageRenderer(content: view.frame(width: 390, height: 844))
            renderer.scale = 1
            #expect((renderer.cgImage?.width ?? 0) > 0, "HistoryDetailView rendered nothing")
        }
        render()
        await m.load()
        render()
        await m.delete()
        render()
    }
}
