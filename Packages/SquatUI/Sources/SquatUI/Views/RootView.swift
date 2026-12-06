import SwiftUI

extension Phase {
    /// True while the app is copying or analysing (the shell keeps the screen awake meanwhile).
    var isBusy: Bool {
        switch self {
        case .importing, .processing: true
        case .idle, .results, .failed, .cancelled: false
        case .choosingPerson: false
        }
    }
}

/// Owns the view model and switches screens on its phase.
public struct RootView: View {
    @State private var model: AnalysisViewModel
    private let store: any VideoStore
    @Binding private var isBusy: Bool
    @State private var didSweep = false
    /// Photos picks arrive as a staged copy in the workspace; it is discarded once the model has copied it.
    @State private var stagedClip: URL?
    /// True while ImportView exports a Photos pick; counts as busy alongside the phase.
    @State private var isLoadingPhoto = false
    /// Loads the person picker's still frames (P9).
    let frameImages: any FrameImageProviding

    /// Production wiring: live analyzer and file-system importer.
    /// - Parameter isBusy: Mirrors "importing or processing" so the app shell can keep the screen awake.
    public init(isBusy: Binding<Bool> = .constant(false)) {
        let importer = VideoImporter()
        self.init(
            viewModel: AnalysisViewModel(analyzer: LiveVideoAnalyzer(), importer: importer),
            store: importer, isBusy: isBusy, frameImages: LiveFrameImageProvider())
    }

    /// Injection seam for tests and previews.
    init(
        viewModel: AnalysisViewModel, store: any VideoStore, isBusy: Binding<Bool> = .constant(false),
        frameImages: any FrameImageProviding = LiveFrameImageProvider()
    ) {
        self.frameImages = frameImages
        _model = State(initialValue: viewModel)
        self.store = store
        _isBusy = isBusy
    }

    public var body: some View {
        screen
            .task {
                guard !didSweep else { return }
                didSweep = true
                store.sweepStaleImports()
            }
            .onChange(of: model.phase) { _, phase in
                updateBusy(phase: phase)
                if phase != .importing, let staged = stagedClip {
                    stagedClip = nil
                    store.discard(staged)
                }
            }
    }

    /// P9: the picker shown in `.choosingPerson` (nil in every other phase). Contract: PersonPickerViewTests.
    var personPicker: PersonPickerView? {
        guard case .choosingPerson(let session, let returnTo) = model.phase else { return nil }
        return PersonPickerView(
            presentation: PersonPickerPresentation(session: session, returnsToResults: returnTo != nil),
            selection: session.selection, contentAspect: session.candidates.imageAspectRatio,
            videoURL: session.videoURL, isRechoosing: model.isRechoosing, frameImages: frameImages,
            onChoose: { model.choosePerson($0) }, onNoneOfThese: { model.dismissChoice() })
    }

    /// busy = importing/processing OR a Photos export in flight. Backgrounding mid-run is not handled.
    private func updateBusy(phase: Phase) {
        isBusy = phase.isBusy || isLoadingPhoto
    }

    @ViewBuilder private var screen: some View {
        switch model.phase {
        case .idle:
            ImportView(store: store, onPick: { url, isStaged in
                if isStaged { stagedClip = url }
                model.importVideo(from: url)
            }, onLoadingChange: { loading in
                isLoadingPhoto = loading
                updateBusy(phase: model.phase)
            })
        case .importing:
            ProcessingView(progress: nil, onCancel: model.cancel)
        case .processing(let progress):
            ProcessingView(progress: progress, onCancel: model.cancel)
        case .results(let session):
            ResultsView(
                presentation: ResultsFormatter.present(session), playback: model.playback,
                topOfKneeOffset: session.analyzerConfiguration.topOfKneeOffset,
                contentAspect: session.candidates.imageAspectRatio, onChooseAnother: model.reset,
                onChangePerson: model.canChangePerson ? { model.changePerson() } : nil)
        case .failed(let failure):
            FailureView(failure: failure, onChooseAnother: model.reset)
        case .cancelled:
            CancelledView(onChooseAnother: model.reset)
        case .choosingPerson:
            if let picker = personPicker { picker }
        }
    }
}
