import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// T4b (docs/trimmed-playback-plan.md): HistoryDetailModel plays a saved trimmed video in sync.
//
// CONTRACT (the engineer implements; update the HistoryDetailModel doc comment)
//  * `load()` calls `playback.load(session:savedSegments: loaded.savedSegments)` (also after a failed delete).
//  * `isVideoTrimmed` == `loaded.savedSegments != nil` (false before load, after a failure and without a video).
//  * `trimmedVideoNote` == `Copy.historyVideoTrimmedNote` iff loaded and `isVideoTrimmed`; `videoNotKeptNote`
//    still only for an entry without a video.
//  * `HistoryDetailView` passes `trimmedVideoNote: model.trimmedVideoNote` and `allowsScopeSwitch: false` to
//    `ResultsView` (history never shows the scope button).
//  * Saved segments win over the re-measured windows: the map is `PlaybackTimeMap(segments:frameTimes:)`, so
//    markers outside them are dropped and `canJump(toRep:)` is false for them.

private struct Source: HistoryDetailSource {
    var store: HistoryStore
    func load(_ id: UUID) async throws -> LoadedHistoryEntry { try await store.load(id) }
    func delete(_ id: UUID) async throws { try await store.delete(id) }
}

@MainActor
@Suite("HistoryDetailModel: trimmed video", .timeLimit(.minutes(1)))
struct HistoryDetailTrimmedTests {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    private func rig() async throws -> (store: HistoryStore, source: URL, scene: TrimPlaybackScene) {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, exporter: FakeTrimmedVideoExporter())
        try await store.prepare()
        let scene = try makeTrimScene()
        return (store, scene.url, scene)
    }

    private func model(_ store: HistoryStore, id: UUID, timeline: Bool = true) -> (HistoryDetailModel, FakePlayer) {
        let player = FakePlayer()
        let playback = PlaybackModel(player: player, buildTimeline: { OverlayTimelineBuilder.build(session: $0) })
        return (HistoryDetailModel(id: id, source: Source(store: store), playback: playback), player)
    }

    private func savedVideo(_ store: HistoryStore, _ id: UUID) -> URL {
        store.directory(for: id).appendingPathComponent("video.mov")
    }

    private func saveTrimmed(
        _ r: (store: HistoryStore, source: URL, scene: TrimPlaybackScene), segments: [Range<TimeInterval>]? = nil
    ) async throws -> HistoryEntry {
        try await r.store.save(
            r.scene.session, thumbnail: jpeg,
            video: .trimmed(r.source, segments: segments ?? r.scene.map.segments.map(\.sourceRange)))
    }

    // MARK: Wiring

    @Test func passesTheSavedSegmentsToPlaybackAndPlaysTheFileDirectly() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        let entry = try await saveTrimmed(r)
        let (m, player) = model(r.store, id: entry.id)
        await m.load()
        #expect(m.state == .loaded)
        #expect(m.isVideoTrimmed)
        #expect(player.loads.map { $0.resolvingSymlinksInPath() } == [savedVideo(r.store, entry.id).resolvingSymlinksInPath()],
                "the saved file is played as a plain file; got \(player.calls)")
        #expect(player.segmentLoads.isEmpty, "no composition: the file already holds only the segments")
        #expect(!m.playback.canShowFullVideo)
        #expect(m.videoNotKeptNote == nil)
        #expect(m.trimmedVideoNote == Copy.historyVideoTrimmedNote)
    }

    @Test func isVideoTrimmedIsFalseBeforeLoadAndForOtherEntries() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        let (idle, _) = model(r.store, id: UUID())
        #expect(!idle.isVideoTrimmed && idle.trimmedVideoNote == nil)

        let missing = model(r.store, id: UUID()).0
        await missing.load()
        #expect(missing.state == .failed)
        #expect(!missing.isVideoTrimmed && missing.trimmedVideoNote == nil)

        let noVideo = try await r.store.save(r.scene.session, thumbnail: jpeg, video: nil)
        let (m, player) = model(r.store, id: noVideo.id)
        await m.load()
        #expect(!m.isVideoTrimmed)
        #expect(m.trimmedVideoNote == nil, "no video: only 'Video not kept'")
        #expect(m.videoNotKeptNote == Copy.videoNotKept)
        #expect(player.loads.isEmpty && player.segmentLoads.isEmpty)
    }

    @Test func aFailedExportIsVideoNotKeptNotTrimmed() async throws {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let exporter = FakeTrimmedVideoExporter()
        exporter.fail()
        let store = HistoryStore(root: root, exporter: exporter)
        try await store.prepare()
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let entry = try await store.save(scene.session, thumbnail: jpeg, video: .trimmed(scene.url, segments: scene.map.segments.map(\.sourceRange)))
        let (m, _) = model(store, id: entry.id)
        await m.load()
        #expect(!m.isVideoTrimmed)
        #expect(m.trimmedVideoNote == nil)
        #expect(m.videoNotKeptNote == Copy.videoNotKept)
    }

    // MARK: In sync

    @Test func aSavedTrimmedVideoPlaysInSyncWithTheLiveView() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        let scene = r.scene
        let entry = try await saveTrimmed(r)
        let (m, _) = model(r.store, id: entry.id)
        await m.load()
        let ok = await waitForPlayback(m.playback, "ready") { $0.isReady }
        try #require(ok, "setup: history playback ready")
        let history = try #require(m.playback.state.timeline)

        // The live view of the same session.
        let (live, _, _) = scene.makeModel()
        try await scene.loadReady(live)

        #expect(!m.playback.canShowFullVideo)
        #expect(m.playback.scope == .trimmed)
        let duration = try #require(m.playback.duration)
        #expect(abs(duration - scene.map.displayDuration) < 1e-6, "display timeline = the stored segments, got \(duration)")

        // Same display time -> same overlay frame, across the join and inside both windows.
        let join = scene.map.segments[1].displayStart
        let times = [0.3, 2.0, join - 1e-3, join, join + 2.0, scene.map.displayDuration - 0.2]
        for d in times {
            m.playback.seek(toPlayerTime: d)
            live.seek(toPlayerTime: d)
            let h = try #require(m.playback.overlayTime())
            let l = try #require(live.overlayTime())
            #expect(abs(h - l) < 1e-6, "display \(d): history overlay time \(h) vs live \(l)")
            let hf = try #require(history.frame(atPlayerTime: h), "display \(d)")
            let lf = try #require(live.state.timeline?.frame(atPlayerTime: l))
            #expect(abs(hf.time - lf.time) < 1e-6, "display \(d): the same frame")
            #expect(!hf.isTrimmed, "display \(d): never an empty trimmed frame inside the saved video")
        }
    }

    @Test func markersAreOnTheDisplayTimelineLikeLive() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        let entry = try await saveTrimmed(r)
        let (m, _) = model(r.store, id: entry.id)
        await m.load()
        await waitForPlayback(m.playback, "ready") { $0.isReady }
        let (live, _, _) = r.scene.makeModel()
        try await r.scene.loadReady(live)
        let h = m.playback.displayMarkers, l = live.displayMarkers
        try #require(h.count == 2 && l.count == 2, "setup")
        for (a, b) in zip(h, l) {
            #expect(a.repNumber == b.repNumber)
            #expect(abs(a.bottomTime - b.bottomTime) < 1e-6, "rep \(a.repNumber): \(a.bottomTime) vs \(b.bottomTime)")
        }
        #expect(m.playback.canJump(toRep: 1) && m.playback.canJump(toRep: 2))
    }

    // MARK: Drift

    @Test func storedSegmentsWinWhenTheRemeasuredWindowsDiffer() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        let scene = r.scene
        try #require(scene.map.segments.count == 2, "setup: the re-measured windows give two segments")
        // The stored video holds only window 1 (as if an older pipeline had found a single set).
        let stored = [scene.map.segments[0].sourceRange]
        let entry = try await saveTrimmed(r, segments: stored)
        let (m, player) = model(r.store, id: entry.id)
        await m.load()
        let ok = await waitForPlayback(m.playback, "ready") { $0.isReady }
        try #require(ok)
        #expect(m.isVideoTrimmed)
        #expect(player.segmentLoads.isEmpty, "the file is played as is")
        let duration = try #require(m.playback.duration)
        #expect(abs(duration - scene.map.segments[0].duration) < 1e-6, "the stored segments define the timeline; got \(duration)")
        #expect(m.playback.displayMarkers.map(\.repNumber) == [1], "rep 2 lies outside the saved video: dropped")
        #expect(m.playback.canJump(toRep: 1))
        #expect(!m.playback.canJump(toRep: 2))
        let before = player.calls.count
        m.playback.jump(toRep: 2)
        #expect(player.calls.count == before, "no player call for a dropped marker")
        // And nothing desyncs: the overlay time at the end of the file is still inside window 1.
        m.playback.seek(toPlayerTime: duration - 1e-3)
        let o = try #require(m.playback.overlayTime())
        #expect(o <= scene.map.segments[0].sourceEnd + 1e-6)
    }

    // MARK: Old entries

    @Test func anOldEntryBehavesAsToday() async throws {
        let r = try await rig()
        defer { removeVideoFile(r.source) }
        // Pre-T4 save: the whole clip, no `trimmedVideo`.
        let entry = try await r.store.save(r.scene.session, thumbnail: jpeg, video: .full(r.source))
        #expect(entry.trimmedVideo == nil)
        let (m, player) = model(r.store, id: entry.id)
        await m.load()
        let ok = await waitForPlayback(m.playback, "ready") { $0.isReady }
        try #require(ok)
        #expect(m.state == .loaded)
        #expect(!m.isVideoTrimmed)
        #expect(m.trimmedVideoNote == nil, "no trimmed note for a full clone")
        #expect(m.videoNotKeptNote == nil)

        // Exactly what `load(session:)` does for the same loaded session.
        let loaded = try await r.store.load(entry.id)
        let reference = FakePlayer()
        let refModel = PlaybackModel(player: reference, buildTimeline: { OverlayTimelineBuilder.build(session: $0) })
        refModel.load(session: loaded.session)
        await waitForPlayback(refModel, "ready") { $0.isReady }
        #expect(player.calls == reference.calls, "history old entry == load(session:); got \(player.calls) vs \(reference.calls)")
        #expect(m.playback.displayMarkers == refModel.displayMarkers)
    }
}

