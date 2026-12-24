import Foundation
import Observation
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Compare, task E4 (C12, C15): `CompareModel` and `ComparePresenter`.

private struct KeepVideos: HistorySettings { var keepVideos: Bool }
private struct Boom: Error {}

/// A `CompareModel` over a REAL importer in a temp directory, one `FakeAnalyzer` behind the serial queue and a
/// `FakePlayer` per view model. Calls of the analyzer are in the order the inner runs start.
@MainActor
private final class Rig {
    let base: URL
    let importer: VideoImporter
    let analyzer = FakeAnalyzer()
    let history = FakeHistory()
    private(set) var model: CompareModel!
    private var made = 0

    init(keepVideos: Bool = false) throws {
        base = try Fixtures.tempDirectory()
        importer = VideoImporter(baseDirectory: base)
        let history = history
        let importer = importer
        model = CompareModel(serial: SerialVideoAnalyzer(analyzer), store: importer) { [unowned self] serial in
            made += 1
            let markers = PlaybackScenarios.markers(count: made + 1)
            let timeline = OverlayTimeline(
                frames: (0..<300).map { PlaybackScenarios.normalFrame(time: Double($0) / 30) }, markers: markers,
                timeOffset: 0, viewCaveat: false)
            let player = FakePlayer()
            player.echoesSynchronously = true
            player.durationFallback = 10
            return AnalysisViewModel(
                analyzer: serial, importer: importer,
                playback: PlaybackModel(player: player, buildTimeline: { _ in .ready(timeline) }),
                history: history, historySettings: KeepVideos(keepVideos: keepVideos),
                thumbnails: FakeFrameImageProvider())
        }
    }

    func clean() { try? FileManager.default.removeItem(at: base) }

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
        let items = FileManager.default.enumerator(at: importer.workspaceDirectory, includingPropertiesForKeys: [.isRegularFileKey])
        var out: [String] = []
        while let url = items?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out.append(url.lastPathComponent)
            }
        }
        return out.sorted()
    }

    func wait(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, until predicate: () -> Bool) async throws {
        while !predicate() {
            let shot = OneShot()
            withObservationTracking { _ = predicate() } onChange: { shot.fire(true) }
            if predicate() { return }
            try #require(await awaitShot(shot, what, timeout: .seconds(3), sourceLocation: sourceLocation))
        }
    }

    func waitFor(_ side: CompareSide, _ state: CompareSlotState, sourceLocation: SourceLocation = #_sourceLocation) async throws {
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

    func complete(call: Int) {
        analyzer.complete(Fixtures.session(url: analyzer.urls[call]), call: call)
    }

    /// Both sides in results, playback ready.
    func finishBoth() async throws {
        try await startBoth()
        complete(call: 0)
        try await waitForCalls(2)
        complete(call: 1)
        try await waitFor(.a, .ready)
        try await waitFor(.b, .ready)
        for side in CompareSide.allCases {
            try #require(await waitForPlayback(vm(side).playback, "ready") { $0.isReady })
        }
    }

    /// Lets every run, deletion and history write of these view models finish.
    func drain(_ viewModels: [AnalysisViewModel]) async {
        for vm in viewModels { await vm.waitForInFlightWork() }
    }

    var viewModels: [AnalysisViewModel] { [vm(.a), vm(.b)] }
}

@MainActor
@Suite("Compare model", .timeLimit(.minutes(1)))
struct CompareModelTests {
    @Test func startsEmptyWithTwoSeparateViewModels() throws {
        let rig = try Rig()
        defer { rig.clean() }
        #expect(rig.vm(.a) !== rig.vm(.b))
        #expect(rig.model.slotState(.a) == .empty)
        #expect(rig.model.slotState(.b) == .empty)
        #expect(!rig.model.canCompare)
        #expect(!rig.model.isBusy)
    }

    @Test func secondSideShowsWaitingThenAnalyzingAndOnlyOneAnalysisRuns() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        #expect(rig.model.slotState(.a) == .analyzing(0))
        #expect(rig.analyzer.callCount == 1)
        #expect(rig.model.isBusy)
        #expect(!rig.model.canCompare)

