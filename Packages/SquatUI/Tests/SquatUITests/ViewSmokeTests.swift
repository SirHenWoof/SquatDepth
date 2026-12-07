import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

/// Smoke tests: every view is constructed and its `body` evaluated, then rendered with `ImageRenderer`
/// (no window, simulator, Vision or real files). No pixel assertions. What is verified: construction and
/// body evaluation do not trap for the representative inputs, and the renderer produces a non-nil,
/// non-empty image for every view/case.
/// What is NOT verified: layout, Dynamic Type, VoiceOver behaviour, `.task`/`.onChange`/`.onAppear`
/// side effects (no live view graph), PhotosPicker/fileImporter presentation.
@MainActor
@Suite("View smoke")
struct ViewSmokeTests {
    /// Evaluates `body`, renders with `ImageRenderer`, and asserts a non-nil, non-empty `cgImage`
    /// (pixels are not inspected). No view is skipped.
    func smoke<V: View>(_ view: V, _ label: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
        _ = view.body
        let renderer = ImageRenderer(content: view.frame(width: 390, height: 844))
        renderer.scale = 1
        let image = renderer.cgImage
        #expect(image != nil, "\(V.self) \(label) failed to render", sourceLocation: sourceLocation)
        #expect((image?.width ?? 0) > 0 && (image?.height ?? 0) > 0,
                "\(V.self) \(label) rendered an empty image", sourceLocation: sourceLocation)
    }

    func results(
        reps: [RepResult], warnings: [AnalysisWarning] = [], status: SubjectSelection.Status = .chosen
    ) -> ResultsPresentation {
        ResultsFormatter.present(
            analysis: AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left),
            selection: Fixtures.selection(status))
    }

    // MARK: Presentations

    var presentations: [(String, ResultsPresentation)] {
        let longReps = (0..<30).map { i in
            Fixtures.rep([.pass, .fail, .uncertain][i % 3], angle: i % 4 == 0 ? nil : 80 + Double(i), bottom: Double(i) * 2.5)
        }
        return [
            ("no reps", results(reps: [])),
            ("no reps with low confidence", results(reps: [], warnings: [.lowOverallConfidence])),
            ("no reps with warnings", results(reps: [], warnings: [.lowOverallConfidence, .insufficientData])),
            ("front view with reps", results(reps: [Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain, angle: nil)], warnings: [.frontViewSuspected])),
            ("ambiguous", results(reps: [], warnings: [.insufficientData], status: .ambiguous)),
            ("no subject", results(reps: [], warnings: [.insufficientData], status: .none)),
            ("untrackable", results(reps: [], warnings: [.insufficientData], status: .chosen)),
            ("low overall confidence with reps", results(reps: [Fixtures.rep(.uncertain, confidence: 0.2)], warnings: [.lowOverallConfidence])),
            ("30 reps", results(reps: longReps)),
            ("very long times", results(reps: [Fixtures.rep(bottom: 3725.3, duration: 3600.04)])),
            ("nil angles", results(reps: [Fixtures.rep(.uncertain, angle: nil), Fixtures.rep(.uncertain, angle: nil, confidence: 0.1)])),
            ("everything at once", results(reps: longReps, warnings: [.frontViewSuspected, .lowOverallConfidence, .insufficientData], status: .ambiguous)),
        ]
    }

    @Test func fixturePresentationsAreWhatTheyClaim() {
        let map = Dictionary(uniqueKeysWithValues: presentations)
        #expect(map["30 reps"]?.rows.count == 30)
        #expect(map["very long times"]?.rows.first?.bottomTimeText == "Bottom at 62:05.3")
        #expect(map["nil angles"]?.rows.allSatisfy { $0.angleText == "Knee angle: n/a" } == true)
        #expect(map["front view with reps"]?.rows.allSatisfy { $0.showsVerdictBadge && $0.viewCaveat != nil } == true)
        #expect(map["ambiguous"]?.banners.first?.kind == .ambiguousSubject)
        #expect(map["untrackable"]?.banners.first?.kind == .untrackable)
    }

    // MARK: Views

    @Test func resultsViewBuildsForEveryPresentation() {
        for (_, p) in presentations { smoke(ResultsView(presentation: p, onChooseAnother: {})) }
    }

    @Test func repRowViewBuildsForEveryRow() {
        for (_, p) in presentations {
            for row in p.rows { smoke(RepRowView(row: row)) }
        }
    }

    @Test func processingViewBuildsForNilPartialAndComplete() {
        for progress in [nil, 0.0, 0.4, 1.0, 1.5, -1] as [Double?] {
            smoke(ProcessingView(progress: progress, onCancel: {}))
        }
    }

    @Test func failureViewBuildsForEveryFailure() {
        for failure in AnalysisFailure.allCases { smoke(FailureView(failure: failure, onChooseAnother: {})) }
    }

    @Test func cancelledViewBuilds() { smoke(CancelledView(onAnalyzeAgain: {}, onChooseAnother: {})) }

    @Test func cancelledAndInterruptedViewsBuildWithoutAnalyzeAgain() {
        smoke(CancelledView(onAnalyzeAgain: nil, onChooseAnother: {}), "no copy")
        smoke(InterruptedView(onAnalyzeAgain: nil, onChooseAnother: {}), "no copy")
        smoke(InterruptedView(onAnalyzeAgain: {}, onChooseAnother: {}), "with copy")
    }

    @Test func importViewBuilds() { smoke(ImportView(store: FakeImporter(), onPick: { _, _ in })) }

    @Test func rootViewBuildsForEveryPhaseItCanReachWithoutTouchingTheSystem() async {
        let importer = FakeImporter()
        let model = AnalysisViewModel(analyzer: FakeAnalyzer(), importer: importer)
        smoke(RootView(viewModel: model, store: importer))  // .idle
        model.importVideo(from: URL(fileURLWithPath: "/fake/source.mov"))
        smoke(RootView(viewModel: model, store: importer))  // .importing / .processing
        model.cancel()
        smoke(RootView(viewModel: model, store: importer))  // .cancelled
        model.reset()
        smoke(RootView(viewModel: model, store: importer))  // .idle again
        #expect(model.phase == .idle)
    }
}

