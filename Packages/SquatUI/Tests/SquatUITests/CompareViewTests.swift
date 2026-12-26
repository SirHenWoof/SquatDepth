import CoreGraphics
import Foundation
import SquatCore
import SwiftUI
import Testing
@testable import SquatUI

// Compare, task E5 (C16, C18, C19, C20): slot, transport bar, table, alignment control. Computed properties and
// closures, plus render smoke tests. The system pickers and real taps are device checks.

private struct NoStore: VideoStore {
    func discard(_ clip: URL) {}
    func sweepStaleImports() {}
    func makeRecordingDestination() throws -> URL { URL(fileURLWithPath: "/fake/recording.mov") }
}

@MainActor
private final class Calls {
    var log: [String] = []
}

/// Renders in a half-width phone column; returns the image size.
@MainActor
private func rendered(
    _ view: some View, width: CGFloat = 180, type: DynamicTypeSize = .large
) throws -> (width: Int, height: Int) {
    let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, type))
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 1
    let image = try #require(renderer.cgImage, "the view must render something")
    return (image.width, image.height)
}

private func marker(_ number: Int, _ time: TimeInterval, _ kind: RepMarker.Kind = .depthMet) -> RepMarker {
    RepMarker(repNumber: number, bottomTime: time, startTime: nil, endTime: nil, kind: kind)
}

private let allStates: [CompareSlotState] = [
    .empty, .preparing, .waiting, .analyzing(0.42), .choosingPerson, .ready, .failed(.notEnoughSpace),
    .cancelled(canRetry: true), .interrupted(canRetry: false),
]

// MARK: Slot

@MainActor
@Suite("Compare slot view", .timeLimit(.minutes(1)))
struct CompareSlotViewTests {
    private func slot(_ state: CompareSlotState, calls: Calls = Calls(), name: String = "Video A") -> CompareSlotView {
        CompareSlotView(
            name: name, state: state, store: NoStore(), onPick: { _, _ in calls.log.append("pick") },
            onLoadingChange: { _ in }, onCancel: { calls.log.append("cancel") },
            onAnalyzeAgain: { calls.log.append("again") }, onRecover: { calls.log.append("recover") },
            onChoosePerson: { calls.log.append("choose") })
    }

    private func content(_ state: CompareSlotState, _ photo: CompareSlotView.Photo = .init()) -> CompareSlotView.Content {
        CompareSlotView.content(state: state, photo: photo)
    }

    @Test(arguments: [
        (CompareSlotState.empty, [CompareSlotView.Action.photos, .files]),
        (.preparing, [.cancel]),
        (.waiting, [.cancel]),
        (.analyzing(0.42), [.cancel]),
        (.choosingPerson, [.choosePerson]),
        (.ready, []),
        (.failed(.unreadable), [.recover]),
        (.cancelled(canRetry: true), [.analyzeAgain, .photos, .files]),
        (.cancelled(canRetry: false), [.photos, .files]),
        (.interrupted(canRetry: true), [.analyzeAgain, .photos, .files]),
        (.interrupted(canRetry: false), [.photos, .files]),
    ])
    func actionsPerState(state: CompareSlotState, actions: [CompareSlotView.Action]) {
        #expect(content(state).actions == actions)
    }

