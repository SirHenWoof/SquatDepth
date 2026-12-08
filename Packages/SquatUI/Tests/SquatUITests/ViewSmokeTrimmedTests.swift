import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// T5 smoke: trimmed, full and history states render (construction, body, ImageRenderer; no pixel assertions).

extension ViewSmokeTests {
    @Test func playbackControlsRenderWithTheScopeButtonInEveryState() {
        for scope in [PlaybackModel.Scope.trimmed, .full] {
            for canSeek in [true, false] {
                for step in [true, false] {
                    smoke(PlaybackControls(
                        isPlaying: false, currentTime: 3, duration: 20, canStepFrames: step, isOverlayAvailable: step,
                        isOverlayEnabled: true, canSeek: canSeek, scope: scope, canShowFullVideo: true),
                          "scope \(scope) canSeek \(canSeek) step \(step)")
                }
            }
        }
    }

    @Test func playbackControlsWithTheScopeButtonRenderAtTheLargestDynamicType() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            smoke(DynamicTypeHost(size: size), "\(size)")
        }
    }

    @Test func playbackSectionRendersTheTrimmedAndFullScopes() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "trimmed")
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 9.0 / 16.0, allowsScopeSwitch: false), "trimmed, no scope switch")
        model.setScope(.full)
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "full")
        model.play()
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0.1, contentAspect: 16.0 / 9.0), "full, playing")
        model.setScope(.trimmed)
        smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "back to trimmed")
    }

    @Test func resultsViewRendersTrimmedAndHistoryStates() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let p = ResultsFormatter.present(scene.session)
        smoke(ResultsView(presentation: p, playback: model, onChooseAnother: {}), "live trimmed")
        smoke(ResultsView(presentation: p, playback: model, onChooseAnother: {}, trimmedVideoNote: Copy.historyVideoTrimmedNote,
                          allowsScopeSwitch: false), "history trimmed")
        smoke(ResultsView(presentation: p, onChooseAnother: {}, videoNotKeptNote: Copy.videoNotKept, allowsScopeSwitch: false),
              "history, video not kept")

        let (saved, _, _) = scene.makeModel()
        try await scene.loadReady(saved, savedSegments: [scene.map.segments[0].sourceRange])
        smoke(ResultsView(presentation: p, playback: saved, onChooseAnother: {}, trimmedVideoNote: Copy.historyVideoTrimmedNote,
                          allowsScopeSwitch: false), "history, a rep outside the saved video")
    }

    @Test func repRowViewRendersEnabledAndDisabled() {
        for (_, p) in presentations {
            for row in p.rows {
                smoke(RepRowView(row: row, onShowInVideo: {}, isShowInVideoEnabled: false), "disabled")
                smoke(RepRowView(row: row, onShowInVideo: {}, isShowInVideoEnabled: true), "enabled")
            }
        }
    }

    @Test func historyDetailViewRendersALoadedTrimmedEntry() async throws {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History", isDirectory: true)
        let store = HistoryStore(root: root, exporter: FakeTrimmedVideoExporter())
        try await store.prepare()
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let entry = try await store.save(
            scene.session, thumbnail: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            video: .trimmed(scene.url, segments: scene.map.segments.map(\.sourceRange)))
        let playback = PlaybackModel(player: FakePlayer(), buildTimeline: { OverlayTimelineBuilder.build(session: $0) })
        let model = HistoryDetailModel(id: entry.id, source: store, playback: playback)
        smoke(HistoryDetailView(model: model, onDone: {}, onDeleted: {}), "before load")
        await model.load()
        await waitForPlayback(playback, "ready") { $0.isReady }
        smoke(HistoryDetailView(model: model, onDone: {}, onDeleted: {}), "loaded, trimmed")
        model.tearDown()
    }
}

/// `smoke` evaluates `body` directly, which a modified view does not allow: host the environment override.
private struct DynamicTypeHost: View {
    let size: DynamicTypeSize
    var body: some View {
        PlaybackControls(
            isPlaying: true, currentTime: 3, duration: 20, canStepFrames: true, isOverlayAvailable: true,
            isOverlayEnabled: true, scope: .full, canShowFullVideo: true)
            .environment(\.dynamicTypeSize, size)
    }
}
