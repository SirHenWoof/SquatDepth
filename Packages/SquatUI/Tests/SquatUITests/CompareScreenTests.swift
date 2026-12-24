import CoreGraphics
import Foundation
import Observation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Compare, task E6 (C21, C22): the screen and its wiring. Taps, sheets, alerts, the cover and `.onChange` need a
// view graph (device checks); everything here goes through the view's seams and the closures it hands out.
// `ScreenRig` is shared with CompareHardeningTests.

struct ScreenHistorySettings: HistorySettings { var keepVideos: Bool }
struct ScreenBoom: Error {}

/// A `CompareModel` over a REAL importer in a temp directory and one analyzer behind the serial queue. Side view
/// models get `made + 1` rep markers, so the two sides differ (A: 2 reps, B: 3 reps).
@MainActor
final class ScreenRig {
    let base: URL
    let importer: VideoImporter
    let analyzer: FakeAnalyzer
    let history = FakeHistory()
    let frames = FakeFrameImageProvider()
    let players: @MainActor () -> any PlayerControlling
    private(set) var model: CompareModel!
    private(set) var closes = 0
    private var made = 0
    /// Every view model the rig made, to drain after `close()`.
    private(set) var viewModels: [AnalysisViewModel] = []

    init(
        honorsCancellation: Bool = true, keepVideos: Bool = false, storage: (any StorageChecking)? = nil,
        history recorder: (any HistoryRecording)? = nil,
        players: (@MainActor () -> any PlayerControlling)? = nil
    ) throws {
        base = try Fixtures.tempDirectory()
        importer = VideoImporter(baseDirectory: base, storage: storage)
        analyzer = FakeAnalyzer(honorsCancellation: honorsCancellation)
        self.players = players ?? {
            let player = FakePlayer()
            player.echoesSynchronously = true
            player.durationFallback = 10
            return player
        }
        model = makeModel(keepVideos: keepVideos, history: recorder ?? history)
    }

    private func makeModel(keepVideos: Bool, history: any HistoryRecording) -> CompareModel {
        let importer = importer
        return CompareModel(serial: SerialVideoAnalyzer(analyzer), store: importer) { [unowned self] serial in
            made += 1
            let markers = PlaybackScenarios.markers(count: made + 1)
            let timeline = OverlayTimeline(
                frames: (0..<300).map { PlaybackScenarios.normalFrame(time: Double($0) / 30) }, markers: markers,
                timeOffset: 0, viewCaveat: false)
            let viewModel = AnalysisViewModel(
                analyzer: serial, importer: importer,
                playback: PlaybackModel(player: players(), buildTimeline: { _ in .ready(timeline) }),
                history: history, historySettings: ScreenHistorySettings(keepVideos: keepVideos),
                thumbnails: FakeFrameImageProvider())
            viewModels.append(viewModel)
            return viewModel
        }
    }

    /// Drops the rig's strong references (lifetime tests).
    func forget() {
        model = nil
        viewModels = []
    }

    func clean() { try? FileManager.default.removeItem(at: base) }

    var view: CompareView {
        CompareView(model: model, store: importer, frameImages: frames, onClose: { [unowned self] in closes += 1 })
    }

    func vm(_ side: CompareSide) -> AnalysisViewModel { model.viewModel(side) }
    func player(_ side: CompareSide) -> FakePlayer { vm(side).playback.player as! FakePlayer }

    /// A file of the user's, outside the workspace.
    func userFile(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    /// A staged copy, as a Photos pick makes one.
    func stagedFile() throws -> URL {
        let url = try importer.makeRecordingDestination()
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    /// Every regular file left in the import workspace.
    var workspaceFiles: [String] {
        let items = FileManager.default.enumerator(
            at: importer.workspaceDirectory, includingPropertiesForKeys: [.isRegularFileKey])
        var out: [String] = []
        while let url = items?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out.append(url.lastPathComponent)
            }
        }
        return out.sorted()
    }

