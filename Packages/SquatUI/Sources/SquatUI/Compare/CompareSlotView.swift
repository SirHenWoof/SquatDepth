import PhotosUI
import SwiftUI

/// One side of the comparison before its results (C16). Takes values and closures only.
/// Contract: Tests/SquatUITests/CompareViewTests.swift.
///
/// - `content(state:photo:)` decides what is shown. A Photos export in flight (`photo.isLoading`) wins over the
///   state: `Copy.gettingVideoFromPhotos`, the percent when known, and Cancel (which cancels the export, not the
///   analysis). A Photos or Files failure is shown under the pickers only.
/// - Photos uses `preferredItemEncoding: .current` through the view's own `PhotoLoadModel`; `onPick(url, true)`.
///   Files uses `fileImporter([.movie])`; `onPick(url, false)`. `onLoadingChange(false)` on disappear.
/// - Fits a half-width column at every text size: everything wraps and nothing scrolls, so the parent scrolls. The
///   text stops growing at `largestText`, where the longest words still fit half a phone unbroken.
/// - The Photos export keeps the `onPick` and `onLoadingChange` of the first view at this position (`@State`), so
///   both must stay valid for the life of the slot and always mean the same side.
struct CompareSlotView: View {
    enum Action: Sendable, Hashable { case photos, files, cancel, analyzeAgain, recover, choosePerson }

    /// The pickers' own state: the Photos export and the latest Photos or Files failure.
    struct Photo: Sendable, Equatable {
        var isLoading = false
        var fraction: Double?
        var failure: AnalysisFailure?
    }

    struct Content: Sendable, Equatable {
        var status: String
        /// Determinate progress 0..<1 (analysis) or 0...1 (Photos export); nil = no bar.
        var fraction: Double?
        /// `ProcessingView.percentText(fraction)`; nil exactly when `fraction` is nil.
        var percentText: String?
        /// Shown in this order.
        var actions: [Action]
        /// A picker failure shown with the pickers (not the analysis failure, which is `status`).
        var pickerFailure: String?
    }

    static let largestText = DynamicTypeSize.accessibility2

    let name: String
    let state: CompareSlotState
    let store: any VideoStore
    var onPick: (URL, Bool) -> Void
    var onLoadingChange: (Bool) -> Void
    var onCancel: () -> Void
    var onAnalyzeAgain: () -> Void
    var onRecover: () -> Void
    var onChoosePerson: () -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var photoLoad: PhotoLoadModel
    /// The latest Files failure; Photos failures live in `photoLoad.failure`.
    @State private var filesFailure: AnalysisFailure?
    @State private var showsFileImporter = false

    init(
        name: String, state: CompareSlotState, store: any VideoStore,
        onPick: @escaping (URL, Bool) -> Void, onLoadingChange: @escaping (Bool) -> Void,
        onCancel: @escaping () -> Void, onAnalyzeAgain: @escaping () -> Void, onRecover: @escaping () -> Void,
        onChoosePerson: @escaping () -> Void
    ) {
        self.name = name
        self.state = state
        self.store = store
        self.onPick = onPick
        self.onLoadingChange = onLoadingChange
        self.onCancel = onCancel
        self.onAnalyzeAgain = onAnalyzeAgain
        self.onRecover = onRecover
        self.onChoosePerson = onChoosePerson
        _photoLoad = State(initialValue: PhotoLoadModel(
            store: store, onLoaded: { onPick($0, true) }, onLoadingChange: onLoadingChange))
    }

    static func content(state: CompareSlotState, photo: Photo) -> Content {
        if photo.isLoading {
            return content(
                Copy.gettingVideoFromPhotos, [.cancel],
                progress: ProcessingView.display(progress: photo.fraction, stage: .photosExport))
        }
        let pickers: [Action] = [.photos, .files]
        let pickerFailure = photo.failure?.userMessage
        switch state {
        case .empty:
            return content(Copy.compareEmpty, pickers, pickerFailure: pickerFailure)
        case .preparing:
            return content(Copy.preparingVideo, [.cancel])
        case .waiting:
            return content(Copy.compareWaiting, [.cancel])
        case .analyzing(let progress):
            return content(
                Copy.analyzing, [.cancel], progress: ProcessingView.display(progress: progress, stage: .analysis))
        case .choosingPerson:
            return content(Copy.compareNeedsPerson, [.choosePerson])
        case .ready:
            return content(Copy.compareReady, [])
        case .failed(let failure):
            return content(failure.userMessage, [.recover])
        case .cancelled(let canRetry):
            return content(
                Copy.cancelledTitle, (canRetry ? [.analyzeAgain] : []) + pickers, pickerFailure: pickerFailure)
        case .interrupted(let canRetry):
            return content(
                Copy.interruptedTitle, (canRetry ? [.analyzeAgain] : []) + pickers, pickerFailure: pickerFailure)
        }
    }

    private static func content(
        _ status: String, _ actions: [Action], progress: ProcessingView.Display? = nil, pickerFailure: String? = nil
    ) -> Content {
        var content = Content(
            status: status, fraction: nil, percentText: nil, actions: actions, pickerFailure: pickerFailure)
        if case let .determinate(fraction, percentText, _, _) = progress {
            content.fraction = fraction
            content.percentText = percentText
        }
        return content
    }

    /// What is on screen now.
    private var shown: Content {
        Self.content(state: state, photo: Photo(
            isLoading: photoLoad.isLoading, fraction: photoLoad.fraction, failure: filesFailure ?? photoLoad.failure))
    }

