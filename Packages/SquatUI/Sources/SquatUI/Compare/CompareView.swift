import SwiftUI

/// The whole compare screen (C21). Contract: Tests/SquatUITests/CompareScreenTests.swift and
/// CompareHardeningTests.swift.
///
/// - A side is a `CompareSlotView` until it is ready, then a `CompareVideoPane`; never both.
/// - Closures handed to a slot, pane control or picker belong to that SLOT (its view model), not to the screen
///   position: they still address it after `swap()`. The view identity of a slot follows the slot too, so its
///   Photos export state moves with it.
/// - Transport, alignment control and table exist only while `model.canCompare`.
/// - `phaseDidChange(side)` (the `.onChange` of each side's phase, and when the screen appears):
///   `model.phaseDidChange(side)`, then `model.playback.activate()` once `model.canCompare`.
/// - A slot announces its own status changes, except the last one: it is gone in the update that makes its side
///   ready. So the screen announces that one (`readyAnnouncement`), once per slot that turns ready.
/// - `scenePhaseChanged(_:)`: pauses playback when the app leaves `.active`. It does not forward to the view models
///   (RootView does that through the presenter).
/// - `requestClose()`: calls `onClose` at once unless `closeNeedsConfirmation` (`model.isBusy`), else asks.
/// - The person picker opens as a sheet, only when asked for: the two videos finish on their own, and a sheet that
///   opened by itself could interrupt picking the other one. Closing it without a choice (`pickerClosed`) goes back
///   to the results it was opened from; a side that has no results yet stays at "choose person". Which picker is
///   open lives in the model (`pickerSide`): SwiftUI need not write to the binding of a sheet that goes away because
///   its side has left the picker.
/// - What follows the playhead (holding text, transport) is wrapped in `Tracked`, so the ~10 Hz time updates do not
///   rebuild the table.
struct CompareView: View {
    let model: CompareModel
    let store: any VideoStore
    let frameImages: any FrameImageProviding
    var onClose: () -> Void

