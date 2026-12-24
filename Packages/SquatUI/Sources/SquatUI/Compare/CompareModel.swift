import Foundation
import Observation
import SwiftUI

/// The two sides of a comparison. Each side is a slot: an ordinary `AnalysisViewModel`, its staged-file tracker and
/// its "waiting its turn" flag. Contract: Tests/SquatUITests/CompareModelTests.swift.
///
/// - Both slots analyze through one `SerialVideoAnalyzer`; `slotState` reports the queued side as `.waiting`.
/// - `pick` first flushes any earlier staged file of that side, then imports. A file that is not staged is never
///   deleted. `phaseDidChange(side)` (the view calls it on every phase change) discards the staged file once the
///   side has left `.importing`.
/// - `replace` / `close`: cancel, reset, then flush the staged file. `close` also deactivates playback, does both
///   sides and leaves no file behind; pending history writes still finish.
/// - `swapSides` swaps whole slots (waiting follows its view model) and builds a new `playback` from the new A / B,
///   leaving the old one deactivated.
@MainActor @Observable
final class CompareModel {
    typealias ViewModelFactory = @MainActor (_ analyzer: any VideoAnalyzing) -> AnalysisViewModel

    private(set) var playback: ComparePlaybackModel
    private let viewModelA: AnalysisViewModel
    private let viewModelB: AnalysisViewModel

    init(serial: SerialVideoAnalyzer, store: any VideoStore, makeViewModel: ViewModelFactory) {
        // Stub (task E4).
        let a = makeViewModel(serial)
        let b = makeViewModel(serial)
        viewModelA = a
        viewModelB = b
        playback = ComparePlaybackModel(a: a.playback, b: b.playback)
    }

    func viewModel(_ side: CompareSide) -> AnalysisViewModel { side == .a ? viewModelA : viewModelB }

    func slotState(_ side: CompareSide) -> CompareSlotState { .empty }
    /// Both sides are in `.results`.
    var canCompare: Bool { false }
    /// Either side is importing or processing.
    var isBusy: Bool { false }

    func pick(_ side: CompareSide, url: URL, isStaged: Bool) {}
    func phaseDidChange(_ side: CompareSide) {}
    func replace(_ side: CompareSide) {}
    func swapSides() {}
    func scenePhaseChanged(_ phase: ScenePhase) {}
    func close() {}
}
