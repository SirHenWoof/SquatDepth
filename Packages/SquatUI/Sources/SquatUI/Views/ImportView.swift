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

    var showsRecordButton: Bool { recorder?.isAvailable == true }
    var recordSetLabel: String { Copy.recordSet }
    var recordSetHint: String { Copy.recordSetHint }
    /// Opens the recorder cover (`recorder?.open()`). The cover itself (fullScreenCover + RecorderView) lives in
    /// RootView, so it outlives this screen.
    func openRecorder() { recorder?.open() }

    @State private var photoItem: PhotosPickerItem?
    @State private var loadTask: Task<Void, Never>?
    @State private var isLoadingPhoto = false
    @State private var showsError = false
    @State private var showsFileImporter = false

    var body: some View {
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
            if showsError {
                Text(AnalysisFailure.couldNotImport.userMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .onAppear {
                        AccessibilityNotification.Announcement(AnalysisFailure.couldNotImport.userMessage).post()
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
                    showsError = false
                    onPick(url, false)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { showsError = true }
                }
            }
        }
        .padding()
    }

    private func startPhotoLoad(_ item: PhotosPickerItem) {
        showsError = false
        isLoadingPhoto = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            let loaded: VideoFileTransferable?
            do {
                loaded = try await item.loadTransferable(type: VideoFileTransferable.self)
            } catch {
                loaded = nil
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
                showsError = true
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
