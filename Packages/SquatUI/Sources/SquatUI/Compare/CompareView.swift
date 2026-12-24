import SwiftUI

/// The whole compare screen (C21). Contract: Tests/SquatUITests/CompareScreenTests.swift and
/// CompareHardeningTests.swift. STUB (E6 tests): no production logic yet.
///
/// - A side is a `CompareSlotView` until it is ready, then a `CompareVideoPane`; never both.
/// - Closures handed to a slot, pane control or picker belong to that SLOT (its view model), not to the screen
///   position: they still address it after `swap()`. The view identity of a slot follows the slot too, so its
///   Photos export state moves with it.
/// - Transport, alignment control and table exist only while `model.canCompare`.
/// - `phaseDidChange(side)` (the `.onChange` of each side's phase, and `onAppear`): `model.phaseDidChange(side)`,
///   then `model.playback.activate()` once `model.canCompare`.
/// - `scenePhaseChanged(_:)`: pauses playback when the app leaves `.active`. It does not forward to the view models
///   (RootView does that through the presenter).
/// - `requestClose()`: calls `onClose` at once unless `closeNeedsConfirmation` (`model.isBusy`), else asks.
struct CompareView: View {
    let model: CompareModel
    let store: any VideoStore
    let frameImages: any FrameImageProviding
    var onClose: () -> Void

    init(
        model: CompareModel, store: any VideoStore, frameImages: any FrameImageProviding,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.store = store
        self.frameImages = frameImages
        self.onClose = onClose
    }

    /// nil once the side is ready. `.recover` empties the side (`model.replace`).
    func slotView(_ side: CompareSide) -> CompareSlotView? { nil }
    /// Non-nil only for a ready side.
    func pane(_ side: CompareSide) -> CompareVideoPane? { nil }
    /// The side's person picker, built as `RootView.personPicker`; nil unless that side is choosing.
    func picker(_ side: CompareSide) -> PersonPickerView? { nil }
    var transport: CompareTransportBar? { nil }
    var alignmentControl: CompareAlignmentControl? { nil }
    func table(stacked: Bool) -> CompareTableView? { nil }
    /// Each side's aspect is its session's `candidates.imageAspectRatio` (the fallback while it has none).
    func layout(containerSize: CGSize, isAccessibilitySize: Bool) -> CompareLayout {
        CompareLayout(containerSize: .zero, aspectA: 0, aspectB: 0, isAccessibilitySize: false)
    }
    /// Everything the body scrolls (no `ScrollView` inside), so tests can render it.
    func content(containerSize: CGSize, isAccessibilitySize: Bool) -> some View { EmptyView() }

    func canChangePerson(_ side: CompareSide) -> Bool { false }
    /// A ready side: `viewModel.changePerson()`. A side already choosing: only shows its picker.
    func changePerson(_ side: CompareSide) {}
    func replace(_ side: CompareSide) {}
    func swap() {}
    var closeNeedsConfirmation: Bool { false }
    func requestClose() {}
    func phaseDidChange(_ side: CompareSide) {}
    func scenePhaseChanged(_ scenePhase: ScenePhase) {}

    var body: some View { EmptyView() }
}