    /// The button's title. `.recover` is the failure's own `actionTitle`.
    func title(for action: Action) -> String {
        switch action {
        case .photos: Copy.chooseFromPhotos
        case .files: Copy.chooseFromFiles
        case .cancel: Copy.cancel
        case .analyzeAgain: Copy.analyzeAgain
        case .choosePerson: Copy.compareChoosePerson
        case .recover:
            if case .failed(let failure) = state { failure.actionTitle } else { Copy.chooseAnotherVideo }
        }
    }

    private func hint(for action: Action) -> String {
        switch action {
        case .photos: Copy.chooseFromPhotosHint
        case .files: Copy.chooseFromFilesHint
        case .cancel: ProcessingView.cancelHint(for: photoLoad.isLoading ? .photosExport : .analysis)
        case .analyzeAgain, .recover, .choosePerson: ""
        }
    }

    /// `CompareAccessibilityFormatter.slot` of the name and the status on screen.
    var accessibilityLabel: String {
        CompareAccessibilityFormatter.slot(videoName: name, status: shown.status)
    }

    /// What a button other than the two pickers does (`.photos` and `.files` present the system pickers).
    func perform(_ action: Action) {
        switch action {
        case .photos, .files: break
        case .cancel: if photoLoad.isLoading { photoLoad.cancel() } else { onCancel() }
        case .analyzeAgain: onAnalyzeAgain()
        case .recover: onRecover()
        case .choosePerson: onChoosePerson()
        }
    }

    // MARK: Body

    /// Something is running that reports no percent. Waiting for the other video is not running.
    private var showsSpinner: Bool {
        guard shown.fraction == nil else { return false }
        if photoLoad.isLoading { return true }
        return switch state {
        case .preparing, .analyzing: true
        default: false
        }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 12) {
            Text(name)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            status(shown)
            ForEach(shown.actions, id: \.self) { button($0, isPrimary: $0 == shown.actions.first && $0 != .cancel) }
            if let failure = shown.pickerFailure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityLabel(CompareAccessibilityFormatter.slot(videoName: name, status: failure))
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .dynamicTypeSize(...Self.largestText)
        .accessibilityElement(children: .contain)
        .onChange(of: accessibilityLabel) { _, label in
            // The two videos progress on their own, so a change is announced with the video's name.
            // Never "Ready": this view is gone by then, so `CompareView` announces that.
            AccessibilityNotification.Announcement(label).post()
        }
        .onChange(of: shown.pickerFailure) { _, failure in
            guard let failure else { return }
            AccessibilityNotification.Announcement(
                CompareAccessibilityFormatter.slot(videoName: name, status: failure)).post()
        }
        .onChange(of: photoItem) { _, item in
            if let item { startPhotoLoad(item) }
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.movie], onCompletion: filePicked)
        // Leaving mid-export stops it (cancel reports false); report false anyway, as ImportView does.
        .onDisappear {
            photoLoad.cancel()
            onLoadingChange(false)
        }
    }

    @ViewBuilder private func status(_ shown: Content) -> some View {
        if case .failed = state, !photoLoad.isLoading {
            Image(systemName: "exclamationmark.triangle.fill") // copy-ok
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
        }
        if showsSpinner {
            ProgressView()
                .accessibilityHidden(true)
        }
        Text(shown.status)
            .font(.subheadline)
            .accessibilityLabel(accessibilityLabel)
        if let fraction = shown.fraction, let percentText = shown.percentText {
            ProgressView(value: fraction)
                .accessibilityLabel(CompareAccessibilityFormatter.slot(
                    videoName: name,
                    status: photoLoad.isLoading ? Copy.photosDownloadProgressLabel : Copy.progressLabel))
                .accessibilityValue(percentText)
            Text(percentText)
                .font(.subheadline.monospacedDigit())
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func button(_ action: Action, isPrimary: Bool) -> some View {
        let title = title(for: action)
        let labelled = control(action)
            .accessibilityLabel(CompareAccessibilityFormatter.slot(videoName: name, status: title))
            .accessibilityHint(hint(for: action))
            .accessibilityInputLabels([title])
        if isPrimary {
            labelled.buttonStyle(.borderedProminent)
        } else {
            labelled.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func control(_ action: Action) -> some View {
        let title = title(for: action)
        switch action {
        case .photos:
            // `.current`: the original file, never a transcoded copy (see ImportView).
            PhotosPicker(selection: $photoItem, matching: .videos, preferredItemEncoding: .current) {
                Self.buttonLabel(title)
            }
        case .files:
            Button { showsFileImporter = true } label: { Self.buttonLabel(title) }
        case .cancel, .analyzeAgain, .recover, .choosePerson:
            Button { perform(action) } label: { Self.buttonLabel(title) }
        }
    }

    /// A button title that wraps in a half-width column. Also used under the videos (`CompareView`).
    /// Nonisolated: the Photos picker builds its label in a `@Sendable` closure.
    nonisolated static func buttonLabel(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: CompareLayout.minimumTarget)
    }

    private func startPhotoLoad(_ item: PhotosPickerItem) {
        filesFailure = nil
        // Cleared so picking the same video again fires onChange; the loader keeps the item.
        photoItem = nil
        photoLoad.start(PhotosPickerLoader(item: item))
    }

    private func filePicked(_ result: Result<URL, any Error>) {
        photoLoad.clearFailure()
        switch result {
        case .success(let url):
            filesFailure = nil
            onPick(url, false)
        case .failure(let error):
            filesFailure = importFailure(for: error)
        }
    }
}
