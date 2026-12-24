import Foundation
import Observation
import SwiftUI

/// The two sides of a comparison. Each side is a slot: an ordinary `AnalysisViewModel`, its staged-file tracker and
/// its "waiting its turn" flag. Contract: Tests/SquatUITests/CompareModelTests.swift.
///
/// - Both slots analyze through one `SerialVideoAnalyzer`; `slotState` reports the queued side as `.waiting`.
/// - `pick` first flushes any earlier staged file of that side, then imports. A file that is not staged is never
///   deleted. `phaseDidChange(side)` (the view calls it on every phase change) discards the staged file once the
///   side has left `.importing`, and pauses playback when the side has no results to show any more.
/// - `replace` / `close`: cancel, reset, then flush the staged file. `close` also deactivates playback, does both
///   sides and leaves no file behind; pending history writes still finish.
/// - `swapSides` swaps whole slots (waiting follows its view model) and builds a new `playback` from the new A / B,
///   leaving the old one deactivated. The new one is active if the old one was.
@MainActor @Observable
final class CompareModel {
    typealias ViewModelFactory = @MainActor (_ analyzer: any VideoAnalyzing) -> AnalysisViewModel

    private(set) var playback: ComparePlaybackModel
    private var slotA: Slot
    private var slotB: Slot

    init(serial: SerialVideoAnalyzer, store: any VideoStore, makeViewModel: ViewModelFactory) {
        let a = Slot(serial: serial, store: store, makeViewModel: makeViewModel)
        let b = Slot(serial: serial, store: store, makeViewModel: makeViewModel)
        slotA = a
        slotB = b
        playback = ComparePlaybackModel(a: a.viewModel.playback, b: b.viewModel.playback)
    }

    func viewModel(_ side: CompareSide) -> AnalysisViewModel { slot(side).viewModel }

    func slotState(_ side: CompareSide) -> CompareSlotState {
        let slot = slot(side)
        return .make(
            phase: slot.viewModel.phase, isWaiting: slot.queue.isWaiting, canRetry: slot.viewModel.canRetry)
    }

    /// Both sides are in `.results`.
    var canCompare: Bool { slotA.hasResults && slotB.hasResults }
    /// Either side is importing or processing.
    var isBusy: Bool { slotA.viewModel.phase.isBusy || slotB.viewModel.phase.isBusy }

    /// STUB (E6 tests). A Photos export of this side is in flight; counts as busy and follows the slot on a swap.
    var isLoadingPhoto: Bool { false }
    func setLoadingPhoto(_ side: CompareSide, _ loading: Bool) {}

    func pick(_ side: CompareSide, url: URL, isStaged: Bool) {
        let slot = slot(side)
        slot.flushStagedFile()  // the tracker remembers one file only
        slot.staged.handlePick(url, isStaged: isStaged)
    }

    func phaseDidChange(_ side: CompareSide) {
        let slot = slot(side)
        slot.staged.phaseDidChange(slot.viewModel.phase)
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
        playback.deactivate()
        for slot in [slotA, slotB] { slot.empty() }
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
    let queue: QueuedRuns

    init(serial: SerialVideoAnalyzer, store: any VideoStore, makeViewModel: CompareModel.ViewModelFactory) {
        let queue = QueuedRuns()
        viewModel = makeViewModel(serial.reportingWaiting { queue.count += $0 ? 1 : -1 })
        staged = StagedImportTracker(model: viewModel, store: store)
        self.queue = queue
    }

    var hasResults: Bool {
        if case .results = viewModel.phase { true } else { false }
    }

    /// Forgets and deletes the staged file, whatever the phase.
    func flushStagedFile() { staged.phaseDidChange(.idle) }

    /// Back to an empty side with no file left. `reset()` is ignored during a run, so cancel first.
    func empty() {
        viewModel.cancel()
        viewModel.reset()
        flushStagedFile()
    }
}

/// How many of a side's runs are queued behind the other side. A count, not a flag: when a queued run is cancelled
/// and started again at once, the old run can report its end after the new one has queued.
@MainActor @Observable
private final class QueuedRuns {
    var count = 0
    var isWaiting: Bool { count > 0 }
}