@MainActor
@Suite("HistoryDetailView: trimmed video note")
struct HistoryDetailViewTrimmedTests {
    @Test func theViewPassesTheNoteAndNeverAllowsTheScopeButton() throws {
        let text = try String(contentsOf: CopyLintTests.sources.appendingPathComponent("Views/HistoryDetailView.swift"), encoding: .utf8)
        #expect(text.contains("trimmedVideoNote: model.trimmedVideoNote"), "the history note is shown")
        #expect(text.contains("allowsScopeSwitch: false"), "history never shows the scope button")
    }

    @Test func resultsViewShowsTheNoteOnlyWhenGiven() {
        let p = ResultsFormatter.present(
            analysis: AnalysisResult(reps: [Fixtures.rep()], warnings: [], sideUsed: .left), selection: Fixtures.selection(.chosen))
        #expect(ResultsView(presentation: p, onChooseAnother: {}).trimmedVideoNoteText == nil)
        #expect(ResultsView(presentation: p, onChooseAnother: {}, trimmedVideoNote: Copy.historyVideoTrimmedNote).trimmedVideoNoteText
                == "Only the analyzed part of this video was saved.")
        // "Video not kept" is a separate note and stays as it is.
        #expect(ResultsView(presentation: p, onChooseAnother: {}, videoNotKeptNote: Copy.videoNotKept).videoNotKeptText == "Video not kept")
    }
}