// MARK: - Milestone 4 playback views (T11 -> T12). Smoke only: construction, body and ImageRenderer.

extension ViewSmokeTests {
    @Test func overlayCanvasRendersForEveryScenarioAndLayout() {
        for (name, frame, p) in PlaybackScenarios.canvasCases {
            for layout in CanvasLayout.all {
                smoke(OverlayCanvas(frame: frame, presentation: p, videoRect: layout.videoRect), "\(name), \(layout.name)")
            }
        }
    }

    @Test func repTimelineStripRendersForEveryScenario() {
        let cases: [(String, OverlayPresentation, TimeInterval)] = [
            ("normal", PlaybackScenarios.presentation(), 10),
            ("front view", PlaybackScenarios.presentation(frontView: true), 10),
            ("no markers (ambiguous / unavailable)", PlaybackScenarios.presentation(markerCount: 0), 10),
            ("30 markers", PlaybackScenarios.presentation(markerCount: 30), 80),
            ("very long clip", PlaybackScenarios.presentation(markerCount: 30), 3725),
            ("zero duration", PlaybackScenarios.presentation(), 0),
            ("NaN duration", PlaybackScenarios.presentation(), .nan),
            ("markers past the end", PlaybackScenarios.presentation(markerCount: 30), 5),
        ]
        for (name, p, d) in cases { smoke(RepTimelineStrip(markers: p.markers, duration: d), name) }
    }

    @Test func playbackControlsRenderForEveryState() {
        for playing in [false, true] {
            for (step, overlay, enabled) in [(true, true, true), (true, true, false), (false, false, false)] {
                for (time, duration) in [(0.0, 10.0), (3725.3, 3725.3), (0, 0), (.nan, .nan), (5, 2)] {
                    smoke(PlaybackControls(isPlaying: playing, currentTime: time, duration: duration, canStepFrames: step,
                                           isOverlayAvailable: overlay, isOverlayEnabled: enabled),
                          "playing \(playing) step \(step) overlay \(overlay)/\(enabled) t \(time)/\(duration)")
                }
            }
        }
    }

