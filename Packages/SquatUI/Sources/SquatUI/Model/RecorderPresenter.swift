import Foundation
import Observation
import SwiftUI

// M5 C13: owns the recorder cover (ImportView "Record a set" -> fullScreenCover with RecorderView).
// Contract pinned by Tests/SquatUITests/RecorderWiringTests.swift. Summary:
//
// - `factory` builds one `RecorderSetup` (a RecordingModel + its camera preview) per presentation. nil factory (macOS,
//   or no camera wiring) -> `isAvailable == false` and `open()` does nothing.
// - `open()`: builds the setup once (a second `open()` while presented builds nothing). `isPresented` is true while a
//   setup exists. The model is NOT prepared here (RecorderView does it when it appears).
// - The factory receives an `onRecorded` closure. When the model hands a clip over: the cover is dismissed first
//   (`dismiss()`: `model.close()`, setup nil; the model never discards a clip it handed over), then the presenter's
//   own `onRecorded(url)` runs exactly once (RootView: the staged `onPick(url, true)` path).
// - `dismiss()` (and `isPresented = false`, the cover binding): `model.close()` then setup nil. No-op when closed.
// - `isBusy`: `setup?.model.isBusy ?? false` (false whenever the cover is closed).
// - `scenePhaseChanged(_:)`: forwarded to `setup?.model.scenePhaseChanged` while presented; ignored otherwise.

/// What the cover shows: one RecordingModel and the preview for its camera.
@MainActor
struct RecorderSetup {
    let model: RecordingModel
    let preview: CameraPreview

    init(model: RecordingModel, preview: CameraPreview = CameraPreview()) {
        self.model = model
        self.preview = preview
    }
}

@MainActor @Observable
final class RecorderPresenter {
    /// Builds a recorder whose model calls `onRecorded` with each handed-over clip.
    typealias Factory = @MainActor (_ onRecorded: @escaping @MainActor (URL) -> Void) -> RecorderSetup

    private(set) var setup: RecorderSetup?

    @ObservationIgnored private let factory: Factory?
    @ObservationIgnored private let onRecorded: @MainActor (URL) -> Void

    init(factory: Factory?, onRecorded: @escaping @MainActor (URL) -> Void) {
        self.factory = factory
        self.onRecorded = onRecorded
    }

    var isAvailable: Bool { factory != nil }

    /// The cover binding. Setting false dismisses (closes the model); setting true opens.
    var isPresented: Bool {
        get { setup != nil }
        set { if newValue { open() } else { dismiss() } }
    }

    var isBusy: Bool { setup?.model.isBusy ?? false }

    func open() {
        guard setup == nil, let factory else { return }
        // The model calls this with each handed-over clip: dismiss first, then hand it over once.
        setup = factory { [weak self] url in
            self?.handOver(url)
        }
    }

    func dismiss() {
        guard let current = setup else { return }
        current.model.close()
        setup = nil
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        setup?.model.scenePhaseChanged(scenePhase)
    }

    /// The model hands each clip over once (`RecordingModel` guarantees it); the model never discards a handed-over
    /// clip, so closing it here is safe.
    private func handOver(_ url: URL) {
        dismiss()
        onRecorded(url)
    }
}
