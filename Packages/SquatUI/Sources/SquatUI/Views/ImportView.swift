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

    var showsHistoryButton: Bool { history != nil }
    var historyLabel: String { Copy.historyTitle }

    var showsRecordButton: Bool { recorder?.isAvailable == true }
    var recordSetLabel: String { Copy.recordSet }
    var recordSetHint: String { Copy.recordSetHint }
    /// Opens the recorder cover (`recorder?.open()`). The cover itself (fullScreenCover + RecorderView) lives in
    /// RootView, so it outlives this screen.
    func openRecorder() { recorder?.open() }

    @State private var photoItem: PhotosPickerItem?
    @State private var loadTask: Task<Void, Never>?
    @State private var isLoadingPhoto = false
    /// The failure shown under the intro (nil = none).
    @State private var importError: AnalysisFailure?
    @State private var showsFileImporter = false
    /// T3.4: the history list is pushed on this screen's NavigationStack (outside the Phase machine).
    @State private var showsHistory = false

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
            if isLoadingPhoto {
                // The system is exporting the video (possibly downloading from iCloud); allow cancelling.
                ProcessingView(progress: nil, onCancel: cancelPhotoLoad)
            } else {
                content
            }
        }
        .onChange(of: isLoadingPhoto) { _, loading in onLoadingChange(loading) }
        .onDisappear { onLoadingChange(false) }
    }

    /// Scrolls so all three buttons stay reachable at the largest Dynamic Type sizes; at normal sizes the content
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
            if let importError {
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
                    onPick(url, false)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { importError = .couldNotImport }
                }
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
        isLoadingPhoto = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            let loaded: VideoFileTransferable?
            var failure: AnalysisFailure? = .couldNotImport
            do {
                loaded = try await item.loadTransferable(type: VideoFileTransferable.self)
            } catch {
                loaded = nil
                // The specific reason (e.g. not enough space); nil for a cancellation.
                failure = importFailure(for: error)
            }
            photoItem = nil
            if Task.isCancelled {
                if let loaded { store.discard(loaded.url) }
                isLoadingPhoto = false
                return
            }
            isLoadingPhoto = false
            if let loaded {
                onPick(loaded.url, true)
            } else {
                importError = failure
            }
        }
    }

    private func cancelPhotoLoad() {
        loadTask?.cancel()
        loadTask = nil
        photoItem = nil
        isLoadingPhoto = false
    }
}
