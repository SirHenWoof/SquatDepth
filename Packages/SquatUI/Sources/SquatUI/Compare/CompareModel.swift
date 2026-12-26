import Foundation
import Observation
import SwiftUI

/// The two sides of a comparison. Each side is a slot: an ordinary `AnalysisViewModel`, its staged-file tracker and
/// what it is waiting for (its turn, a Photos export). Contract: Tests/SquatUITests/CompareModelTests.swift.
///
/// - Both slots analyze through one `SerialVideoAnalyzer`; `slotState` reports the queued side as `.waiting`.
/// - `pick` first flushes any earlier staged file of that side, then imports. A file that is not staged is never
///   deleted. `phaseDidChange(side)` (the view calls it on every phase change) discards the staged file once the
///   side has left `.importing`, and pauses playback when the side has no results to show any more.
/// - `replace` / `close`: cancel, reset, then flush the staged file. `close` also deactivates playback, does both
///   sides and leaves no file behind; pending history writes still finish.
/// - `swapSides` swaps whole slots (waiting follows its view model) and builds a new `playback` from the new A / B,
///   leaving the old one deactivated. The new one is active if the old one was.
/// - The person picker (`pickerSide`) opens only through `openPicker`. Every way out of choosing (`phaseDidChange`,
///   `replace`, `close`) forgets it, so a later video that needs a choice does not open it by itself.
/// - After `close` nothing starts any more: a file that is still delivered is not imported, and is deleted if staged.
@MainActor @Observable
final class CompareModel {
    typealias ViewModelFactory = @MainActor (_ analyzer: any VideoAnalyzing) -> AnalysisViewModel

    private(set) var playback: ComparePlaybackModel
    private var slotA: Slot
    private var slotB: Slot
    private let store: any VideoStore
    private var isClosed = false

    init(serial: SerialVideoAnalyzer, store: any VideoStore, makeViewModel: ViewModelFactory) {
        let a = Slot(serial: serial, store: store, makeViewModel: makeViewModel)
        let b = Slot(serial: serial, store: store, makeViewModel: makeViewModel)
        slotA = a
        slotB = b
        self.store = store
        playback = ComparePlaybackModel(a: a.viewModel.playback, b: b.viewModel.playback)
    }

    func viewModel(_ side: CompareSide) -> AnalysisViewModel { slot(side).viewModel }

    /// Where a slot is now; nil for a view model that is not one of the two.
    func side(of viewModel: AnalysisViewModel) -> CompareSide? {
        CompareSide.allCases.first { slot($0).viewModel === viewModel }
    }

    func slotState(_ side: CompareSide) -> CompareSlotState {
        let slot = slot(side)
        return .make(
            phase: slot.viewModel.phase, isWaiting: slot.activity.isWaiting, canRetry: slot.viewModel.canRetry)
    }

    /// Both sides are in `.results`.
    var canCompare: Bool { slotA.hasResults && slotB.hasResults }
    /// Either side is importing, processing or exporting from Photos.
    var isBusy: Bool { slotA.viewModel.phase.isBusy || slotB.viewModel.phase.isBusy || isLoadingPhoto }

    /// Either side has a Photos export in flight.
    var isLoadingPhoto: Bool { slotA.activity.isLoadingPhoto || slotB.activity.isLoadingPhoto }

    /// The flag belongs to the slot: it follows it on a swap.
    func setLoadingPhoto(_ side: CompareSide, _ loading: Bool) {
        slot(side).activity.isLoadingPhoto = loading && !isClosed
    }

    /// The side whose person picker is on screen; nil once that side has nothing to choose any more.
    var pickerSide: CompareSide? {
        CompareSide.allCases.first { slot($0).activity.isPickerOpen && slot($0).isChoosing }
    }

    /// Opens the picker of a side that is choosing (no-op otherwise), and only that one.
    func openPicker(_ side: CompareSide) {
        guard slot(side).isChoosing else { return }
        closePicker()
        slot(side).activity.isPickerOpen = true
    }

    func closePicker() {
        for slot in [slotA, slotB] { slot.activity.isPickerOpen = false }
    }

    func pick(_ side: CompareSide, url: URL, isStaged: Bool) {
        guard !isClosed else {
            if isStaged { store.discard(url) }
            return
        }
        let slot = slot(side)
        slot.flushStagedFile()  // the tracker remembers one file only
        slot.staged.handlePick(url, isStaged: isStaged)
    }

    func phaseDidChange(_ side: CompareSide) {
        let slot = slot(side)
        slot.staged.phaseDidChange(slot.viewModel.phase)
        if !slot.isChoosing { slot.activity.isPickerOpen = false }
        // Opening the person picker pauses only that side.
        if !canCompare { playback.pause() }
    }

    func replace(_ side: CompareSide) { slot(side).empty() }

    func swapSides() {
        let wasActive = playback.isActive
        playback.deactivate()
        (slotA, slotB) = (slotB, slotA)
        playback = ComparePlaybackModel(a: slotA.viewModel.playback, b: slotB.viewModel.playback)
        if wasActive { playback.activate() }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        // The shared clock runs on in the background, the players do not.
        if phase == .background { playback.pause() }
        for slot in [slotA, slotB] { slot.viewModel.scenePhaseChanged(phase) }
    }

    func close() {
        isClosed = true
        playback.deactivate()
        for slot in [slotA, slotB] {
            slot.empty()
            slot.activity.isLoadingPhoto = false
        }
    }

    private func slot(_ side: CompareSide) -> Slot {
        switch side {
        case .a: slotA
        case .b: slotB
        }
    }
}

/// One side: everything that moves with it when the sides are swapped.
@MainActor
private struct Slot {
    let viewModel: AnalysisViewModel
    let staged: StagedImportTracker
    let activity: SlotActivity

    init(serial: SerialVideoAnalyzer, store: any VideoStore, makeViewModel: CompareModel.ViewModelFactory) {
        let activity = SlotActivity()
        viewModel = makeViewModel(serial.reportingWaiting { activity.queuedRuns += $0 ? 1 : -1 })
        staged = StagedImportTracker(model: viewModel, store: store)
        self.activity = activity
    }

    var hasResults: Bool {
        if case .results = viewModel.phase { true } else { false }
    }

    var isChoosing: Bool {
        if case .choosingPerson = viewModel.phase { true } else { false }
    }

    /// Forgets and deletes the staged file, whatever the phase.
    func flushStagedFile() { staged.phaseDidChange(.idle) }

    /// Back to an empty side with no file left. `reset()` is ignored during a run, so cancel first.
    func empty() {
        viewModel.cancel()
        viewModel.reset()
        flushStagedFile()
        activity.isPickerOpen = false
    }
}

/// What a side does that its view model does not know about.
@MainActor @Observable
private final class SlotActivity {
    /// Runs queued behind the other side. A count, not a flag: when a queued run is cancelled and started again at
    /// once, the old run can report its end after the new one has queued.
    var queuedRuns = 0
    var isWaiting: Bool { queuedRuns > 0 }
    var isLoadingPhoto = false
    /// The user opened this side's person picker.
    var isPickerOpen = false
}