        rig.analyzer.send(0.5, call: 0)
        try await rig.waitFor(.a, .analyzing(0.5))
        #expect(rig.model.slotState(.b) == .waiting)

        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        try await rig.waitForCalls(2)
        try await rig.waitFor(.b, .analyzing(0))
        #expect(rig.model.isBusy)
        #expect(!rig.model.canCompare, "one side ready is not enough")
        rig.analyzer.send(0.25, call: 1)
        try await rig.waitFor(.b, .analyzing(0.25))

        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        #expect(rig.model.canCompare)
        #expect(!rig.model.isBusy)
    }

    @Test func oneSidesFailureNeverTouchesTheOther() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.analyzer.fail(Boom(), call: 0)
        try await rig.wait("A failed") { if case .failed = rig.model.slotState(.a) { true } else { false } }
        try await rig.waitForCalls(2)
        try await rig.waitFor(.b, .analyzing(0))
        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        guard case .failed = rig.model.slotState(.a) else {
            Issue.record("A lost its failure: \(rig.model.slotState(.a))")
            return
        }
        #expect(!rig.model.canCompare)
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == ["b.mov"], "only B's working copy is left")
    }

    @Test func cancelWhileWaitingThenAnalyzeAgain() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.vm(.b).cancel()
        #expect(rig.model.slotState(.b) == .cancelled(canRetry: true))
        #expect(rig.model.slotState(.a) == .analyzing(0))
        await rig.drain([rig.vm(.b)])
        #expect(rig.analyzer.callCount == 1, "the cancelled side never reached the analyzer")

        rig.vm(.b).retry()
        try await rig.waitFor(.b, .waiting)
        rig.complete(call: 0)
        try await rig.waitForCalls(2)
        try await rig.waitFor(.b, .analyzing(0))
        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        #expect(rig.model.canCompare)
    }

    // MARK: Staged files

    @Test func theStagedFileGoesOnceTheSideHasLeftImporting() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        let staged = try rig.stagedFile()
        rig.model.pick(.a, url: staged, isStaged: true)
        rig.model.phaseDidChange(.a)
        #expect(rig.vm(.a).phase == .importing)
        #expect(FileManager.default.fileExists(atPath: staged.path), "kept while the copy may still be running")
        try await rig.waitForCalls(1)
        rig.model.phaseDidChange(.a)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(rig.workspaceFiles.count == 1, "the working copy stays")
    }

    @Test func pickingAgainBeforeAnyPhaseChangeDoesNotLeakTheFirstStagedFile() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        let first = try rig.stagedFile()
        let second = try rig.stagedFile()
        rig.model.pick(.a, url: first, isStaged: true)
        rig.model.pick(.a, url: second, isStaged: true)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        rig.model.close()
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == [])
    }

    @Test func aFileThatIsNotStagedIsNeverDeleted() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        let mine = try rig.userFile("mine.mov")
        rig.model.pick(.a, url: mine, isStaged: false)
        try await rig.waitForCalls(1)
        rig.model.phaseDidChange(.a)
        rig.model.pick(.a, url: mine, isStaged: false)
        rig.model.replace(.a)
        rig.model.close()
        await rig.drain(rig.viewModels)
        #expect(FileManager.default.fileExists(atPath: mine.path))
        #expect(rig.workspaceFiles == [])
    }

    // MARK: Replace

    @Test func replaceWhileImportingLeavesNoFile() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.model.pick(.a, url: try rig.stagedFile(), isStaged: true)
        rig.model.replace(.a)
        #expect(rig.model.slotState(.a) == .empty)
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == [])
    }

    @Test func replaceWhileAnalyzingHandsTheTurnToTheOtherSide() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth(stagedA: rig.stagedFile())
        rig.model.replace(.a)
        #expect(rig.model.slotState(.a) == .empty)
        try await rig.waitForCalls(2)
        try await rig.waitFor(.b, .analyzing(0))
        await rig.drain([rig.vm(.a)])
        #expect(rig.workspaceFiles == ["b.mov"])
    }

    @Test func replaceWhileWaitingLeavesTheRunningSideAlone() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth(stagedB: rig.stagedFile())
        rig.model.replace(.b)
        #expect(rig.model.slotState(.b) == .empty)
        await rig.drain([rig.vm(.b)])
        #expect(rig.model.slotState(.a) == .analyzing(0))
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        #expect(rig.analyzer.callCount == 1)
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == ["a.mov"])
    }

    @Test func replaceAFailedSideEmptiesIt() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.model.pick(.a, url: try rig.userFile("a.mov"), isStaged: false)
        try await rig.waitForCalls(1)
        rig.analyzer.fail(Boom(), call: 0)
        await rig.drain([rig.vm(.a)])
        rig.model.replace(.a)
        #expect(rig.model.slotState(.a) == .empty)
    }

    @Test func replaceAFinishedSideReleasesItsVideoAndStopsPlayback() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.model.playback.activate()
        rig.model.playback.play()
        try #require(rig.model.playback.isPlaying)
        rig.model.replace(.a)
        #expect(rig.model.slotState(.a) == .empty)
        #expect(rig.model.slotState(.b) == .ready)
        #expect(!rig.model.canCompare)
        #expect(!rig.model.playback.isPlaying)
        #expect(!rig.model.playback.canControl)
        #expect(!rig.vm(.b).playback.isPlaying)
        #expect(rig.player(.a).calls.contains(.tearDown))
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == ["b.mov"])
    }

    // MARK: Swap

    @Test func swapWhileOneAnalyzesAndOneWaitsMovesWholeSlots() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        let (first, second) = (rig.vm(.a), rig.vm(.b))
        rig.model.swapSides()
        #expect(rig.vm(.a) === second)
        #expect(rig.vm(.b) === first)
        #expect(rig.model.slotState(.a) == .waiting)
        #expect(rig.model.slotState(.b) == .analyzing(0))

        rig.complete(call: 0)
        try await rig.waitFor(.b, .ready)
        try await rig.waitForCalls(2)
        try await rig.waitFor(.a, .analyzing(0))  // the waiting flag followed its view model
    }

    @Test func swapMovesTheStagedFileWithItsSide() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        let staged = try rig.stagedFile()
        rig.model.pick(.a, url: staged, isStaged: true)
        try await rig.waitForCalls(1)
        rig.model.swapSides()
        rig.model.phaseDidChange(.b)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func swapRebuildsPlaybackFromTheNewSides() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        let old = rig.model.playback
        old.activate()
        old.play()
        let countA = old.repNumbers(.a)
        let countB = old.repNumbers(.b)
        try #require(!countA.isEmpty && countA != countB)

        rig.model.swapSides()
        #expect(rig.model.playback !== old)
        #expect(!old.isPlaying)
        #expect(!rig.vm(.a).playback.isPlaying && !rig.vm(.b).playback.isPlaying)
        rig.model.playback.activate()
        #expect(rig.model.playback.repNumbers(.a) == countB)
        #expect(rig.model.playback.repNumbers(.b) == countA)
        rig.model.playback.play()
        #expect(rig.model.playback.isPlaying)
        #expect(rig.vm(.a).playback.isPlaying && rig.vm(.b).playback.isPlaying)
    }

    // MARK: Close

    @Test func closeWhileImportingLeavesNoFile() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.model.pick(.a, url: try rig.stagedFile(), isStaged: true)
        rig.model.pick(.b, url: try rig.stagedFile(), isStaged: true)
        rig.model.close()
        #expect(!rig.model.isBusy)
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == [])
        #expect(rig.analyzer.callCount == 0)
    }

    @Test func closeWhileOneAnalyzesAndOneWaitsNeverStartsTheSecond() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth(stagedA: rig.stagedFile(), stagedB: rig.stagedFile())
        rig.model.close()
        await rig.analyzer.waitForCancellation(call: 0)
        await rig.drain(rig.viewModels)
        #expect(rig.analyzer.callCount == 1)
        #expect(rig.model.slotState(.a) == .empty && rig.model.slotState(.b) == .empty)
        #expect(rig.workspaceFiles == [])
        #expect(rig.history.saves.isEmpty)
    }

    @Test func closeFromResultsTearsDownBothPlayersAndLeavesNoFile() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        weak var weakPlayback: ComparePlaybackModel?
        weakPlayback = rig.model.playback
        rig.model.playback.activate()
        rig.model.playback.play()
        rig.model.close()
        #expect(weakPlayback?.isPlaying != true)
        for side in CompareSide.allCases {
            #expect(rig.player(side).calls.contains(.tearDown))
            #expect(rig.vm(side).playback.onTimeUpdate == nil && rig.vm(side).playback.onStateChange == nil)
            #expect(rig.model.slotState(side) == .empty)
        }
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == [])
    }

    @Test func historyGetsOneEntryPerSideAndItsWriteOutlivesClose() async throws {
        let rig = try Rig(keepVideos: true)
        defer { rig.clean() }
        rig.history.gateSaves()
        try await rig.finishBoth()
        let viewModels = rig.viewModels
        rig.model.close()
        rig.history.openSaves()
        await rig.drain(viewModels)
        #expect(rig.history.saves.count == 2)
        #expect(rig.history.updates.isEmpty)
        #expect(Set(rig.history.saves.compactMap { $0.videoSource?.lastPathComponent }) == ["a.mov", "b.mov"])
        #expect(rig.history.saves.filter { !$0.videoSourceExisted }.isEmpty)
        #expect(rig.workspaceFiles == [])
    }

    @Test func backgroundingReachesBothSides() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.model.scenePhaseChanged(.background)
        rig.analyzer.fail(Boom(), call: 0)
        try await rig.waitFor(.a, .interrupted(canRetry: true))
        try await rig.waitForCalls(2)
        rig.analyzer.fail(Boom(), call: 1)
        try await rig.waitFor(.b, .interrupted(canRetry: true))
        rig.model.scenePhaseChanged(.active)
        #expect(rig.vm(.a).pauseGate.isOpen && rig.vm(.b).pauseGate.isOpen)
    }

    // MARK: Cases found while implementing

    /// Cancelled runs can report the end of their wait after the newest run has queued (they end on other threads).
    @Test func cancellingAndStartingAgainAtOnceStillShowsWaiting() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        for round in 0..<60 {
            for _ in 0..<10 {
                rig.vm(.b).cancel()
                rig.vm(.b).retry()
            }
            // Long enough for every cancelled run to have reported.
            try await Task.sleep(for: .milliseconds(5))
            try await rig.waitFor(.b, .waiting)
            try #require(rig.model.slotState(.b) == .waiting, "round \(round)")
        }
        rig.complete(call: 0)
        try await rig.waitForCalls(2)
        try await rig.waitFor(.b, .analyzing(0))
        #expect(rig.analyzer.callCount == 2)
    }

    /// "Change person" pauses only its own player: the other side must not play on behind the picker.
    @Test func changingThePersonOnOneSidePausesBothAndKeepsTheAlignment() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.analyzer.complete(PersonScenes.session(PersonScenes.chosenCandidates, url: rig.analyzer.urls[0]), call: 0)
        try await rig.waitForCalls(2)
        rig.complete(call: 1)
        try await rig.wait("both sides") { rig.model.canCompare }
        let playback = rig.model.playback
        playback.activate()
        try await rig.wait("the transport") { playback.canControl }
        playback.setAlignment(.reps(a: 2, b: 1))
        playback.play()
        try #require(playback.isPlaying)

        try #require(rig.vm(.a).canChangePerson)
        rig.vm(.a).changePerson()
        rig.model.phaseDidChange(.a)
        #expect(rig.model.slotState(.a) == .choosingPerson && !rig.model.canCompare)
        #expect(!playback.isPlaying && !rig.vm(.b).playback.isPlaying)

        guard case .choosingPerson(let session, _) = rig.vm(.a).phase else { return }
        rig.vm(.a).choosePerson(try #require(session.selection.pickableTracks().last))
        await rig.vm(.a).waitForInFlightWork()
        rig.model.phaseDidChange(.a)
        await rig.vm(.a).playback.waitForPendingBuild()
        playback.activate()  // the screen does so whenever both sides have results
        #expect(rig.model.canCompare && playback.canControl)
        #expect(playback.alignment == .reps(a: 2, b: 1))
    }

    @Test func pickingAnotherVideoOverResultsStopsPlayback() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.model.playback.activate()
        rig.model.playback.play()
        rig.model.pick(.a, url: try rig.userFile("c.mov"), isStaged: false)
        #expect(!rig.model.playback.isPlaying && !rig.vm(.b).playback.isPlaying)
        #expect(!rig.model.playback.canControl)
    }

    @Test func swapKeepsAnActiveTransportConnected() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.model.swapSides()
        #expect(!rig.model.playback.canControl, "never activated")
        rig.model.playback.activate()
        rig.model.swapSides()
        #expect(rig.model.playback.canControl)
    }

    @Test func backgroundingPausesTheTransport() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.model.playback.activate()
        rig.model.playback.play()
        rig.model.scenePhaseChanged(.inactive)
        #expect(rig.model.playback.isPlaying)
        rig.model.scenePhaseChanged(.background)
        #expect(!rig.model.playback.isPlaying)
        rig.model.scenePhaseChanged(.active)
    }
}

