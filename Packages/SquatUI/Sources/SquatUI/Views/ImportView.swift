import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Idle screen: pick from Photos or Files. Neither picker needs a permission string.
struct ImportView: View {
    let store: any VideoStore
    /// Called with the picked URL; `isStagedCopy` is true for Photos picks (already copied into the workspace).
    var onPick: (_ url: URL, _ isStagedCopy: Bool) -> Void
    /// Reports whether a Photos export is in flight (true) or not (false), so the shell can keep the screen awake.
    /// Always reports false when the view disappears.
    var onLoadingChange: (Bool) -> Void = { _ in }
    /// M5 C13: the recorder cover. "Record a set" shows only when `recorder?.isAvailable == true`.
    var recorder: RecorderPresenter? = nil
    /// T3.4: the History entry. nil hides it.
    var history: HistoryListModel? = nil
    /// T3.6: "Keep videos in history", shown in the history list.
    var historySettings: UserDefaultsHistorySettings = UserDefaultsHistorySettings()
    /// E6: the compare cover. "Compare two videos" shows only when `compare?.isAvailable == true`.
    var compare: ComparePresenter? = nil

    var showsCompareButton: Bool { compare?.isAvailable == true }
    var compareLabel: String { Copy.compareButton }
    var compareHint: String { Copy.compareButtonHint }
    /// Opens the compare cover, which lives in RootView like the recorder's.
    func openCompare() { compare?.open() }

    var showsHistoryButton: Bool { history != nil }
    var historyLabel: String { Copy.historyTitle }

    var showsRecordButton: Bool { recorder?.isAvailable == true }
    var recordSetLabel: String { Copy.recordSet }
    var recordSetHint: String { Copy.recordSetHint }
    /// Opens the recorder cover (`recorder?.open()`). The cover itself (fullScreenCover + RecorderView) lives in
    /// RootView, so it outlives this screen.
    func openRecorder() { recorder?.open() }

    @State private var photoItem: PhotosPickerItem?
    /// T1.3: the Photos export (progress, real cancel, late results discarded). Its callbacks are the ones of the
    /// first ImportView at this position (SwiftUI keeps the first @State value); RootView's closures only touch
    /// its own @State/@Binding storage, so they stay valid across re-renders.
    @State private var photoLoad: PhotoLoadModel
    /// The Files failure shown under the intro (nil = none). Photos failures live in `photoLoad.failure`.
    @State private var importError: AnalysisFailure?
    @State private var showsFileImporter = false
    /// T3.4: the history list is pushed on this screen's NavigationStack (outside the Phase machine).
    @State private var showsHistory = false

    init(
        store: any VideoStore,
        onPick: @escaping (_ url: URL, _ isStagedCopy: Bool) -> Void,
        onLoadingChange: @escaping (Bool) -> Void = { _ in },
        recorder: RecorderPresenter? = nil,
        history: HistoryListModel? = nil,
        historySettings: UserDefaultsHistorySettings = UserDefaultsHistorySettings(),
        compare: ComparePresenter? = nil
    ) {
        self.store = store
        self.onPick = onPick
        self.onLoadingChange = onLoadingChange
        self.recorder = recorder
        self.history = history
        self.historySettings = historySettings
        self.compare = compare
        _photoLoad = State(initialValue: PhotoLoadModel(
            store: store, onLoaded: { onPick($0, true) }, onLoadingChange: onLoadingChange))
    }

    /// The failure shown under the intro: the latest Files or Photos failure.
    private var shownFailure: AnalysisFailure? { importError ?? photoLoad.failure }

    var body: some View {
        NavigationStack {
            screen
                .navigationDestination(isPresented: $showsHistory) {
                    if let history { HistoryListView(model: history, settings: historySettings) }
                }
        }
    }

    private var screen: some View {
        Group {
            if photoLoad.isLoading {
                // The system is exporting the video (possibly downloading from iCloud): percent when known, cancel.
                ProcessingView(progress: photoLoad.fraction, stage: .photosExport, onCancel: photoLoad.cancel)
            } else {
                content
            }
        }
        // Leaving the screen mid-export stops it (cancel reports busy false); report false anyway for the shell.
        .onDisappear {
            photoLoad.cancel()
            onLoadingChange(false)
        }
    }

    /// Scrolls so all buttons stay reachable at the largest Dynamic Type sizes; at normal sizes the content
    /// fills the height (minHeight) so the Spacers still centre it.
    private var content: some View {
        GeometryReader { proxy in
            ScrollView {
                importContent
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private var importContent: some View {
        VStack(spacing: 20) {
            Spacer()
            Text(Copy.appTitle)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(Copy.importIntro)
                .font(.body)
                .multilineTextAlignment(.center)
            if let importError = shownFailure {
                Text(importError.userMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .onAppear {
                        AccessibilityNotification.Announcement(importError.userMessage).post()
                    }
            }
            Spacer()
            if showsRecordButton {
                Button(action: openRecorder) {
                    Label(recordSetLabel, systemImage: "video.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(recordSetLabel)
                .accessibilityHint(recordSetHint)
            }
            // `.current`: avoid transcoding (original codec, HDR and frame rate; edits are applied). `.automatic`
            // may hand over an SDR "compatible" copy of an HDR (HLG) clip, so the phone would analyze other pixels.
            PhotosPicker(selection: $photoItem, matching: .videos, preferredItemEncoding: .current) {
                Text(Copy.chooseFromPhotos).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityLabel(Copy.chooseFromPhotos)
            .accessibilityHint(Copy.chooseFromPhotosHint)
            .onChange(of: photoItem) { _, item in
                if let item { startPhotoLoad(item) }
            }

            Button {
                showsFileImporter = true
            } label: {
                Text(Copy.chooseFromFiles).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(Copy.chooseFromFiles)
            .accessibilityHint(Copy.chooseFromFilesHint)
            .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.movie]) { result in
                switch result {
                case .success(let url):
                    importError = nil
                    photoLoad.clearFailure()
                    onPick(url, false)
                case .failure(let error):
                    photoLoad.clearFailure()
                    if (error as? CocoaError)?.code != .userCancelled { importError = .couldNotImport }
                }
            }

            if showsCompareButton {
                Button(action: openCompare) {
                    Label(compareLabel, systemImage: "rectangle.split.2x1").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(compareLabel)
                .accessibilityHint(compareHint)
            }

            if showsHistoryButton {
                Button {
                    showsHistory = true
                } label: {
                    Label(historyLabel, systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
                .controlSize(.large)
                .accessibilityLabel(historyLabel)
            }
        }
        .padding()
    }

    private func startPhotoLoad(_ item: PhotosPickerItem) {
        importError = nil
        // Cleared so picking the same video again fires onChange; the loader keeps the item.
        photoItem = nil
        photoLoad.start(PhotosPickerLoader(item: item))
    }
}
