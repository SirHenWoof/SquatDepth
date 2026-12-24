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

    @ObservationIgnored private let factory: Factory?

    init(factory: Factory?) {
        self.factory = factory
    }

    var isAvailable: Bool { factory != nil }

    /// The cover binding. Setting false dismisses (closes the model); setting true opens.
    var isPresented: Bool {
        get { model != nil }
        set { if newValue { open() } else { dismiss() } }
    }

    var isBusy: Bool { model?.isBusy ?? false }

    func open() {
        guard model == nil, let factory else { return }
        model = factory()
    }

    func dismiss() {
        model?.close()
        model = nil
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        model?.scenePhaseChanged(scenePhase)
    }

    static func liveFactory(
        importer: any VideoImporting, history: (any HistoryRecording)?, historySettings: any HistorySettings,
        pauseGate: PauseGate, diagnostics: DiagnosticsExport? = nil
    ) -> Factory {
        {
            let serial = SerialVideoAnalyzer(LiveVideoAnalyzer(pauseGate: pauseGate))
            return CompareModel(serial: serial, store: importer) { analyzer in
                AnalysisViewModel(
                    analyzer: analyzer, importer: importer, history: history, historySettings: historySettings,
                    pauseGate: pauseGate, diagnostics: diagnostics)
            }
        }
    }
}