    @Test(arguments: [
        (CompareSlotState.empty, Copy.compareEmpty),
        (.preparing, Copy.preparingVideo),
        (.waiting, Copy.compareWaiting),
        (.analyzing(0.42), Copy.analyzing),
        (.choosingPerson, Copy.compareNeedsPerson),
        (.ready, Copy.compareReady),
        (.failed(.tooShort), AnalysisFailure.tooShort.userMessage),
        (.cancelled(canRetry: true), Copy.cancelledTitle),
        (.interrupted(canRetry: true), Copy.interruptedTitle),
    ])
    func statusAndVoiceOverPerState(state: CompareSlotState, status: String) {
        #expect(content(state).status == status)
        #expect(content(state).pickerFailure == nil)
        #expect(slot(state, name: "Video B").accessibilityLabel
            == CompareAccessibilityFormatter.slot(videoName: "Video B", status: status))
    }

    @Test func percentOnlyWhileTheAnalysisReportsOne() {
        let running = content(.analyzing(0.42))
        #expect(running.fraction == 0.42)
        #expect(running.percentText == ProcessingView.percentText(0.42))
        // Stage 1 done: the later stages report nothing.
        #expect(content(.analyzing(1)).fraction == nil && content(.analyzing(1)).percentText == nil)
        for state in allStates where state != .analyzing(0.42) {
            #expect(content(state).fraction == nil && content(state).percentText == nil, "\(state)")
        }
    }

    @Test func aPhotosExportShowsItsPercentAndCancel() {
        for state in [CompareSlotState.empty, .cancelled(canRetry: true)] {
            let loading = content(state, .init(isLoading: true, fraction: 0.5))
            #expect(loading.status == Copy.gettingVideoFromPhotos)
            #expect(loading.fraction == 0.5 && loading.percentText == ProcessingView.percentText(0.5))
            #expect(loading.actions == [.cancel])
        }
        let unknown = content(.empty, .init(isLoading: true))
        #expect(unknown.fraction == nil && unknown.percentText == nil && unknown.actions == [.cancel])
    }

    @Test func aPickerFailureIsShownWithThePickers() {
        let failed = content(.empty, .init(failure: .couldNotImport))
        #expect(failed.pickerFailure == AnalysisFailure.couldNotImport.userMessage)
        #expect(failed.actions == [.photos, .files])
    }

    @Test func buttonTitlesComeFromCopyAndTheFailure() {
        let view = slot(.empty)
        #expect(view.title(for: .photos) == Copy.chooseFromPhotos)
        #expect(view.title(for: .files) == Copy.chooseFromFiles)
        #expect(view.title(for: .cancel) == Copy.cancel)
        #expect(view.title(for: .analyzeAgain) == Copy.analyzeAgain)
        #expect(view.title(for: .choosePerson) == Copy.compareChoosePerson)
        for failure in AnalysisFailure.allCases {
            #expect(slot(.failed(failure)).title(for: .recover) == failure.actionTitle)
        }
    }

    @Test func eachButtonCallsItsOwnClosure() {
        let calls = Calls()
        let view = slot(.ready, calls: calls)
        for action in [CompareSlotView.Action.cancel, .analyzeAgain, .recover, .choosePerson] { view.perform(action) }
        #expect(calls.log == ["cancel", "again", "recover", "choose"])
    }

    @Test func rendersInAHalfColumnAtNormalAndTheLargestTextSize() throws {
        for state in allStates {
            for type in [DynamicTypeSize.large, .accessibility5] {
                let size = try rendered(slot(state), type: type)
                #expect(size.width <= 180 && size.height > 0, "\(state) \(type)")
            }
        }
    }
}

// MARK: Transport bar

@MainActor
@Suite("Compare transport bar", .timeLimit(.minutes(1)))
struct CompareTransportBarTests {
    private func bar(
        playing: Bool = false, time: TimeInterval = 2, duration: TimeInterval = 10,
        a: [RepMarker] = [], b: [RepMarker] = [], enabled: Bool = true, calls: Calls = Calls()
    ) -> CompareTransportBar {
        CompareTransportBar(
            isPlaying: playing, time: time, duration: duration, markersA: a, markersB: b, isEnabled: enabled,
            isOverlayEnabled: true, onPlayPause: {}, onSeek: { calls.log.append("seek \($0)") },
            onScrubbingChanged: { _ in }, onStep: { _ in }, onToggleOverlay: {})
    }

    @Test func labels() {
        #expect(bar().playPauseLabel == Copy.play)
        #expect(bar(playing: true).playPauseLabel == Copy.pause)
        #expect(bar().rowLabel(.a) == Copy.compareVideoA)
        #expect(bar().rowLabel(.b) == Copy.compareVideoB)
    }

    @Test func theScrubberClampsAndIsDisabledWithoutADuration() {
        #expect(bar().scrubberUpperBound == 10 && bar().scrubberValue == 2 && bar().isScrubberEnabled)
        #expect(bar(time: 99).scrubberValue == 10)
        #expect(bar(time: -1).scrubberValue == 0)
        #expect(bar(time: .nan).scrubberValue == 0)
        #expect(!bar(enabled: false).isScrubberEnabled)
        for duration in [0, -3, .nan, .infinity] {
            let view = bar(duration: duration)
            #expect(view.scrubberUpperBound == 0 && view.scrubberValue == 0 && !view.isScrubberEnabled, "\(duration)")
        }
    }