    func wait(
        _ what: String, sourceLocation: SourceLocation = #_sourceLocation, until predicate: () -> Bool
    ) async throws {
        while !predicate() {
            let shot = OneShot()
            withObservationTracking { _ = predicate() } onChange: { shot.fire(true) }
            if predicate() { return }
            try #require(await awaitShot(shot, what, timeout: .seconds(3), sourceLocation: sourceLocation))
        }
    }

    func waitFor(
        _ side: CompareSide, _ state: CompareSlotState, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await wait("\(side) to be \(state)", sourceLocation: sourceLocation) { model.slotState(side) == state }
    }

    func waitForCalls(_ n: Int) async throws {
        await analyzer.waitForCalls(n)
        try #require(analyzer.callCount >= n)
    }

    /// A analyzing (call 0), B queued behind it.
    func startBoth(stagedA: URL? = nil, stagedB: URL? = nil) async throws {
        model.pick(.a, url: try stagedA ?? userFile("a.mov"), isStaged: stagedA != nil)
        try await waitForCalls(1)
        model.pick(.b, url: try stagedB ?? userFile("b.mov"), isStaged: stagedB != nil)
        try await waitFor(.b, .waiting)
    }

    func complete(call: Int, _ session: ((URL) -> AnalysisSession)? = nil) {
        let url = analyzer.urls[call]
        analyzer.complete(session?(url) ?? Fixtures.session(url: url), call: call)
    }

    /// An ambiguous result with two pickable people.
    static func ambiguous(_ url: URL) -> AnalysisSession {
        PersonScenes.session(PersonScenes.ambiguousCandidates, url: url)
    }

    func settle(_ side: CompareSide) async throws {
        try #require(await waitForPlayback(vm(side).playback, "ready") { $0.isReady })
    }

    /// Both sides in results and their playback ready. The screen has not been told yet.
    func finishBoth(
        a: ((URL) -> AnalysisSession)? = nil, b: ((URL) -> AnalysisSession)? = nil
    ) async throws {
        try await startBoth()
        complete(call: 0, a)
        try await waitForCalls(2)
        complete(call: 1, b)
        try await waitFor(.a, .ready)
        try await waitFor(.b, .ready)
        try await settle(.a)
        try await settle(.b)
    }

    /// Tells the screen about both phases, as its `.onChange` does.
    func appear() { for side in CompareSide.allCases { view.phaseDidChange(side) } }

    /// Lets every run, deletion and history write of every view model finish.
    func drain() async { for vm in viewModels { await vm.waitForInFlightWork() } }
}

/// Renders at a fixed width; returns the image size.
@MainActor
func renderedSize(
    _ view: some View, width: CGFloat, type: DynamicTypeSize = .large,
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> (width: Int, height: Int) {
    let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, type))
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 1
    let image = try #require(renderer.cgImage, "the view must render something", sourceLocation: sourceLocation)
    return (image.width, image.height)
}

// MARK: Screen

