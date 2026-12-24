import SquatPipeline
import SwiftUI

extension Phase {
    /// True while the app is copying or analysing (the shell keeps the screen awake meanwhile).
    var isBusy: Bool {
        switch self {
        case .importing, .processing: true
        case .idle, .results, .failed, .cancelled, .interrupted: false
        case .choosingPerson: false
        }
    }
}

/// Remembers a staged copy (a Photos pick or an in-app recording) until the model has copied it, then discards it
/// exactly once. A reference, so the URL survives between `.onChange` calls (and is testable without a view).
@MainActor
final class StagedImportTracker {
    private let model: AnalysisViewModel
    private let store: any VideoStore
    private(set) var stagedClip: URL?

    init(model: AnalysisViewModel, store: any VideoStore) {
        self.model = model
        self.store = store
    }

    /// Remembers a staged copy, then imports it.
    func handlePick(_ url: URL, isStaged: Bool) {
        if isStaged { stagedClip = url }
        model.importVideo(from: url)
    }

    /// Discards the staged copy once the phase is no longer `.importing` (the model's own copy exists by then).
    func phaseDidChange(_ phase: Phase) {
        guard phase != .importing, let staged = stagedClip else { return }
        stagedClip = nil
        store.discard(staged)
    }
}

/// Owns the view model and switches screens on its phase.
public struct RootView: View {
    @State private var model: AnalysisViewModel
    private let store: any VideoStore
    @Binding private var isBusy: Bool
    @State private var didSweep = false
    /// Photos picks and recordings arrive as a staged copy in the workspace; discarded once the model has copied it.
    /// @State-held so a re-created RootView (the app re-renders it whenever `isBusy` changes) keeps the same one.
    @State private var staged: StagedImportTracker
    /// The recorder cover (C13). @State-held for the same reason: re-creating it would drop an open recorder.
    @State private var recorderState: RecorderPresenter
    /// True while ImportView exports a Photos pick; counts as busy alongside the phase.
    @State private var isLoadingPhoto = false
    @Environment(\.scenePhase) private var scenePhase
    /// T3.4: the history list behind ImportView's "History" entry (nil hides it). @State-held like the recorder.
    @State private var historyList: HistoryListModel?
    /// T3.6: "Keep videos in history"; the same instance the view model reads at save time.
    private let historySettings: UserDefaultsHistorySettings
    /// T4.2: the "Share diagnostics" confirmation is showing.
    @State private var isConfirmingDiagnostics = false
    /// The compare cover. @State-held for the same reason as the recorder.
    @State private var compareState: ComparePresenter
    /// Loads the person picker's still frames (P9).
    let frameImages: any FrameImageProviding

    /// Production wiring: live analyzer, file-system importer and (iOS) the live camera recorder.
    /// - Parameter isBusy: Mirrors "importing, processing, a Photos export, the recorder or a busy comparison" so the
    ///   app shell can keep the screen awake.
    public init(isBusy: Binding<Bool> = .constant(false)) {
        let importer = VideoImporter()
        #if os(iOS)
        let makeRecorder: RecorderPresenter.Factory? = Self.liveRecorderFactory(store: importer)
        #else
        let makeRecorder: RecorderPresenter.Factory? = nil
        #endif
        // D1: one gate shared by the model (closes it in the background) and the analyzer (awaits it per Vision call).
        let pauseGate = PauseGate()
        // One HistoryStore actor shared by auto-save and the history list, so their file operations serialize.
        let historyStore = (try? HistoryStore.defaultRoot()).map { HistoryStore(root: $0) }
        let settings = UserDefaultsHistorySettings()
        let recorder = historyStore.map { HistoryStoreRecorder(store: $0) }
        self.init(
            viewModel: AnalysisViewModel(
                analyzer: LiveVideoAnalyzer(pauseGate: pauseGate), importer: importer,
                history: recorder, historySettings: settings, pauseGate: pauseGate,
                diagnostics: DiagnosticsExport.live(workspaceDirectory: importer.workspaceDirectory)),
            store: importer, isBusy: isBusy, frameImages: LiveFrameImageProvider(), makeRecorder: makeRecorder,
            history: historyStore.map { HistoryListModel.live(store: $0) }, historySettings: settings,
            makeCompare: ComparePresenter.liveFactory(
                importer: importer, history: recorder, historySettings: settings, pauseGate: pauseGate))
    }

    /// Injection seam for tests and previews. `makeRecorder` builds the recorder (C13); nil hides "Record a set".
    /// `makeCompare` builds the comparison; nil hides "Compare two videos".
    init(
        viewModel: AnalysisViewModel, store: any VideoStore, isBusy: Binding<Bool> = .constant(false),
        frameImages: any FrameImageProviding = LiveFrameImageProvider(),
        makeRecorder: RecorderPresenter.Factory? = nil,
        history: HistoryListModel? = nil, historySettings: UserDefaultsHistorySettings = UserDefaultsHistorySettings(),
        makeCompare: ComparePresenter.Factory? = nil
    ) {
        _historyList = State(initialValue: history)
        self.historySettings = historySettings
        let staged = StagedImportTracker(model: viewModel, store: store)
        _staged = State(initialValue: staged)
        _recorderState = State(initialValue: RecorderPresenter(factory: makeRecorder, onRecorded: { url in
            staged.handlePick(url, isStaged: true)
        }))
        _compareState = State(initialValue: ComparePresenter(factory: makeCompare))
        self.frameImages = frameImages
        _model = State(initialValue: viewModel)
        self.store = store
        _isBusy = isBusy
    }

