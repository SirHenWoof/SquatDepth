import Foundation
import Observation
import SquatPipeline
import SwiftUI

/// Owns the compare cover, modelled on `RecorderPresenter`. Contract: Tests/SquatUITests/CompareModelTests.swift.
///
/// - `factory` builds one `CompareModel` per presentation; nil -> not available and `open()` does nothing.
/// - `dismiss()` (and `isPresented = false`): `model.close()`, then nil.
/// - `liveFactory`: each open builds one `SerialVideoAnalyzer(LiveVideoAnalyzer(pauseGate:))` shared by both sides.
@MainActor @Observable
final class ComparePresenter {
    typealias Factory = @MainActor () -> CompareModel

    private(set) var model: CompareModel?

    init(factory: Factory?) {
        // Stub (task E4).
    }

    var isAvailable: Bool { false }
    var isPresented: Bool {
        get { false }
        set {}
    }
    var isBusy: Bool { false }

    func open() {}
    func dismiss() {}
    func scenePhaseChanged(_ scenePhase: ScenePhase) {}

    static func liveFactory(
        importer: any VideoImporting, history: (any HistoryRecording)?, historySettings: any HistorySettings,
        pauseGate: PauseGate, diagnostics: DiagnosticsExport? = nil
    ) -> Factory {
        // Stub (task E4): no shared queue, pause gate or history yet.
        {
            CompareModel(serial: SerialVideoAnalyzer(LiveVideoAnalyzer()), store: importer) {
                AnalysisViewModel(analyzer: $0, importer: importer)
            }
        }
    }
}