@MainActor
@Suite("Compare presenter", .timeLimit(.minutes(1)))
struct ComparePresenterTests {
    @Test func withoutAFactoryNothingOpens() {
        let presenter = ComparePresenter(factory: nil)
        #expect(!presenter.isAvailable)
        presenter.open()
        presenter.isPresented = true
        #expect(presenter.model == nil && !presenter.isPresented && !presenter.isBusy)
        presenter.dismiss()
        presenter.scenePhaseChanged(.background)
    }

    @Test func openBuildsOnceAndDismissClosesTheModel() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        var built = 0
        let model: CompareModel = rig.model
        let presenter = ComparePresenter(factory: {
            built += 1
            return model
        })
        #expect(presenter.isAvailable && !presenter.isPresented && built == 0)
        presenter.open()
        presenter.open()
        #expect(built == 1 && presenter.isPresented && presenter.model === model)
        #expect(!presenter.isBusy)

        try await rig.startBoth()
        #expect(presenter.isBusy)
        presenter.scenePhaseChanged(.background)
        #expect(!rig.vm(.a).pauseGate.isOpen && !rig.vm(.b).pauseGate.isOpen)
        presenter.scenePhaseChanged(.active)

        presenter.isPresented = false
        #expect(presenter.model == nil && !presenter.isPresented && !presenter.isBusy)
        #expect(model.slotState(.a) == .empty && model.slotState(.b) == .empty)
        await rig.drain(rig.viewModels)
        #expect(rig.workspaceFiles == [])
        presenter.isPresented = true
        #expect(built == 2)
    }

    /// The real wiring, held at the shared pause gate before any Vision call.
    @Test func theLiveFactorySharesOneQueueAndTheAppsPauseGate() async throws {
        let base = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let clip = try await TinyVideoWriter.write(frameCount: 75)
        defer { try? FileManager.default.removeItem(at: clip) }
        let gate = PauseGate()
        let factory = ComparePresenter.liveFactory(
            importer: VideoImporter(baseDirectory: base), history: nil, historySettings: KeepVideosOff(),
            pauseGate: gate)
        let presenter = ComparePresenter(factory: factory)
        presenter.open()
        let model = try #require(presenter.model)
        #expect(model.viewModel(.a).pauseGate === gate && model.viewModel(.b).pauseGate === gate)

        presenter.scenePhaseChanged(.background)
        #expect(!gate.isOpen)
        model.pick(.a, url: clip, isStaged: false)
        try #require(await waitForPhase(model.viewModel(.a), "A processing") { $0.progressValue != nil })
        model.pick(.b, url: clip, isStaged: false)
        try #require(await waitForPhase(model.viewModel(.b), "B processing") { $0.progressValue != nil })
        for _ in 0..<300 where model.slotState(.b) != .waiting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.slotState(.b) == .waiting)
        #expect(model.slotState(.a) == .analyzing(0))

        let viewModels = [model.viewModel(.a), model.viewModel(.b)]
        presenter.dismiss()
        gate.open()
        for vm in viewModels { await vm.waitForInFlightWork() }

        // A second presentation has its own models.
        presenter.open()
        #expect(presenter.model !== model)
        presenter.dismiss()
    }
}