@MainActor
@Suite("Compare screen", .timeLimit(.minutes(1)))
struct CompareViewScreenTests {
    @Test func startsWithTwoEmptySlotsAndNothingElse() throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let view = rig.view
        #expect(view.slotView(.a)?.name == Copy.compareVideoA)
        #expect(view.slotView(.b)?.name == Copy.compareVideoB)
        #expect(view.slotView(.a)?.state == .empty)
        #expect(view.pane(.a) == nil)
        #expect(view.pane(.b) == nil)
        #expect(view.picker(.a) == nil)
        #expect(view.transport == nil)
        #expect(view.alignmentControl == nil)
        #expect(view.table(stacked: false) == nil)
    }

    @Test func slotsShowWaitingAndProgress() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.analyzer.send(0.5, call: 0)
        try await rig.waitFor(.a, .analyzing(0.5))
        #expect(rig.view.slotView(.a)?.state == .analyzing(0.5))
        #expect(rig.view.slotView(.b)?.state == .waiting)
    }

    @Test func aReadySideShowsItsPaneAndTheOtherSlotStaysUsable() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        try await rig.settle(.a)
        rig.view.phaseDidChange(.a)
        let view = rig.view
        #expect(view.slotView(.a) == nil)
        let pane = try #require(view.pane(.a))
        #expect(pane.name == Copy.compareVideoA)
        #expect(pane.playback === rig.vm(.a).playback)
        #expect(pane.holdingText == nil)
        #expect(pane.accessibilityLabel == CompareAccessibilityFormatter.pane(
            videoName: Copy.compareVideoA, holding: nil, isUnavailable: false))
        #expect(pane.contentAspect == Fixtures.candidates().imageAspectRatio)
        let other = try #require(view.slotView(.b))
        #expect(view.pane(.b) == nil)
        #expect(view.transport == nil, "one video is not a comparison")
        #expect(!rig.model.playback.isActive)
        other.onCancel()
        #expect(rig.model.slotState(.b) == .cancelled(canRetry: true))
        rig.view.slotView(.b)?.onAnalyzeAgain()
        try await rig.waitForCalls(3)
        #expect(rig.model.slotState(.a) == .ready)
    }

    @Test func bothReadyActivatesPlaybackAndBuildsTransportAlignmentAndTable() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        #expect(rig.model.playback.isActive)
        let view = rig.view
        let playback = rig.model.playback
        #expect(view.slotView(.a) == nil && view.slotView(.b) == nil)

        let transport = try #require(view.transport)
        #expect(transport.isEnabled)
        #expect(!transport.isPlaying)
        #expect(transport.duration == playback.timeline.duration)
        #expect(transport.markersA == playback.sharedMarkers(.a))
        #expect(transport.markersB == playback.sharedMarkers(.b))
        #expect(transport.markersA.count == 2 && transport.markersB.count == 3)
        #expect(transport.isOverlayEnabled)

        let control = try #require(view.alignmentControl)
        #expect(control.alignment == .reps(a: 1, b: 1))
        #expect(control.repsA == [1, 2])
        #expect(control.repsB == [1, 2, 3])
        #expect(control.nudgeFrames == 0)

        let table = try #require(view.table(stacked: true))
        #expect(table.stacked)
        #expect(view.table(stacked: false)?.stacked == false)
        guard case .results(let a) = rig.vm(.a).phase, case .results(let b) = rig.vm(.b).phase else {
            Issue.record("not in results")
            return
        }
        let pairs = CompareRepPairing.pairs(countA: 1, countB: 1, alignment: .reps(a: 1, b: 1))
        #expect(table.rows == CompareMetricsFormatter.rows(a: a, b: b, pairs: pairs.map { (a: $0.a, b: $0.b) }))
        #expect(table.summary == CompareSummaryFormatter.present(a: a, b: b))
        #expect(table.summary.notes.last == Copy.hipCreaseNote)
    }

    @Test func theRowsFollowTheAlignment() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        func threeReps(_ url: URL) -> AnalysisSession {
            Fixtures.session(url: url, analysis: AnalysisResult(
                reps: [Fixtures.rep(bottom: 1.5), Fixtures.rep(.fail, bottom: 4), Fixtures.rep(bottom: 6.5)],
                warnings: [], sideUsed: .left))
        }
        try await rig.finishBoth(a: threeReps, b: threeReps)
        rig.appear()
        #expect(rig.view.table(stacked: false)?.rows.count == 3)
        rig.view.alignmentControl?.onSetAlignment(.reps(a: 2, b: 1))
        #expect(rig.model.playback.alignment == .reps(a: 2, b: 1))
        #expect(rig.view.table(stacked: false)?.rows.map(\.id) == ["1/none", "2/1", "3/2", "none/3"])
        rig.view.alignmentControl?.onNudge(1)
        #expect(rig.model.playback.nudgeFrames == 1)
    }

    @Test func transportClosuresAndRowSelectionDriveBothVideos() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        let playback = rig.model.playback
        rig.view.transport?.onPlayPause()
        #expect(playback.isPlaying)
        #expect(rig.view.transport?.isPlaying == true)
        rig.view.transport?.onPlayPause()
        #expect(!playback.isPlaying)
        rig.view.transport?.onSeek(2)
        #expect(playback.time == 2)
        rig.view.transport?.onStep(.next)
        #expect(abs(playback.time - (2 + ComparePlaybackModel.frameDuration)) < 1e-9)
        rig.view.transport?.onToggleOverlay()
        #expect(!rig.vm(.a).playback.isOverlayEnabled && !rig.vm(.b).playback.isOverlayEnabled)
        rig.view.transport?.onScrubbingChanged(true)
        rig.view.transport?.onScrubbingChanged(false)
        #expect(!playback.isPlaying)

        rig.view.transport?.onSeek(0)
        let row = try #require(rig.view.table(stacked: false)?.rows.first)
        rig.view.table(stacked: false)?.onSelect(row)
        #expect(playback.time == playback.sharedMarkers(.a).first?.bottomTime)
    }

    @Test func thePaneSaysWhichFrameItIsHolding() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        rig.model.playback.setAlignment(.reps(a: 2, b: 1))  // A's bottom at 4 s, B's at 1.5 s: B starts 2.5 s later
        rig.model.playback.seek(to: 0)
        #expect(rig.view.pane(.b)?.holdingText == Copy.compareHoldingFirst)
        #expect(rig.view.pane(.a)?.holdingText == nil)
        rig.model.playback.seek(to: rig.model.playback.timeline.duration)
        #expect(rig.view.pane(.a)?.holdingText == Copy.compareHoldingLast)
        #expect(rig.view.pane(.a)?.accessibilityLabel == CompareAccessibilityFormatter.pane(
            videoName: Copy.compareVideoA, holding: Copy.compareHoldingLast, isUnavailable: false))
    }

    @Test func layoutUsesEachVideosOwnShape() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        func shaped(_ aspect: Double) -> (URL) -> AnalysisSession {
            { Fixtures.session(url: $0, candidates: Fixtures.candidates(aspect: aspect)) }
        }
        try await rig.finishBoth(a: shaped(9.0 / 16.0), b: shaped(16.0 / 9.0))
        let size = CGSize(width: 390, height: 844)
        let view = rig.view
        #expect(view.layout(containerSize: size, isAccessibilitySize: false) == CompareLayout(
            containerSize: size, aspectA: 9.0 / 16.0, aspectB: 16.0 / 9.0, isAccessibilitySize: false))
        #expect(view.layout(containerSize: size, isAccessibilitySize: true).stacksTable)
        #expect(view.pane(.b)?.contentAspect == 16.0 / 9.0)
    }

    // MARK: Person picker

    @Test func anAmbiguousSideIsChosenThroughItsOwnPicker() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.complete(call: 0, ScreenRig.ambiguous)
        try await rig.waitFor(.a, .choosingPerson)
        #expect(rig.view.slotView(.a)?.state == .choosingPerson)
        #expect(rig.view.picker(.b) == nil)
        let picker = try #require(rig.view.picker(.a))
        #expect(!picker.presentation.people.isEmpty)
        #expect(picker.videoURL == rig.analyzer.urls[0])
        rig.view.changePerson(.a)
        #expect(rig.model.slotState(.a) == .choosingPerson, "opening the picker changes nothing")
        picker.onNoneOfThese()
        #expect(rig.model.slotState(.a) == .ready)
        #expect(rig.view.picker(.a) == nil)
    }

    @Test func changePersonOnAReadySidePausesAndAPickRebuildsOnlyThatSide() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.appear()
        #expect(rig.view.canChangePerson(.a))
        #expect(!rig.view.canChangePerson(.b), "one person: nothing to change")
        rig.model.playback.play()
        rig.view.changePerson(.a)
        #expect(rig.model.slotState(.a) == .choosingPerson)
        rig.view.phaseDidChange(.a)
        #expect(!rig.model.playback.isPlaying)
        #expect(rig.view.transport == nil)
        #expect(rig.view.pane(.b) != nil)
        let picker = try #require(rig.view.picker(.a))
        let person = try #require(picker.selection.pickableTracks().last)
        picker.onChoose(person)
        try await rig.waitFor(.a, .ready)
        try await rig.settle(.a)
        rig.view.phaseDidChange(.a)
        #expect(rig.model.playback.canControl)
        #expect(rig.analyzer.callCount == 2, "a pick never analyzes again")
    }

    /// Swiping the picker away is not a choice: back to the results it was opened from.
    @Test func closingThePickerGoesBackToTheResults() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.appear()
        rig.view.changePerson(.a)
        try #require(rig.model.slotState(.a) == .choosingPerson)
        rig.view.pickerClosed(.a)
        #expect(rig.model.slotState(.a) == .ready)
        #expect(rig.view.transport?.isEnabled == true)
        rig.view.pickerClosed(.a)
        #expect(rig.model.slotState(.a) == .ready)
    }

    @Test func closingThePickerOfASideWithoutResultsKeepsAskingWho() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.complete(call: 0, ScreenRig.ambiguous)
        try await rig.waitFor(.a, .choosingPerson)
        rig.view.pickerClosed(.a)
        #expect(rig.model.slotState(.a) == .choosingPerson)
        #expect(rig.view.picker(.a) != nil)
    }

    @Test func closingThePickerAfterAChoiceKeepsTheChoice() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.appear()
        rig.view.changePerson(.a)
        let picker = try #require(rig.view.picker(.a))
        let person = try #require(picker.selection.pickableTracks().last)
        picker.onChoose(person)
        rig.view.pickerClosed(.a)
        try await rig.waitFor(.a, .ready)
        guard case .results(let session) = rig.vm(.a).phase else { return }
        #expect(session.choice == .track(person))
    }

    /// How the picker of side A goes away without the sheet being dismissed by hand. SwiftUI need not write to the
    /// sheet's binding then, so nothing here does either.
    enum PickerExit: String, CaseIterable, Sendable { case choice, noneOfThese, replace }

    /// The picker is on screen only while the user asked for it: a new video that needs a choice only says so.
    @Test(arguments: PickerExit.allCases)
    func aNewAmbiguousVideoNeverOpensThePickerByItself(exit: PickerExit) async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.appear()
        #expect(!rig.view.isPickerPresented.wrappedValue)
        rig.view.changePerson(.a)
        rig.view.phaseDidChange(.a)
        try #require(rig.view.isPickerPresented.wrappedValue)
        #expect(rig.model.pickerSide == .a)

        let picker = try #require(rig.view.picker(.a))
        switch exit {
        case .choice:
            picker.onChoose(try #require(picker.selection.pickableTracks().last))
            #expect(rig.view.isPickerPresented.wrappedValue, "stays while the choice is worked out")
            try await rig.waitFor(.a, .ready)
        case .noneOfThese:
            picker.onNoneOfThese()
        case .replace:
            break
        }
        if exit == .replace {
            rig.view.replace(.a)
        } else {
            // The phase change alone must close it: empty the side without the screen's own `replace`.
            rig.view.phaseDidChange(.a)
            #expect(!rig.view.isPickerPresented.wrappedValue)
            rig.vm(.a).reset()
        }

        rig.model.pick(.a, url: try rig.userFile("next.mov"), isStaged: false)
        try await rig.waitForCalls(3)
        rig.complete(call: 2, ScreenRig.ambiguous)
        try await rig.waitFor(.a, .choosingPerson)
        #expect(!rig.view.isPickerPresented.wrappedValue, "opened by itself after \(exit)")
        rig.view.phaseDidChange(.a)
        #expect(!rig.view.isPickerPresented.wrappedValue, "opened by itself after \(exit)")

        rig.view.slotView(.a)?.onChoosePerson()
        #expect(rig.view.isPickerPresented.wrappedValue, "asked for")
        rig.view.isPickerPresented.wrappedValue = false
        #expect(!rig.view.isPickerPresented.wrappedValue)
        #expect(rig.model.slotState(.a) == .choosingPerson, "no results to go back to")
    }

    @Test func theOpenPickerFollowsItsSlotAndClosesWithTheScreen() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.view.changePerson(.b)
        #expect(!rig.view.isPickerPresented.wrappedValue, "one person: nothing to choose")
        rig.view.changePerson(.a)
        rig.view.swap()
        for side in CompareSide.allCases { rig.view.phaseDidChange(side) }
        #expect(rig.model.pickerSide == .b)
        rig.model.close()
        #expect(!rig.view.isPickerPresented.wrappedValue)
    }

    // MARK: Ready announcement

    /// What VoiceOver hears between two moments of the screen (`.onChange(of: readySlots)` posts it).
    private func announced(
        _ rig: ScreenRig, since old: [CompareSide: ObjectIdentifier]
    ) -> String? {
        CompareView.readyAnnouncement(from: old, to: rig.view.readySlots)
    }

    private func readyText(_ name: String) -> String {
        CompareAccessibilityFormatter.slot(videoName: name, status: Copy.compareReady)
    }

    /// The slot goes away in the update that makes its side ready, so it cannot say so itself.
    @Test func eachSideIsAnnouncedOnceWhenItTurnsReady() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let empty = rig.view.readySlots
        #expect(empty.isEmpty)
        #expect(announced(rig, since: empty) == nil, "nothing is ready yet")
        try await rig.startBoth()
        rig.analyzer.send(0.5, call: 0)
        try await rig.waitFor(.a, .analyzing(0.5))
        #expect(announced(rig, since: empty) == nil, "progress is not ready")

        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        #expect(rig.view.slotView(.a) == nil)
        #expect(announced(rig, since: empty) == readyText(Copy.compareVideoA))
        let onlyA = rig.view.readySlots
        #expect(announced(rig, since: onlyA) == nil, "no change, or the first look at a ready screen")

        try await rig.waitForCalls(2)
        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        #expect(announced(rig, since: onlyA) == readyText(Copy.compareVideoB), "A was announced before")
        #expect(announced(rig, since: rig.view.readySlots) == nil)
    }

    @Test func aSwapAnnouncesNothingAsReady() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        let onlyA = rig.view.readySlots
        rig.view.swap()
        let onlyB = rig.view.readySlots
        #expect(onlyA != onlyB, "the ready slot changed sides")
        #expect(announced(rig, since: onlyA) == nil)

        // The slot that was B finishes on side A, and is named by where it is now.
        try await rig.waitForCalls(2)
        rig.complete(call: 1)
        try await rig.waitFor(.a, .ready)
        #expect(announced(rig, since: onlyB) == readyText(Copy.compareVideoA))
        #expect(announced(rig, since: onlyA) == readyText(Copy.compareVideoA), "ready and swapped in one update")

        let both = rig.view.readySlots
        rig.view.swap()
        #expect(announced(rig, since: both) == nil)
    }

    @Test func aReplacedSideIsAnnouncedAgainOnlyWhenItsNextVideoIsReady() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        let both = rig.view.readySlots
        rig.view.replace(.b)
        let onlyA = rig.view.readySlots
        #expect(announced(rig, since: both) == nil, "a side that stops being ready says so in its slot")
        rig.model.pick(.b, url: try rig.userFile("c.mov"), isStaged: false)
        try await rig.waitForCalls(3)
        #expect(announced(rig, since: onlyA) == nil)
        rig.complete(call: 2)
        try await rig.waitFor(.b, .ready)
        #expect(announced(rig, since: onlyA) == readyText(Copy.compareVideoB))
    }

    @Test func twoSidesReadyInOneUpdateShareOneAnnouncement() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let empty = rig.view.readySlots
        try await rig.finishBoth()
        // Two posts in a row would cut the first one off.
        #expect(announced(rig, since: empty)
            == [readyText(Copy.compareVideoA), readyText(Copy.compareVideoB)].joined(separator: ". "))
    }

    // MARK: Replace, swap, close, scene

    @Test func replaceEmptiesOneSideOnly() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        rig.model.playback.play()
        rig.view.replace(.a)
        #expect(rig.model.slotState(.a) == .empty)
        #expect(rig.model.slotState(.b) == .ready)
        #expect(!rig.model.playback.isPlaying)
        #expect(rig.view.transport == nil)
        await rig.drain()
        #expect(rig.workspaceFiles == ["b.mov"])
    }

    @Test func recoverOnAFailedSideEmptiesIt() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.analyzer.fail(ScreenBoom(), call: 0)
        try await rig.wait("A failed") { if case .failed = rig.model.slotState(.a) { true } else { false } }
        let slot = try #require(rig.view.slotView(.a))
        slot.onRecover()
        #expect(rig.model.slotState(.a) == .empty)
    }

    @Test func swapExchangesTheSides() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        let (first, second) = (rig.vm(.a), rig.vm(.b))
        rig.view.swap()
        #expect(rig.vm(.a) === second && rig.vm(.b) === first)
        #expect(rig.view.pane(.a)?.playback === second.playback)
        #expect(rig.view.pane(.a)?.name == Copy.compareVideoA, "the name belongs to the position")
        #expect(rig.view.transport?.markersA.count == 3)
        #expect(rig.model.playback.isActive)
    }

    @Test func closeAsksOnlyWhileSomethingIsRunning() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        #expect(!rig.view.closeNeedsConfirmation)
        rig.view.requestClose()
        #expect(rig.closes == 1)
        try await rig.startBoth()
        #expect(rig.view.closeNeedsConfirmation)
        rig.view.requestClose()
        #expect(rig.closes == 1, "asks first")
        rig.complete(call: 0)
        try await rig.waitForCalls(2)
        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        try await rig.waitFor(.a, .ready)
        #expect(!rig.view.closeNeedsConfirmation)
        rig.view.requestClose()
        #expect(rig.closes == 2)
    }

    @Test(arguments: [ScenePhase.inactive, .background])
    func leavingActivePausesAndComingBackDoesNotResume(phase: ScenePhase) async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        rig.model.playback.play()
        rig.view.scenePhaseChanged(phase)
        #expect(!rig.model.playback.isPlaying)
        rig.view.scenePhaseChanged(.active)
        #expect(!rig.model.playback.isPlaying)
    }

    @Test func aPhotosExportCountsAsBusyAndFollowsItsSlot() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let slot = try #require(rig.view.slotView(.a))
        slot.onLoadingChange(true)
        #expect(rig.model.isLoadingPhoto)
        #expect(rig.model.isBusy)
        #expect(rig.view.closeNeedsConfirmation)
        rig.view.swap()
        #expect(rig.model.isBusy)
        slot.onLoadingChange(false)  // the same slot, now on the other side
        #expect(!rig.model.isLoadingPhoto)
        #expect(!rig.model.isBusy)
    }

    @Test func aSlotsPickLandsInThatSlotEvenAfterASwap() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let slot = try #require(rig.view.slotView(.a))
        let original = rig.vm(.a)
        rig.view.swap()
        slot.onPick(try rig.userFile("late.mov"), false)
        try await rig.waitForCalls(1)
        #expect(original.phase.isBusy)
        #expect(rig.vm(.b) === original)
        #expect(rig.model.slotState(.a) == .empty)
        rig.model.close()
        await rig.drain()
    }

    @Test func aStagedPickThroughTheSlotIsDiscardedOnceImported() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let staged = try rig.stagedFile()
        rig.view.slotView(.a)?.onPick(staged, true)
        try await rig.waitForCalls(1)
        rig.view.phaseDidChange(.a)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(rig.workspaceFiles.count == 1)
    }
}