    @Test func playerSurfaceRendersWithoutAPlayer() {
        smoke(PlayerSurface(player: nil))
        smoke(PlayerSurface(player: nil, onVideoRectChange: { _ in }))
    }

    @Test func playbackSectionRendersForEveryState() async throws {
        for aspect in [16.0 / 9.0, 9.0 / 16.0, 0, .nan] {
            smoke(PlaybackSection(playback: try await PlaybackRig.model(.idle), topOfKneeOffset: 0, contentAspect: aspect), "idle \(aspect)")
        }
        smoke(PlaybackSection(playback: try await PlaybackRig.model(.unavailable), topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "unavailable")
        for kind in PlaybackRig.Kind.allCases {
            let (model, file) = try await PlaybackRig.ready(kind)
            defer { removeVideoFile(file) }
            for aspect in [16.0 / 9.0, 9.0 / 16.0] {
                smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: aspect), "\(kind) \(aspect)")
            }
            model.play()
            smoke(PlaybackSection(playback: model, topOfKneeOffset: 0.1, contentAspect: 16.0 / 9.0), "\(kind) playing")
            model.toggleOverlay()
            smoke(PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0), "\(kind) overlay toggled")
        }
    }

    @Test func repRowViewRendersWithAndWithoutShowInVideo() {
        for (_, p) in presentations {
            for row in p.rows {
                smoke(RepRowView(row: row, onShowInVideo: {}))
                smoke(RepRowView(row: row, onShowInVideo: nil))
            }
        }
    }

    @Test func rootViewRendersResultsWithPlayback() async throws {
        let importer = FakeImporter()
        let analyzer = FakeAnalyzer()
        let probe = BuildProbe(.ready(PlaybackScenarios.timeline()))
        let model = AnalysisViewModel(analyzer: analyzer, importer: importer,
                                      playback: PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure))
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.importVideo(from: URL(fileURLWithPath: "/fake/source.mov"))
        await analyzer.waitForCalls(1)
        analyzer.complete(Fixtures.session(url: file))
        await waitForPhase(model, "results") { $0.session != nil }
        smoke(RootView(viewModel: model, store: importer), "results, loading")
        await waitForPlayback(model.playback, "ready") { $0.isReady }
        smoke(RootView(viewModel: model, store: importer), "results, ready")
        model.reset()
        smoke(RootView(viewModel: model, store: importer), "idle after reset")
    }
}

// MARK: - Milestone 5 (P5, P9): RootView while choosing a person renders `PersonPickerView` (fake frame provider).
// Routing and the removed auto-dismiss placeholder are pinned in PersonPickerViewTests (RootViewPersonPickerTests).

extension ViewSmokeTests {
    @Test func rootViewRendersWhileChoosingAPerson() async throws {
        let importer = FakeImporter()
        let analyzer = FakeAnalyzer()
        let model = AnalysisViewModel(analyzer: analyzer, importer: importer,
                                      playback: PlaybackModel(player: FakePlayer(), buildTimeline: { _ in .mismatch }))
        let amb = PersonScenes.session(PersonScenes.ambiguousCandidates, url: importer.copyURL(1))
        try #require(amb.selection.status == .ambiguous && amb.selection.pickableTracks().count >= 2, "setup")
        model.importVideo(from: URL(fileURLWithPath: "/fake/source.mov"))
        await analyzer.waitForCalls(1)
        analyzer.complete(amb)
        let ok = await waitForPhase(model, "person picker") { $0.isChoosingPerson || $0.session != nil }
        try #require(ok && model.phase.isChoosingPerson, "setup: an ambiguous run opens the picker")
        smoke(RootView(viewModel: model, store: importer, frameImages: FakeFrameImageProvider()),
              "choosing a person (from an ambiguous run)")
        await model.waitForInFlightWork()
        model.reset()
        smoke(RootView(viewModel: model, store: importer), "idle after reset from the picker")
    }
}