    @State private var confirmsClose = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: CompareModel, store: any VideoStore, frameImages: any FrameImageProviding,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.store = store
        self.frameImages = frameImages
        self.onClose = onClose
    }

    // MARK: One side

    /// nil once the side is ready. `.recover` empties the side (`model.replace`).
    func slotView(_ side: CompareSide) -> CompareSlotView? {
        let state = model.slotState(side)
        guard state != .ready else { return nil }
        let viewModel = model.viewModel(side)
        return CompareSlotView(
            name: name(side), state: state, store: store,
            onPick: { url, isStaged in
                withSide(of: viewModel) { model.pick($0, url: url, isStaged: isStaged) }
            },
            onLoadingChange: { loading in withSide(of: viewModel) { model.setLoadingPhoto($0, loading) } },
            onCancel: { viewModel.cancel() },
            onAnalyzeAgain: { viewModel.retry() },
            onRecover: { withSide(of: viewModel, replace) },
            onChoosePerson: { withSide(of: viewModel, changePerson) })
    }

    /// Non-nil only for a ready side.
    func pane(_ side: CompareSide) -> CompareVideoPane? {
        let viewModel = model.viewModel(side)
        guard case .results(let session) = viewModel.phase else { return nil }
        let holding = holdingText(side)
        return CompareVideoPane(
            playback: viewModel.playback, name: name(side), holdingText: holding,
            accessibilityLabel: CompareAccessibilityFormatter.pane(
                videoName: name(side), holding: holding, isUnavailable: viewModel.playback.state == .unavailable),
            topOfKneeOffset: session.analyzerConfiguration.topOfKneeOffset,
            contentAspect: session.candidates.imageAspectRatio)
    }

    /// The side's person picker, built as `RootView.personPicker`; nil unless that side is choosing.
    func picker(_ side: CompareSide) -> PersonPickerView? {
        PersonPickerView(choosingIn: model.viewModel(side), frameImages: frameImages)
    }

    private func name(_ side: CompareSide) -> String { Self.name(side) }

    private static func name(_ side: CompareSide) -> String {
        switch side {
        case .a: Copy.compareVideoA
        case .b: Copy.compareVideoB
        }
    }

    /// Only while both videos play together: a video on its own waits for nothing.
    private func holdingText(_ side: CompareSide) -> String? {
        guard model.canCompare else { return nil }
        return switch model.playback.hold(side) {
        case .first: Copy.compareHoldingFirst
        case .last: Copy.compareHoldingLast
        case nil: nil
        }
    }

    /// Runs `action` with the side the slot is on NOW.
    private func withSide(of viewModel: AnalysisViewModel, _ action: (CompareSide) -> Void) {
        if let side = model.side(of: viewModel) { action(side) }
    }

    // MARK: Both sides

    var transport: CompareTransportBar? {
        guard model.canCompare else { return nil }
        let playback = model.playback
        return CompareTransportBar(
            isPlaying: playback.isPlaying, time: playback.time, duration: playback.timeline.duration,
            markersA: playback.sharedMarkers(.a), markersB: playback.sharedMarkers(.b),
            isEnabled: playback.canControl, isOverlayEnabled: playback.isOverlayEnabled,
            onPlayPause: { playback.isPlaying ? playback.pause() : playback.play() },
            onSeek: { playback.seek(to: $0) },
            onScrubbingChanged: { $0 ? playback.beginScrubbing() : playback.endScrubbing() },
            onStep: { playback.step($0) },
            onToggleOverlay: { playback.toggleOverlay() })
    }

    var alignmentControl: CompareAlignmentControl? {
        guard model.canCompare else { return nil }
        let playback = model.playback
        return CompareAlignmentControl(
            alignment: playback.alignment, repsA: playback.repNumbers(.a), repsB: playback.repNumbers(.b),
            nudgeFrames: playback.nudgeFrames,
            onSetAlignment: { playback.setAlignment($0) }, onNudge: { playback.nudge(frames: $0) })
    }

    func table(stacked: Bool) -> CompareTableView? { table(stacked: stacked, onJump: {}) }

    /// `onJump` follows a row's jump (the screen scrolls the videos back into view).
    private func table(stacked: Bool, onJump: @escaping () -> Void) -> CompareTableView? {
        guard case .results(let a) = model.viewModel(.a).phase, case .results(let b) = model.viewModel(.b).phase
        else { return nil }
        let playback = model.playback
        let pairs = CompareRepPairing.pairs(
            countA: a.report.analysis.reps.count, countB: b.report.analysis.reps.count, alignment: playback.alignment)
        return CompareTableView(
            summary: CompareSummaryFormatter.present(a: a, b: b),
            rows: CompareMetricsFormatter.rows(a: a, b: b, pairs: pairs.map { (a: $0.a, b: $0.b) }),
            stacked: stacked,
            onSelect: { row in
                playback.jump(a: row.repA, b: row.repB)
                onJump()
            })
    }

    /// Each side's aspect is its session's `candidates.imageAspectRatio` (the fallback while it has none).
    func layout(containerSize: CGSize, isAccessibilitySize: Bool) -> CompareLayout {
        CompareLayout(
            containerSize: containerSize, aspectA: aspect(.a), aspectB: aspect(.b),
            isAccessibilitySize: isAccessibilitySize)
    }

    private func aspect(_ side: CompareSide) -> Double {
        switch model.viewModel(side).phase {
        case .results(let session), .choosingPerson(let session, _): session.candidates.imageAspectRatio
        default: CompareLayout.fallbackAspect
        }
    }

    // MARK: Actions

    func canChangePerson(_ side: CompareSide) -> Bool { model.viewModel(side).canChangePerson }

    /// A ready side: `viewModel.changePerson()`. A side already choosing: only shows its picker.
    func changePerson(_ side: CompareSide) {
        model.viewModel(side).changePerson()
        model.openPicker(side)
    }

    /// The picker was closed without a choice. A choice still being worked out goes on.
    func pickerClosed(_ side: CompareSide) {
        let viewModel = model.viewModel(side)
        guard case .choosingPerson(_, _?) = viewModel.phase, !viewModel.isRechoosing else { return }
        viewModel.dismissChoice()
    }

    func replace(_ side: CompareSide) { model.replace(side) }

    func swap() { model.swapSides() }

    var closeNeedsConfirmation: Bool { model.isBusy }

    func requestClose() {
        if closeNeedsConfirmation { confirmsClose = true } else { onClose() }
    }

    func phaseDidChange(_ side: CompareSide) {
        model.phaseDidChange(side)
        if model.canCompare { model.playback.activate() }
    }

    /// The slots that are ready, by the side they are on.
    var readySlots: [CompareSide: ObjectIdentifier] {
        var slots: [CompareSide: ObjectIdentifier] = [:]
        for side in CompareSide.allCases where model.slotState(side) == .ready {
            slots[side] = ObjectIdentifier(model.viewModel(side))
        }
        return slots
    }

    /// What VoiceOver says when `readySlots` changes: the slots that were not ready before, named by the side they are
    /// on now. nil when there is none: no change, a swap, or a side that stopped being ready.
    static func readyAnnouncement(
        from old: [CompareSide: ObjectIdentifier], to new: [CompareSide: ObjectIdentifier]
    ) -> String? {
        let texts = CompareSide.allCases.compactMap { side -> String? in
            guard let slot = new[side], !old.values.contains(slot) else { return nil }
            return CompareAccessibilityFormatter.slot(videoName: name(side), status: Copy.compareReady)
        }
        return texts.isEmpty ? nil : texts.joined(separator: ". ")
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        if scenePhase != .active { model.playback.pause() }
    }

    // MARK: Body

    private enum ScrollTarget: Hashable { case videos }

    private static let margin: CGFloat = 12

    var body: some View {
        NavigationStack {
            screen
                .navigationTitle(Copy.compareTitle)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(Copy.compareClose, systemImage: "xmark", action: requestClose)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(Copy.compareSwap, systemImage: "arrow.left.arrow.right", action: swap)
                    }
                }
        }
        .onChange(of: model.viewModel(.a).phase, initial: true) { phaseDidChange(.a) }
        .onChange(of: model.viewModel(.b).phase, initial: true) { phaseDidChange(.b) }
        .onChange(of: readySlots) { old, new in
            guard let text = Self.readyAnnouncement(from: old, to: new) else { return }
            AccessibilityNotification.Announcement(text).post()
        }
        .onChange(of: scenePhase) { _, phase in scenePhaseChanged(phase) }
        .alert(Copy.compareCloseConfirmTitle, isPresented: $confirmsClose) {
            Button(Copy.compareClose, role: .destructive, action: onClose)
            Button(Copy.compareKeepGoing, role: .cancel) {}
        } message: {
            Text(Copy.compareCloseConfirmMessage)
        }
        .sheet(isPresented: isPickerPresented) {
            if let side = model.pickerSide, let picker = picker(side) { pickerSheet(picker, side) }
        }
    }

    /// What `content` gets of a screen: the margins come off the width.
    static func contentSize(screen: CGSize) -> CGSize {
        CGSize(width: max(screen.width - 2 * margin, 0), height: screen.height)
    }

    private var screen: some View {
        GeometryReader { proxy in
            let size = Self.contentSize(screen: proxy.size)
            ScrollViewReader { scroll in
                ScrollView {
                    content(
                        containerSize: size, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                        onJump: { showVideos(scroll) })
                    .frame(width: size.width, alignment: .leading)
                    .padding(Self.margin)
                }
            }
        }
    }

    private func showVideos(_ scroll: ScrollViewProxy) {
        if reduceMotion {
            scroll.scrollTo(ScrollTarget.videos, anchor: .top)
        } else {
            withAnimation { scroll.scrollTo(ScrollTarget.videos, anchor: .top) }
        }
    }

    /// Everything the body scrolls (no `ScrollView` inside), so tests can render it. As wide as its widest part:
    /// a fixed width here would hide a part that does not fit, so `screen` sets it.
    func content(
        containerSize: CGSize, isAccessibilitySize: Bool, onJump: @escaping () -> Void = {}
    ) -> some View {
        let layout = layout(containerSize: containerSize, isAccessibilitySize: isAccessibilitySize)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: CompareLayout.spacing) {
                ForEach(columns) { column in
                    self.column(column.side, paneHeight: layout.paneHeight)
                        .frame(width: layout.columnWidth)
                }
            }
            .fixedSize(horizontal: false, vertical: true)  // both columns as tall as the taller one
            .id(ScrollTarget.videos)
            if model.canCompare {
                Tracked { transport }
                Tracked { alignmentControl.disabled(!model.playback.canControl) }
                table(stacked: layout.stacksTable, onJump: onJump)
            }
        }
    }

    private struct Column: Identifiable {
        let id: ObjectIdentifier
        let side: CompareSide
    }

    /// Identified by slot, not by side, so a swap moves the views (and a running Photos export) with their slots.
    private var columns: [Column] {
        CompareSide.allCases.map { Column(id: ObjectIdentifier(model.viewModel($0)), side: $0) }
    }

    /// One side at its natural width; `content` holds it to `CompareLayout.columnWidth`.
    @ViewBuilder func column(_ side: CompareSide, paneHeight: CGFloat) -> some View {
        if let slot = slotView(side) {
            slot
        } else {
            VStack(spacing: CompareLayout.spacing) {
                Tracked { pane(side) }
                    .frame(height: paneHeight)
                paneButton(Copy.compareReplace, side) { replace(side) }
                if canChangePerson(side) {
                    paneButton(Copy.changePersonButton, side) { changePerson(side) }
                }
            }
        }
    }

    private func paneButton(_ title: String, _ side: CompareSide, action: @escaping () -> Void) -> some View {
        Button(action: action) { CompareSlotView.buttonLabel(title) }
            .buttonStyle(.bordered)
            .dynamicTypeSize(...CompareSlotView.largestText)
            .accessibilityLabel(CompareAccessibilityFormatter.slot(videoName: name(side), status: title))
            .accessibilityInputLabels([title])
    }

    // MARK: Person picker

    /// What the sheet is bound to.
    var isPickerPresented: Binding<Bool> {
        Binding(get: { model.pickerSide != nil }, set: { if !$0 { closePicker() } })
    }

    private func closePicker() {
        if let side = model.pickerSide { pickerClosed(side) }
        model.closePicker()
    }

    private func pickerSheet(_ picker: PersonPickerView, _ side: CompareSide) -> some View {
        NavigationStack {
            picker
                .navigationTitle(name(side))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(Copy.cancel, action: closePicker) }
                }
        }
    }
}

/// Reads what it shows in its own body, so a change re-renders only this.
private struct Tracked<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}