    @Test func eachRowHasItsOwnMarkersWithShapeAndWords() {
        let view = bar(
            a: [marker(1, 2.5), marker(2, 5, .aboveParallel)], b: [marker(1, 7.5, .couldntTell)])
        let a = view.items(for: .a), b = view.items(for: .b)
        #expect(a.map(\.repNumber) == [1, 2] && b.map(\.repNumber) == [1])
        #expect(a.map(\.symbol) == [Copy.symbolPass, Copy.symbolFail])
        #expect(b.map(\.symbol) == [Copy.symbolUncertain])
        #expect(a.map(\.verdictText) == [Copy.verdictPass, Copy.verdictFail])
        #expect(a.map(\.fraction) == [0.25, 0.5] && b.map(\.fraction) == [0.75])
        #expect(b.first?.accessibilityLabel == CompareAccessibilityFormatter.marker(
            videoName: Copy.compareVideoB, repNumber: 1, time: ResultsFormatter.formatTime(7.5)))
        #expect(Set((a + b).map(\.id)).count == 3, "A rep 1 and B rep 1 are different items")
    }

    @Test func tappingAMarkerSeeksToItsSharedTime() throws {
        let calls = Calls()
        let view = bar(a: [marker(1, 2.5)], b: [marker(1, 12)], calls: calls)
        view.select(try #require(view.items(for: .a).first))
        view.select(try #require(view.items(for: .b).first))
        #expect(calls.log == ["seek 2.5", "seek 10.0"])
    }

    @Test func aDisabledBarDoesNotSeek() {
        let calls = Calls()
        let view = bar(a: [marker(1, 2.5)], enabled: false, calls: calls)
        #expect(view.items(for: .a).count == 1, "still listed")
        view.items(for: .a).forEach(view.select)
        #expect(calls.log.isEmpty)
    }

    @Test func zeroDurationIsSafe() throws {
        let view = bar(duration: 0, a: [marker(1, 2.5), marker(2, .nan)])
        #expect(view.items(for: .a).map(\.fraction) == [0, 0])
        #expect(view.items(for: .a).map(\.time) == [0, 0])
        #expect(try rendered(view, width: 360).height > 0)
    }

    @Test func rendersWithRoomForTheControlsAndBothMarkerRows() throws {
        for type in [DynamicTypeSize.large, .accessibility5] {
            let size = try rendered(bar(a: [marker(1, 2.5)], b: [marker(1, 3)]), width: 360, type: type)
            #expect(size.width <= 360 && size.height >= 3 * 44, "\(type): \(size)")
        }
    }

    /// The one-line button row needs about 350 pt with the iPhone's switch and text (more at larger text), and a
    /// 320 pt phone leaves 296. The Mac's checkbox is smaller, so here a narrower space stands in for the phone.
    @Test func theOverlayToggleGetsItsOwnLineWhenTheButtonRowDoesNotFit() throws {
        let view = bar(a: [marker(1, 2.5)], b: [marker(1, 3)])
        let wide = try rendered(view, width: 360)
        let narrow = try rendered(view, width: 200)
        #expect(narrow.width <= 200, "\(narrow)")
        #expect(narrow.height >= wide.height + 44, "\(narrow) against \(wide)")
    }
}

// MARK: Table

@MainActor
@Suite("Compare table view", .timeLimit(.minutes(1)))
struct CompareTableViewTests {
    private func session(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> AnalysisSession {
        Fixtures.session(analysis: AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left))
    }

    private func table(stacked: Bool = false, calls: Calls = Calls()) -> CompareTableView {
        let a = session([Fixtures.rep(.pass, angle: 90, duration: 2), Fixtures.rep(.uncertain, angle: nil)],
                        warnings: [.frontViewSuspected])
        let b = session([Fixtures.rep(.fail, angle: 98, duration: 2.6)])
        return CompareTableView(
            summary: CompareSummaryFormatter.present(a: a, b: b),
            rows: CompareMetricsFormatter.rows(a: a, b: b, pairs: [(1, 1), (2, nil)]), stacked: stacked,
            onSelect: { calls.log.append($0.id) })
    }

    @Test func cellsShowVerdictAsSymbolAndTextThenTheDetails() throws {
        let view = table()
        let cells = view.cells(for: try #require(view.rows.first))
        #expect(cells.map(\.name) == [Copy.compareVideoA, Copy.compareVideoB])
        #expect(cells.map(\.verdictLabel) == [Copy.verdictPass, Copy.verdictFail])
        #expect(cells.map(\.symbol) == [Copy.symbolPass, Copy.symbolFail])
        let row = try #require(view.rows.first?.a)
        #expect(cells.first?.lines == [
            Copy.viewCaveat, row.angleText, row.bottomTimeText, row.durationText, row.confidenceText,
        ])
        #expect(cells.last?.lines.contains(Copy.viewCaveat) == false, "only Video A was filmed from the front")
    }

    @Test func aMissingRepReadsNotAvailableAndAnUncertainOneKeepsItsReason() throws {
        let view = table()
        let cells = view.cells(for: try #require(view.rows.last))
        #expect(cells.count == 2)
        #expect(cells.first?.lines.contains(Copy.reasonMissingData) == true)
        #expect(cells.last == CompareTableView.Cell(
            name: Copy.compareVideoB, verdictLabel: Copy.compareNotAvailable, symbol: nil, lines: []))
    }

    @Test func differencesSayWhichWayRoundAndAreAbsentWithoutBothSides() throws {
        let view = table()
        let first = try #require(view.rows.first)
        #expect(view.differenceLines(for: first) == [
            Copy.compareDifferenceLabel,
            Copy.compareLabelled(Copy.compareKneeAngle, Copy.compareAngleDifference(8)),
            Copy.compareLabelled(Copy.compareDuration, Copy.compareDurationDifference(tenths: 6)),
        ])
        #expect(view.differenceLines(for: try #require(view.rows.last)).isEmpty)
    }

    @Test func selectingARowPassesThatRow() throws {
        let calls = Calls()
        let view = table(calls: calls)
        view.select(try #require(view.rows.last))
        #expect(calls.log == ["2/none"])
    }

    @Test func rendersSideBySideAndStacked() throws {
        let wide = try rendered(table(), width: 360)
        let stacked = try rendered(table(stacked: true), width: 360)
        #expect(stacked.height > wide.height, "one side under the other is taller")
        #expect(try rendered(table(stacked: true), width: 320, type: .accessibility5).width <= 320)
    }
}

