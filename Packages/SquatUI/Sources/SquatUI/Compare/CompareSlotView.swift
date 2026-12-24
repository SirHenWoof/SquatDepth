import SwiftUI

/// One side of the comparison before its results (C16). Takes values and closures only.
/// Contract: Tests/SquatUITests/CompareViewTests.swift. COMPILE-ONLY STUB.
///
/// - `content(state:photo:)` decides what is shown. A Photos export in flight (`photo.isLoading`) wins over the
///   state: `Copy.gettingVideoFromPhotos`, the percent when known, and Cancel (which cancels the export, not the
///   analysis). A Photos or Files failure is shown under the pickers only.
/// - Photos uses `preferredItemEncoding: .current` through the view's own `PhotoLoadModel`; `onPick(url, true)`.
///   Files uses `fileImporter([.movie])`; `onPick(url, false)`. `onLoadingChange(false)` on disappear.
/// - Fits a half-width column at every text size (scroll or wrap).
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

    let name: String
    let state: CompareSlotState
    let store: any VideoStore
    var onPick: (URL, Bool) -> Void
    var onLoadingChange: (Bool) -> Void
    var onCancel: () -> Void
    var onAnalyzeAgain: () -> Void
    var onRecover: () -> Void
    var onChoosePerson: () -> Void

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
    }

    static func content(state: CompareSlotState, photo: Photo) -> Content {
        Content(status: "", fraction: nil, percentText: nil, actions: [], pickerFailure: nil)
    }

    /// The button's title. `.recover` is the failure's own `actionTitle`.
    func title(for action: Action) -> String { "" }

    /// `CompareAccessibilityFormatter.slot` of the name and the state's status.
    var accessibilityLabel: String { "" }

    /// What a button other than the two pickers does (`.photos` and `.files` present the system pickers).
    func perform(_ action: Action) {}

    var body: some View { EmptyView() }
}
