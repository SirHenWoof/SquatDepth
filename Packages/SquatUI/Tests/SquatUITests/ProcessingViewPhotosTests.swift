import Foundation
import SwiftUI
import Testing
@testable import SquatUI

/// T1.3: ProcessingView shows a percent while a Photos export's progress is known, and the analysis stage is
/// unchanged. ImportView wiring (PhotosPicker -> PhotoLoadModel) is source-checked: the picker cannot run in a test.
@MainActor
@Suite("ProcessingView Photos export")
struct ProcessingViewPhotosTests {
    @Test func photosExportUnknownProgressIsIndeterminatePreparing() {
        #expect(ProcessingView.display(progress: nil, stage: .photosExport) == .indeterminate(message: Copy.preparingVideo))
        #expect(ProcessingView.display(progress: .nan, stage: .photosExport) == .indeterminate(message: Copy.preparingVideo))
    }

    @Test func photosExportKnownProgressShowsPercent() {
        let d = ProcessingView.display(progress: 0.42, stage: .photosExport)
        #expect(d == .determinate(
            fraction: 0.42, percentText: ProcessingView.percentText(0.42),
            accessibilityLabel: Copy.photosDownloadProgressLabel, caption: Copy.gettingVideoFromPhotos))
        #expect(ProcessingView.percentText(0.42).contains("42"))
    }

    @Test func photosExportAtCompletionStillShowsPercentNotAnalyzing() {
        guard case .determinate(let f, let text, _, _) = ProcessingView.display(progress: 1, stage: .photosExport) else {
            Issue.record("expected a determinate display at 100%"); return
        }
        #expect(f == 1)
        #expect(text.contains("100"))
    }

    @Test func photosExportClampsOutOfRange() {
        guard case .determinate(let hi, _, _, _) = ProcessingView.display(progress: 1.5, stage: .photosExport),
              case .determinate(let lo, _, _, _) = ProcessingView.display(progress: -0.2, stage: .photosExport)
        else { Issue.record("expected determinate"); return }
        #expect(hi == 1)
        #expect(lo == 0)
    }

    @Test func analysisStageUnchanged() {
        #expect(ProcessingView.display(progress: nil, stage: .analysis) == .indeterminate(message: Copy.preparingVideo))
        #expect(ProcessingView.display(progress: 1, stage: .analysis) == .indeterminate(message: Copy.analyzing))
        #expect(ProcessingView.display(progress: 0.5, stage: .analysis) == .determinate(
            fraction: 0.5, percentText: ProcessingView.percentText(0.5),
            accessibilityLabel: Copy.progressLabel, caption: nil))
        #expect(ProcessingView(progress: 0.5, onCancel: {}).stage == .analysis, "analysis is the default stage")
    }

    @Test func cancelHintMatchesStage() {
        #expect(ProcessingView.cancelHint(for: .analysis) == Copy.cancelHint)
        #expect(ProcessingView.cancelHint(for: .photosExport) == Copy.cancelPhotosExportHint)
        #expect(Copy.cancelPhotosExportHint != Copy.cancelHint)
    }

    @Test func photosExportCopyIsPresent() {
        for s in [Copy.gettingVideoFromPhotos, Copy.photosDownloadProgressLabel, Copy.cancelPhotosExportHint] {
            #expect(!s.isEmpty)
        }
    }

    @Test func photosExportViewBuilds() {
        for progress in [nil, 0.0, 0.4, 1.0, 1.5, -1] as [Double?] {
            let view = ProcessingView(progress: progress, stage: .photosExport, onCancel: {})
            _ = view.body
            let image = ImageRenderer(content: view.frame(width: 390, height: 844)).cgImage
            #expect(image != nil)
        }
    }

    /// Source check: ImportView drives Photos through PhotoLoadModel (real Progress + cancel), shows its fraction
    /// in the Photos stage, cancels it on disappear, and no longer uses the async `loadTransferable(type:)` Task.
    @Test func importViewUsesPhotoLoadModel() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appendingPathComponent("Sources/SquatUI/Views/ImportView.swift"), encoding: .utf8)
        #expect(src.contains("photoLoad.start(PhotosPickerLoader(item:"))
        #expect(src.contains("ProcessingView(progress: photoLoad.fraction, stage: .photosExport, onCancel: photoLoad.cancel)"))
        #expect(src.contains("photoLoad.cancel()"), "leaving the screen stops the export")
        #expect(!src.contains("try await item.loadTransferable"), "the async API has no Progress to cancel")
        let model = try String(contentsOf: root.appendingPathComponent("Sources/SquatUI/Model/PhotoLoadModel.swift"), encoding: .utf8)
        #expect(model.contains("item.loadTransferable(type: VideoFileTransferable.self) {"), "uses the Progress-returning API")
    }
}