    #if os(iOS)
    /// The live recorder: LiveCamera (CaptureSessionController) and the system services. Device-only at run time.
    static func liveRecorderFactory(store: any VideoStore) -> RecorderPresenter.Factory {
        { onRecorded in
            let camera = LiveCamera()
            let model = RecordingModel(
                camera: camera, authorizer: SystemCameraAuthorizer(), store: store,
                storage: VolumeStorageChecker(url: Self.recordingStorageDirectory),
                backgroundTasks: BackgroundTaskLedger.uiKit(), clock: SystemRecordingClock(), onRecorded: onRecorded)
            return RecorderSetup(model: model, preview: CameraPreview(source: camera.previewSource))
        }
    }
    #endif

    // MARK: M5 C13 seams (RecorderWiringTests)

    /// The recorder cover; its `onRecorded` runs the staged `handlePick(url, isStaged: true)` path.
    var recorder: RecorderPresenter { recorderState }

    // MARK: Compare seams (CompareScreenTests)

    var compare: ComparePresenter { compareState }

    /// The `.onChange(of: scenePhase)` body.
    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        recorder.scenePhaseChanged(scenePhase)
        model.scenePhaseChanged(scenePhase)
        compare.scenePhaseChanged(scenePhase)
    }

    /// Where `VolumeStorageChecker` measures free space: an EXISTING directory on the workspace's volume (tmp), never
    /// the imports folder, which may not exist yet.
    static var recordingStorageDirectory: URL { FileManager.default.temporaryDirectory }

    /// busy = importing/processing OR a Photos export in flight OR the open recorder is busy OR the open
    /// comparison is busy.
    static func busy(phase: Phase, isLoadingPhoto: Bool, recorderBusy: Bool, compareBusy: Bool = false) -> Bool {
        phase.isBusy || isLoadingPhoto || recorderBusy || compareBusy
    }

    /// ImportView's `onPick` (and the recorder's hand-over): remembers a staged copy, then imports it.
    func handlePick(_ url: URL, isStaged: Bool) {
        staged.handlePick(url, isStaged: isStaged)
    }

    /// The `.onChange(of: model.phase)` body: updates busy and discards a staged copy once the phase leaves
    /// `.importing`.
    func phaseDidChange(_ phase: Phase) {
        updateBusy(phase: phase)
        staged.phaseDidChange(phase)
    }

    public var body: some View {
        screen
            .task {
                guard !didSweep else { return }
                didSweep = true
                store.sweepStaleImports()
            }
            .onChange(of: model.phase) { _, phase in
                phaseDidChange(phase)
            }
            .onChange(of: recorder.isBusy) { _, _ in
                updateBusy(phase: model.phase)
            }
            .onChange(of: compare.isBusy) { _, _ in
                updateBusy(phase: model.phase)
            }
            .onChange(of: scenePhase) { _, newPhase in
                scenePhaseChanged(newPhase)
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $recorderState.isPresented) {
                ZStack {
                    // `dismiss()` drops the setup before the cover animates out: keep the empty cover black
                    // (the recorder's own background) so closing does not flash white.
                    Color.black.ignoresSafeArea()
                    if let setup = recorder.setup {
                        RecorderView(model: setup.model, preview: setup.preview, onClose: { recorder.dismiss() })
                    }
                }
            }
            .fullScreenCover(isPresented: $compareState.isPresented) {
                if let comparison = compare.model {
                    CompareView(
                        model: comparison, store: store, frameImages: frameImages, onClose: { compare.dismiss() })
                }
            }
            #endif
    }

    /// P9: the picker shown in `.choosingPerson` (nil in every other phase). Contract: PersonPickerViewTests.
    var personPicker: PersonPickerView? {
        PersonPickerView(choosingIn: model, frameImages: frameImages)
    }

    /// Backgrounding mid-analysis is not handled (the recorder handles its own scene changes).
    private func updateBusy(phase: Phase) {
        isBusy = Self.busy(
            phase: phase, isLoadingPhoto: isLoadingPhoto, recorderBusy: recorder.isBusy, compareBusy: compare.isBusy)
    }

    @ViewBuilder private var screen: some View {
        switch model.phase {
        case .idle:
            ImportView(store: store, onPick: { url, isStaged in
                handlePick(url, isStaged: isStaged)
            }, onLoadingChange: { loading in
                isLoadingPhoto = loading
                updateBusy(phase: model.phase)
            }, recorder: recorder, history: historyList, historySettings: historySettings, compare: compare)
        case .importing:
            ProcessingView(progress: nil, onCancel: model.cancel)
        case .processing(let progress):
            ProcessingView(progress: progress, onCancel: model.cancel)
        case .results(let session):
            ResultsView(
                presentation: ResultsFormatter.present(session), playback: model.playback,
                topOfKneeOffset: session.analyzerConfiguration.topOfKneeOffset,
                contentAspect: session.candidates.imageAspectRatio, onChooseAnother: model.reset,
                onChangePerson: model.canChangePerson ? { model.changePerson() } : nil,
                onShareDiagnostics: model.canShareDiagnostics ? { isConfirmingDiagnostics = true } : nil)
            .modifier(DiagnosticsShareFlow(model: model, isConfirming: $isConfirmingDiagnostics))
        case .failed(let failure):
            FailureView(failure: failure, onChooseAnother: model.reset)
        case .cancelled:
            CancelledView(onAnalyzeAgain: model.canRetry ? { model.retry() } : nil, onChooseAnother: model.reset)
        case .interrupted:
            InterruptedView(onAnalyzeAgain: model.canRetry ? { model.retry() } : nil, onChooseAnother: model.reset)
        case .choosingPerson:
            if let picker = personPicker { picker }
        }
    }
}