extension ScreenRig {
    /// Automatic pick made, but a second person can be chosen.
    static func ambiguousChosen(_ url: URL) -> AnalysisSession {
        PersonScenes.session(PersonScenes.chosenCandidates, url: url)
    }
}

// MARK: Wiring

@MainActor
@Suite("Compare wiring", .timeLimit(.minutes(1)))
struct CompareWiringTests {
    private func presenter(_ rig: ScreenRig) -> ComparePresenter { ComparePresenter(factory: { rig.model }) }

    private func importView(_ compare: ComparePresenter?) -> ImportView {
        ImportView(store: FakeImporter(), onPick: { _, _ in }, compare: compare)
    }

    @Test func theButtonShowsOnlyWhenComparingIsAvailable() throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        #expect(!importView(nil).showsCompareButton)
        #expect(!importView(ComparePresenter(factory: nil)).showsCompareButton)
        #expect(!ImportView(store: FakeImporter(), onPick: { _, _ in }).showsCompareButton)
        let view = importView(presenter(rig))
        #expect(view.showsCompareButton)
        #expect(view.compareLabel == Copy.compareButton)
        #expect(view.compareHint == Copy.compareButtonHint)
    }

    @Test func theButtonOpensTheCover() throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let compare = presenter(rig)
        importView(compare).openCompare()
        #expect(compare.isPresented)
        #expect(compare.model === rig.model)
        _ = try renderedSize(importView(compare), width: 390)
    }

    private func root(_ rig: ScreenRig, makeCompare: ComparePresenter.Factory?) -> (RootView, AnalysisViewModel) {
        let viewModel = AnalysisViewModel(analyzer: FakeAnalyzer(), importer: rig.importer)
        return (RootView(viewModel: viewModel, store: rig.importer, makeCompare: makeCompare), viewModel)
    }

    @Test func rootViewOffersCompareOnlyWithAFactory() throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        #expect(!root(rig, makeCompare: nil).0.compare.isAvailable)
        #expect(root(rig, makeCompare: { rig.model }).0.compare.isAvailable)
        #expect(RootView().compare.isAvailable, "production wiring")
    }

    @Test func aBusyComparisonKeepsTheScreenAwake() {
        #expect(RootView.busy(phase: .idle, isLoadingPhoto: false, recorderBusy: false, compareBusy: true))
        #expect(!RootView.busy(phase: .idle, isLoadingPhoto: false, recorderBusy: false, compareBusy: false))
        #expect(!RootView.busy(phase: .idle, isLoadingPhoto: false, recorderBusy: false))
    }

    @Test func scenePhaseReachesTheComparison() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let (root, _) = root(rig, makeCompare: { rig.model })
        root.compare.open()
        try #require(root.compare.model === rig.model)
        rig.model.pick(.a, url: try rig.userFile("a.mov"), isStaged: false)
        try await rig.waitForCalls(1)
        root.scenePhaseChanged(.background)
        root.scenePhaseChanged(.active)
        rig.analyzer.fail(ScreenBoom(), call: 0)
        try await rig.wait("an interrupted side") { rig.model.slotState(.a) == .interrupted(canRetry: true) }
    }

    @Test func scenePhaseStillReachesTheSingleVideoFlow() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let analyzer = FakeAnalyzer()
        let viewModel = AnalysisViewModel(analyzer: analyzer, importer: rig.importer)
        let root = RootView(viewModel: viewModel, store: rig.importer)
        viewModel.importVideo(from: try rig.userFile("s.mov"))
        await analyzer.waitForCalls(1)
        root.scenePhaseChanged(.background)
        root.scenePhaseChanged(.active)
        analyzer.fail(ScreenBoom())
        await waitForPhase(viewModel, "interrupted") { $0 == .interrupted }
        viewModel.reset()
        await viewModel.waitForInFlightWork()
    }
}