// MARK: Alignment control

@MainActor
@Suite("Compare alignment control", .timeLimit(.minutes(1)))
struct CompareAlignmentControlTests {
    private func control(
        _ alignment: CompareAlignment = .starts, a: [Int] = [1, 2], b: [Int] = [2, 3], nudge: Int = 0,
        calls: Calls = Calls()
    ) -> CompareAlignmentControl {
        CompareAlignmentControl(
            alignment: alignment, repsA: a, repsB: b, nudgeFrames: nudge,
            onSetAlignment: { calls.log.append("\($0 == .starts ? "starts" : Self.pair($0))") },
            onNudge: { calls.log.append("nudge \($0)") })
    }

    private static func pair(_ alignment: CompareAlignment) -> String {
        guard case let .reps(a, b) = alignment else { return "" }
        return "reps \(a) \(b)"
    }

    @Test func showsTheCurrentAlignment() {
        let reps = control(.reps(a: 2, b: 3))
        #expect(reps.canChooseReps && reps.mode == .reps)
        #expect(reps.selectedRepA == 2 && reps.selectedRepB == 3)
        let starts = control()
        #expect(starts.mode == .starts && starts.selectedRepA == 1 && starts.selectedRepB == 2)
    }

    @Test func repChoiceIsHiddenWhenEitherSideHasNoReps() {
        for view in [control(.reps(a: 1, b: 2), a: []), control(.reps(a: 1, b: 2), b: [])] {
            #expect(!view.canChooseReps && view.mode == .starts)
        }
        #expect(control(a: []).selectedRepA == nil && control(a: []).selectedRepB == 2)
    }

    @Test func choosingModeAndRepsReportsTheNewAlignment() {
        let calls = Calls()
        control(calls: calls).select(.reps)
        control(.reps(a: 2, b: 3), calls: calls).select(.starts)
        control(.reps(a: 1, b: 2), calls: calls).selectRepA(2)
        control(.reps(a: 2, b: 2), calls: calls).selectRepB(3)
        #expect(calls.log == ["reps 1 2", "starts", "reps 2 2", "reps 2 3"])
    }

    @Test func reselectingWhatIsShownOrChoosingWithoutRepsReportsNothing() {
        let calls = Calls()
        control(calls: calls).select(.starts)
        control(.reps(a: 2, b: 3), calls: calls).select(.reps)
        control(b: [], calls: calls).select(.reps)
        #expect(calls.log.isEmpty)
        control(calls: calls).select(.reps)
        #expect(calls.log.count == 1, "and the control does report a real change")
    }

    @Test func nudgingByOneFrameEachWayWithTheValueShown() {
        let calls = Calls()
        let view = control(nudge: -2, calls: calls)
        #expect(view.nudgeText == Copy.compareNudgeValue(-2))
        view.nudge(-1)
        view.nudge(1)
        #expect(calls.log == ["nudge -1", "nudge 1"])
    }

    @Test func rendersInNarrowWidthsAtTheLargestTextSize() throws {
        for reps in [[1, 2], []] {
            for type in [DynamicTypeSize.large, .accessibility5] {
                let size = try rendered(control(.reps(a: 1, b: 2), a: reps), width: 320, type: type)
                #expect(size.width <= 320 && size.height >= 44, "\(reps) \(type): \(size)")
            }
        }
    }
}
