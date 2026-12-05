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
        #expect(map["front view with reps"]?.rows.allSatisfy { !$0.showsVerdictBadge } == true)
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

    @Test func cancelledViewBuilds() { smoke(CancelledView(onChooseAnother: {})) }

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
