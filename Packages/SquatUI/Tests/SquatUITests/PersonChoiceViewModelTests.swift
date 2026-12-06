import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P5: AnalysisViewModel routing to the person picker, `changePerson()`, `choosePerson(_:)`,
// `dismissChoice()`, and their playback.
//
// CONTRACT
//  Routing
//   * Analysis finishing with `selection.status == .ambiguous` AND `selection.pickableTracks().count >= 2`
//     -> `.needsPersonChoice(session)` = `.choosingPerson(session, returnTo: nil)`. Playback is NOT loaded while
//     the picker is shown for an ambiguous run (player idle, no build) -- it loads on pick or dismiss.
//   * Anything else -> `.finished` exactly as before (including ambiguous with < 2 pickable).
//  `canChangePerson`: true only in `.results` whose session has >= 2 pickable tracks.
//  `changePerson()`: only when `canChangePerson`; pauses playback, then `.changePerson`
//     -> `.choosingPerson(s, returnTo: s)`. Otherwise a no-op (no phase change, no player call).
//  `choosePerson(id)`: only in `.choosingPerson` and only for an id in `selection.pickableTracks()` (no-op otherwise). Runs the injected
//     `reanalyze(session, .track(id))` seam (default `AnalysisViewModel.reanalyze` = P2
//     `PosePipeline.report(from:selection:choice:analyzer:)` with `SquatAnalyzer(configuration:
//     session.analyzerConfiguration)`) OFF the main actor; NEVER calls the `VideoAnalyzing` service again.
//     On completion: `.finished(AnalysisSession(same videoURL/candidates/selection/analyzerConfiguration,
//     choice: .track(id), report: <re-run report>))`.
//   * `isRechoosing` is true from the call until the re-run's result is applied or discarded; meanwhile the phase
//     stays `.choosingPerson` and is not busy.
//   * Supersession: a second `choosePerson` wins (the first result is discarded); `reset()`, a new import and
//     `dismissChoice()` discard an in-flight re-run (and clear `isRechoosing`).
//  `dismissChoice()`: `.dismissChoice` -> `.results(returnTo ?? session)`. No-op outside the picker.
//  Playback
//   * pick after an ambiguous run: `playback.load(session: new)` (as `.finished` does).
//   * pick after "Change person": `playback.replaceSession(new)` (no second `player.load`).
//   * dismiss after an ambiguous run: `playback.load(session: ambiguous)`.
//   * dismiss after "Change person": playback untouched (no player call, no build).
//  Working copy: kept through change / choose / dismiss; discarded on reset (after the player teardown), new
//     import, failure -- as before.
//  Sameness: from results, choosing the same person again gives a report equal to the current one, apart from
//     `diagnostics.processingTime`.
// FAILING FIRST: the stubs do nothing (no routing, no-op methods, `canChangePerson == false`, sentinel
// `AnalysisViewModel.reanalyze`).

private func choiceTimeline(offset: TimeInterval, markers: Int = 1) -> OverlayTimeline {
    OverlayTimeline(
        frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) },
        markers: (0..<markers).map {
            RepMarker(repNumber: $0 + 1, bottomTime: 1 + Double($0), startTime: nil, endTime: nil, kind: .depthMet)
        },
        timeOffset: offset)
}

/// `a == b` without Swift Testing's operand dump (synthetic sessions print thousands of lines on failure).
func same<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }

private func briefSession(_ s: AnalysisSession) -> String {
    "\(s.videoURL.lastPathComponent), \(s.selection.status), choice \(s.choice), \(s.report.analysis.reps.count) reps, frameCount \(s.report.diagnostics.frameCount)"
}

extension Phase {
    /// A one-line description for failure messages (the full phase prints the whole candidate set).
    var brief: String {
        switch self {
        case .results(let s): "results(\(briefSession(s)))"
        case let .choosingPerson(s, r): "choosingPerson(\(briefSession(s)), returnTo: \(r.map(briefSession) ?? "nil"))"
        default: "\(self)"
        }
    }
}

@MainActor
@Suite("AnalysisViewModel person choice", .timeLimit(.minutes(1)))
struct PersonChoiceViewModelTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")
    /// Build call i returns `timelines[i]` (distinct, so a rebuild is observable).
    let timelines = (0..<4).map { choiceTimeline(offset: 0.25 * Double($0 + 1), markers: $0 + 1) }

    struct Rig {
        let vm: AnalysisViewModel
        let analyzer: FakeAnalyzer
        let importer: OrderRecordingImporter
        let player: FakePlayer
        let builds: BuildProbe
        let reruns: ReanalyzeProbe
        let recorder: OrderRecorder
        let playback: PlaybackModel
    }

    func make(reruns: ReanalyzeProbe = ReanalyzeProbe()) -> Rig {
        let recorder = OrderRecorder()
        let analyzer = FakeAnalyzer()
        let importer = OrderRecordingImporter(recorder: recorder)
        let player = FakePlayer(recorder: recorder)
        var results: [Int: OverlayBuildResult] = [:]
        for (i, t) in timelines.enumerated() { results[i] = .ready(t) }
        let builds = BuildProbe(.ready(timelines[0]), results: results)
        let playback = PlaybackModel(player: player, buildTimeline: builds.closure)
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer, playback: playback, reanalyze: reruns.closure)
        return Rig(
            vm: vm, analyzer: analyzer, importer: importer, player: player, builds: builds, reruns: reruns,
            recorder: recorder, playback: playback)
    }

    // MARK: Scenes

    /// `.ambiguous` with 2 pickable tracks (left, right). Verified, so a wrong fixture fails loudly.
    func ambiguousSession(url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws -> (AnalysisSession, [TrackID]) {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: url)
        try #require(s.selection.status == .ambiguous, "setup: the scene must be ambiguous", sourceLocation: sourceLocation)
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == 2, "setup: two pickable people; got \(pickable)", sourceLocation: sourceLocation)
        return (s, pickable)
    }

    /// `.chosen` with 2 pickable tracks (the auto choice is one of them).
    func chosenSession(url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws -> (AnalysisSession, [TrackID]) {
        let s = PersonScenes.session(PersonScenes.chosenCandidates, url: url)
        try #require(s.selection.status == .chosen, "setup: the scene must be chosen", sourceLocation: sourceLocation)
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == 2, "setup: two pickable people; got \(pickable)", sourceLocation: sourceLocation)
        try #require(s.selection.autoChoice.map { pickable.contains($0) } == true, sourceLocation: sourceLocation)
        return (s, pickable)
    }

    /// What `choosePerson(id)` must apply for `session` when the re-run returns `report`.
    func rechosen(_ session: AnalysisSession, _ id: TrackID, report: PipelineReport) -> AnalysisSession {
        AnalysisSession(
            videoURL: session.videoURL, candidates: session.candidates, selection: session.selection,
            choice: .track(id), report: report, analyzerConfiguration: session.analyzerConfiguration)
    }

    /// Import -> analyzer completes with `session` (call `call`).
    func finishAnalysis(_ rig: Rig, with session: AnalysisSession, call: Int = 0) async {
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(call + 1)
        rig.analyzer.complete(session, call: call)
    }

    func reachPicker(_ rig: Rig, with session: AnalysisSession, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await finishAnalysis(rig, with: session)
        let ok = await waitForPhase(rig.vm, "person picker", sourceLocation: sourceLocation) { $0.isChoosingPerson || $0.resultsSession != nil }
        try #require(ok && same(rig.vm.phase, .choosingPerson(session, returnTo: nil)),
                     "an ambiguous run with 2 pickable people must open the picker; got \(rig.vm.phase.brief)",
                     sourceLocation: sourceLocation)
    }

    /// Results for `session` with playback ready (build call 0).
    func reachResults(_ rig: Rig, with session: AnalysisSession, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await finishAnalysis(rig, with: session)
        let ok = await waitForPhase(rig.vm, "results", sourceLocation: sourceLocation) { $0.resultsSession != nil || $0.isChoosingPerson }
        try #require(ok && same(rig.vm.phase, .results(session)), "got \(rig.vm.phase.brief)", sourceLocation: sourceLocation)
        let ready = await waitForPlayback(rig.playback, "ready", sourceLocation: sourceLocation) { $0.isReady }
        try #require(ready, sourceLocation: sourceLocation)
    }

    func expectTearDownBeforeDiscard(_ rig: Rig, clip n: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        let discard = "importer.discard:clip-\(n).mov"
        let entries = rig.recorder.entries
        guard let d = entries.firstIndex(of: discard) else {
            Issue.record("expected \(discard) in \(entries)", sourceLocation: sourceLocation); return
        }
        #expect(entries[..<d].contains("player.tearDown"), "player.tearDown must come BEFORE \(discard); got \(entries)",
                sourceLocation: sourceLocation)
    }

    // MARK: Routing

    @Test func anAmbiguousRunWithTwoPickablePeopleOpensThePicker() async throws {
        let rig = make()
        let (amb, _) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)
        #expect(same(rig.vm.phase.choiceReturnTo, .some(nil)), "reached from a run: returnTo nil")
        #expect(!rig.vm.phase.isBusy, "the picker is not busy")
        #expect(!rig.vm.isRechoosing)
        #expect(!rig.vm.canChangePerson, "no 'Change person' inside the picker")
        #expect(rig.analyzer.callCount == 1)
        #expect(rig.reruns.callCount == 0, "nothing is re-run until the user picks")
        #expect(rig.importer.inner.discarded.isEmpty, "the working copy is kept for the picker")
        await rig.vm.waitForInFlightWork()
        #expect(rig.player.loads.isEmpty, "no playback while picking after an ambiguous run; got \(rig.player.calls)")
        #expect(rig.builds.callCount == 0)
        #expect(rig.playback.state == .idle)
    }

    @Test func anAmbiguousRunWithFewerThanTwoPickablePeopleGoesToResults() async throws {
        let rig = make()
        let session = Fixtures.session(url: rig.importer.inner.copyURL(1), status: .ambiguous)
        try #require(session.selection.pickableTracks().isEmpty, "setup: nobody pickable")
        await finishAnalysis(rig, with: session)
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil || $0.isChoosingPerson }
        #expect(same(rig.vm.phase, .results(session)), "ambiguous with < 2 pickable shows results with the banner")
        #expect(!rig.vm.canChangePerson)
    }

    @Test func aChosenRunWithTwoPickablePeopleGoesToResultsAndOffersChangePerson() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (chosen, _) = try chosenSession(url: file)
        try await reachResults(rig, with: chosen)
        #expect(rig.vm.canChangePerson, "D14: 'Change person' whenever >= 2 pickable")
    }

    @Test func ambiguousResultsAfterDismissOfferChangePerson() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, _) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)
        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .results(amb)))
        #expect(rig.vm.canChangePerson, "ambiguous results with 2 pickable still offer 'Change person'")
        await rig.vm.waitForInFlightWork()
    }

    @Test func canChangePersonIsFalseWhileIdleOrProcessing() async {
        let rig = make()
        #expect(!rig.vm.canChangePerson)
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        #expect(!rig.vm.canChangePerson)
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
    }

    // MARK: changePerson()

    @Test func changePersonPausesAndOpensThePickerReturningToTheResults() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (chosen, _) = try chosenSession(url: file)
        try await reachResults(rig, with: chosen)
        rig.playback.play()
        try #require(rig.playback.isPlaying)
        let before = rig.player.calls

        rig.vm.changePerson()
        #expect(same(rig.vm.phase, .choosingPerson(chosen, returnTo: chosen)), "synchronous; got \(rig.vm.phase.brief)")
        #expect(!rig.playback.isPlaying, "playback pauses before the picker opens")
        #expect(Array(rig.player.calls.dropFirst(before.count)) == [.pause], "got \(rig.player.calls.dropFirst(before.count))")
        #expect(!rig.vm.canChangePerson)
        #expect(rig.reruns.callCount == 0)
        #expect(rig.analyzer.callCount == 1)
        #expect(rig.importer.inner.discarded.isEmpty)
    }

    @Test func changePersonWithFewerThanTwoPickablePeopleIsANoOp() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let session = Fixtures.session(url: file)
        try await reachResults(rig, with: session)
        rig.playback.play()
        let before = rig.player.calls
        rig.vm.changePerson()
        #expect(same(rig.vm.phase, .results(session)))
        #expect(rig.playback.isPlaying, "a no-op does not pause")
        #expect(rig.player.calls == before)
    }

    @Test func changePersonOutsideResultsIsANoOp() async throws {
        let rig = make()
        rig.vm.changePerson()
        #expect(same(rig.vm.phase, .idle))

        let (amb, _) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)
        rig.vm.changePerson()
        #expect(same(rig.vm.phase, .choosingPerson(amb, returnTo: nil)), "already choosing; got \(rig.vm.phase.brief)")
    }

    // MARK: choosePerson(_:)

    @Test func choosingAfterAnAmbiguousRunReRunsWithoutTheAnalyzerAndShowsTheChosenReport() async throws {
        let rig = make(reruns: ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)]))
        let (amb, pickable) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)
        let id = pickable[1]

        rig.vm.choosePerson(id)
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(same(rig.vm.phase, .results(rechosen(amb, id, report: PersonScenes.sentinelReport(1)))), "got \(rig.vm.phase.brief)")
        #expect(same(rig.reruns.sessions, [amb]), "the re-run gets the picker's session")
        #expect(rig.reruns.choices == [.track(id)])
        #expect(rig.reruns.onMainThread == [false], "the re-run must run off the main actor")
        #expect(rig.analyzer.callCount == 1, "no decode / Vision / analyzer-service call for a re-choice")
        #expect(!rig.vm.isRechoosing)
        #expect(rig.importer.inner.discarded.isEmpty)
        await rig.vm.waitForInFlightWork()
    }

    @Test func isRechoosingWhileTheReRunIsInFlightAndThePhaseStaysInThePicker() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)])
        reruns.gate(call: 0)
        let rig = make(reruns: reruns)
        let (amb, pickable) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)

        rig.vm.choosePerson(pickable[0])
        #expect(rig.vm.isRechoosing, "set synchronously so the picker disables its buttons")
        await reruns.waitForCalls(1)
        #expect(rig.vm.isRechoosing)
        #expect(same(rig.vm.phase, .choosingPerson(amb, returnTo: nil)), "the phase stays in the picker meanwhile")
        #expect(!rig.vm.phase.isBusy)

        reruns.open(call: 0)
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(!rig.vm.isRechoosing, "cleared when the result is applied")
        await rig.vm.waitForInFlightWork()
    }

    @Test func choosePersonOutsideThePickerIsANoOp() async throws {
        let rig = make()
        rig.vm.choosePerson(0)
        #expect(same(rig.vm.phase, .idle))
        #expect(!rig.vm.isRechoosing)

        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (chosen, pickable) = try chosenSession(url: file)
        try await reachResults(rig, with: chosen)
        rig.vm.choosePerson(pickable[1])
        #expect(!rig.vm.isRechoosing)
        await rig.vm.waitForInFlightWork()
        #expect(same(rig.vm.phase, .results(chosen)))
        #expect(rig.reruns.callCount == 0, "choosePerson is only valid in the picker")
    }

    @Test func choosingAnIdThatIsNotPickableIsANoOp() async throws {
        let rig = make()
        let (amb, pickable) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)
        let stranger = (pickable.max() ?? 0) + 100
        try #require(!amb.selection.pickableTracks().contains(stranger), "setup")

        rig.vm.choosePerson(stranger)
        #expect(!rig.vm.isRechoosing, "an id the picker never offered is ignored")
        await rig.vm.waitForInFlightWork()
        #expect(same(rig.vm.phase, .choosingPerson(amb, returnTo: nil)), "got \(rig.vm.phase.brief)")
        #expect(rig.reruns.callCount == 0, "no re-run for a non-pickable id")
        #expect(!rig.vm.isRechoosing)
    }

    @Test func aSecondChoiceSupersedesTheFirstEvenIfTheFirstFinishesFirst() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1), 1: PersonScenes.sentinelReport(2)])
        reruns.gate(call: 0)
        reruns.gate(call: 1)
        let rig = make(reruns: reruns)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, pickable) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)
        let winner = rechosen(amb, pickable[1], report: PersonScenes.sentinelReport(2))

        // Sequenced so the probe's call indices are deterministic (call 0 = first choice, call 1 = second).
        rig.vm.choosePerson(pickable[0])
        await reruns.waitForCalls(1)
        rig.vm.choosePerson(pickable[1])
        #expect(rig.vm.isRechoosing)
        await reruns.waitForCalls(2)
        #expect(reruns.choices == [.track(pickable[0]), .track(pickable[1])])
        reruns.open(call: 0)
        await reruns.waitForReturn(call: 0)
        reruns.open(call: 1)
        let ok = await waitForPhase(rig.vm, "the second choice's results") { $0 == .results(winner) }
        #expect(ok, "the second choice must win; got \(rig.vm.phase.brief)")
        await rig.vm.waitForInFlightWork()
        await rig.playback.waitForPendingBuild()
        #expect(same(rig.vm.phase, .results(winner)))
        #expect(!rig.vm.isRechoosing)
        #expect(same(rig.builds.sessions, [winner]), "playback is loaded only for the winner; got \(rig.builds.sessions.map(\.choice))")
        #expect(rig.player.loads == [file])
        #expect(rig.analyzer.callCount == 1)
    }

    @Test func aLateFirstResultAfterTheSecondChoiceCompletedIsDiscarded() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1), 1: PersonScenes.sentinelReport(2)])
        reruns.gate(call: 0)
        let rig = make(reruns: reruns)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, pickable) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)
        let winner = rechosen(amb, pickable[1], report: PersonScenes.sentinelReport(2))

        rig.vm.choosePerson(pickable[0])
        await reruns.waitForCalls(1)
        rig.vm.choosePerson(pickable[1])
        await waitForPhase(rig.vm, "the second choice's results") { $0.resultsSession != nil }
        #expect(same(rig.vm.phase, .results(winner)))
        await waitForPlayback(rig.playback, "ready") { $0.isReady }
        let calls = rig.player.calls

        reruns.open(call: 0)
        await rig.vm.waitForInFlightWork()
        await rig.playback.waitForPendingBuild()
        #expect(same(rig.vm.phase, .results(winner)), "a late first result must not replace the winner")
        #expect(rig.player.calls == calls, "nor touch the player; got \(rig.player.calls.dropFirst(calls.count))")
        #expect(same(rig.builds.sessions, [winner]), "nor rebuild the overlay; got \(rig.builds.sessions.map(\.choice))")
        #expect(!rig.vm.isRechoosing)
    }

    @Test func resetDuringTheReRunDiscardsItsResult() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)])
        reruns.gate(call: 0)
        let rig = make(reruns: reruns)
        let (amb, pickable) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)

        rig.vm.choosePerson(pickable[0])
        await reruns.waitForCalls(1)
        rig.vm.reset()
        #expect(same(rig.vm.phase, .idle))
        #expect(!rig.vm.isRechoosing, "reset discards the re-run")
        #expect(rig.importer.inner.discarded == [rig.importer.inner.copyURL(1)])
        expectTearDownBeforeDiscard(rig, clip: 1)

        reruns.open(call: 0)
        await reruns.waitForReturn(call: 0)
        await rig.vm.waitForInFlightWork()
        await rig.playback.waitForPendingBuild()
        #expect(same(rig.vm.phase, .idle), "got \(rig.vm.phase.brief)")
        #expect(rig.player.loads.isEmpty, "a discarded re-run must not load playback; got \(rig.player.calls)")
        #expect(rig.builds.callCount == 0)
        #expect(rig.playback.state == .idle)
        #expect(!rig.vm.isRechoosing)
    }

    @Test func dismissDuringTheReRunDiscardsItsResultEvenAfterReEnteringThePicker() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)])
        reruns.gate(call: 0)
        let rig = make(reruns: reruns)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, pickable) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)

        rig.vm.choosePerson(pickable[0])
        await reruns.waitForCalls(1)
        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .results(amb)), "dismiss returns to returnTo ?? session; got \(rig.vm.phase.brief)")
        #expect(!rig.vm.isRechoosing, "dismiss discards the re-run at once")

        // Back into the picker, now reached from results (returnTo != nil): the stale re-run must still be dropped.
        rig.vm.changePerson()
        try #require(same(rig.vm.phase, .choosingPerson(amb, returnTo: amb)), "got \(rig.vm.phase.brief)")
        reruns.open(call: 0)
        await reruns.waitForReturn(call: 0)
        await rig.vm.waitForInFlightWork()
        await rig.playback.waitForPendingBuild()
        #expect(same(rig.vm.phase, .choosingPerson(amb, returnTo: amb)),
                "the dismissed re-run must not be applied; got \(rig.vm.phase.brief)")
        #expect(!rig.vm.isRechoosing)
        #expect(same(rig.builds.sessions, [amb]), "only the dismiss load built a timeline; got \(rig.builds.sessions.map(\.choice))")
        #expect(rig.player.loads == [file])
    }

    @Test func aNewImportDuringTheReRunDiscardsItsResult() async throws {
        let reruns = ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)])
        reruns.gate(call: 0)
        let rig = make(reruns: reruns)
        let (amb, pickable) = try ambiguousSession(url: rig.importer.inner.copyURL(1))
        try await reachPicker(rig, with: amb)

        rig.vm.choosePerson(pickable[0])
        await reruns.waitForCalls(1)
        rig.vm.importVideo(from: picked)
        #expect(same(rig.vm.phase, .importing))
        #expect(!rig.vm.isRechoosing, "a new import discards the re-run")
        await rig.analyzer.waitForCalls(2)
        #expect(rig.importer.inner.discarded == [rig.importer.inner.copyURL(1)])

        // The stale re-run returns while the new run is processing: it must not end that run.
        reruns.open(call: 0)
        await reruns.waitForReturn(call: 0)
        let fresh = Fixtures.session(url: rig.importer.inner.copyURL(2), analysis: AnalysisResult(reps: [Fixtures.rep(.fail)]))
        rig.analyzer.complete(fresh, call: 1)
        let ok = await waitForPhase(rig.vm, "the new run's results") { $0 == .results(fresh) }
        #expect(ok, "got \(rig.vm.phase.brief)")
        await rig.vm.waitForInFlightWork()
        #expect(same(rig.vm.phase, .results(fresh)))
        #expect(!rig.vm.isRechoosing)
    }

    // MARK: dismissChoice()

    @Test func dismissAfterAnAmbiguousRunShowsItsResultsAndLoadsPlayback() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, _) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)

        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .results(amb)))
        let ok = await waitForPlayback(rig.playback, "ready") { $0.isReady }
        #expect(ok, "dismissing loads playback as ambiguous results would; got \(rig.playback.state)")
        #expect(rig.player.loads == [file])
        #expect(same(rig.builds.sessions, [amb]))
        #expect(rig.reruns.callCount == 0)
        #expect(rig.importer.inner.discarded.isEmpty)
    }

    @Test func dismissAfterChangePersonRestoresTheResultsAndLeavesPlaybackAlone() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (chosen, _) = try chosenSession(url: file)
        try await reachResults(rig, with: chosen)
        rig.vm.changePerson()
        try #require(same(rig.vm.phase, .choosingPerson(chosen, returnTo: chosen)), "got \(rig.vm.phase.brief)")
        let calls = rig.player.calls
        let state = rig.playback.state

        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .results(chosen)))
        await rig.vm.waitForInFlightWork()
        await rig.playback.waitForPendingBuild()
        #expect(rig.player.calls == calls, "same item, paused: no player call; got \(rig.player.calls.dropFirst(calls.count))")
        #expect(rig.builds.callCount == 1, "no rebuild")
        #expect(rig.playback.state == state)
        #expect(!rig.playback.isPlaying)
        #expect(rig.reruns.callCount == 0)
    }

    @Test func dismissOutsideThePickerIsANoOp() async throws {
        let rig = make()
        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .idle))
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let session = Fixtures.session(url: file)
        try await reachResults(rig, with: session)
        let calls = rig.player.calls
        rig.vm.dismissChoice()
        #expect(same(rig.vm.phase, .results(session)))
        #expect(rig.player.calls == calls)
    }

    // MARK: Playback on pick

    @Test func choosingAfterAnAmbiguousRunLoadsPlaybackForTheNewSession() async throws {
        let rig = make(reruns: ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)]))
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, pickable) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)
        let expected = rechosen(amb, pickable[0], report: PersonScenes.sentinelReport(1))

        rig.vm.choosePerson(pickable[0])
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        let ok = await waitForPlayback(rig.playback, "ready") { $0 == .ready(timelines[0]) }
        #expect(ok, "got \(rig.playback.state)")
        #expect(rig.player.loads == [file], "loaded once, for the new session")
        #expect(same(rig.builds.sessions, [expected]))
        #expect(rig.vm.canChangePerson, "the chosen results still have 2 pickable people")
    }

    @Test func choosingAfterChangePersonReplacesTheSessionWithoutReloadingTheItem() async throws {
        let rig = make(reruns: ReanalyzeProbe(results: [0: PersonScenes.sentinelReport(1)]))
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (chosen, pickable) = try chosenSession(url: file)
        try await reachResults(rig, with: chosen)
        try #require(rig.playback.state == .ready(timelines[0]))
        let other = try #require(pickable.first { $0 != chosen.selection.autoChoice })
        let expected = rechosen(chosen, other, report: PersonScenes.sentinelReport(1))

        rig.vm.changePerson()
        let calls = rig.player.calls
        rig.vm.choosePerson(other)
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(same(rig.vm.phase, .results(expected)), "got \(rig.vm.phase.brief)")
        let ok = await waitForPlayback(rig.playback, "the rebuilt timeline") { $0 == .ready(timelines[1]) }
        #expect(ok, "replaceSession rebuilds the overlay; got \(rig.playback.state)")
        let added = Array(rig.player.calls.dropFirst(calls.count))
        #expect(!added.contains { if case .load = $0 { true } else { false } }, "the item is kept; got \(added)")
        #expect(!added.contains(.tearDown), "got \(added)")
        #expect(rig.player.loads == [file])
        #expect(same(rig.builds.sessions, [chosen, expected]))
        #expect(!rig.playback.isPlaying)
        #expect(rig.importer.inner.discarded.isEmpty)
        #expect(rig.analyzer.callCount == 1)
    }

    // MARK: Working copy

    @Test func theWorkingCopyIsKeptThroughChangeChooseAndDismissThenDiscardedOnResetFromThePicker() async throws {
        let rig = make()
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        let (amb, pickable) = try ambiguousSession(url: file)
        try await reachPicker(rig, with: amb)
        rig.vm.dismissChoice()
        rig.vm.changePerson()
        #expect(rig.vm.phase.isChoosingPerson, "got \(rig.vm.phase.brief)")
        rig.vm.choosePerson(pickable[0])
        await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        rig.vm.changePerson()
        #expect(rig.vm.phase.isChoosingPerson, "got \(rig.vm.phase.brief)")
        await rig.vm.waitForInFlightWork()
        #expect(rig.importer.inner.discarded.isEmpty, "kept throughout; got \(rig.importer.inner.discarded)")

        rig.vm.reset()
        #expect(same(rig.vm.phase, .idle))
        #expect(rig.importer.inner.discarded == [rig.importer.inner.copyURL(1)])
        expectTearDownBeforeDiscard(rig, clip: 1)
        #expect(rig.playback.state == .idle)
    }

    // MARK: Default seam and sameness (real P2 re-analysis)

    @Test func theDefaultReanalysisIsTheP2Report() throws {
        let (amb, pickable) = try ambiguousSession(url: URL(fileURLWithPath: "/fake/imports/synthetic.mov"))
        for choice in pickable.map(SubjectChoice.track) + [.automatic] {
            let got = AnalysisViewModel.reanalyze(amb, choice: choice)
            #expect(stableReport(got) == stableReport(referenceReanalysis(amb, choice)), "choice \(choice)")
        }
        let left = AnalysisViewModel.reanalyze(amb, choice: .track(pickable[0]))
        let right = AnalysisViewModel.reanalyze(amb, choice: .track(pickable[1]))
        #expect(left.analysis.reps.count == 3, "left lifter: 3 reps; got \(left.analysis.reps.count)")
        #expect(right.analysis.reps.count == 1, "right lifter: 1 rep; got \(right.analysis.reps.count)")
    }

    @Test func theDefaultReanalysisUsesTheSessionsAnalyzerConfiguration() throws {
        var config = SquatAnalyzer.Configuration()
        config.maxRepKneeAngleDegrees = 30  // drops every rep
        let set = PersonScenes.ambiguousCandidates
        var session = SyntheticScene.session(set, configuration: config)
        session.videoURL = URL(fileURLWithPath: "/fake/imports/synthetic.mov")
        let id = try #require(session.selection.pickableTracks().first)
        let withDefault = PosePipeline.report(
            from: set, selection: session.selection, choice: .track(id), analyzer: SquatAnalyzer())
        let withSession = referenceReanalysis(session, .track(id))
        try #require(stableReport(withDefault) != stableReport(withSession), "setup: the configuration must matter")
        #expect(stableReport(AnalysisViewModel.reanalyze(session, choice: .track(id))) == stableReport(withSession))
    }

    /// The public initializer wires the real re-analysis: pick -> change -> pick the same person again.
    @Test func choosingTheSamePersonAgainFromResultsGivesAnEqualReport() async throws {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        let (amb, pickable) = try ambiguousSession(url: importer.copyURL(1))
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(amb)
        await waitForPhase(vm, "picker") { $0.isChoosingPerson || $0.resultsSession != nil }
        try #require(same(vm.phase, .choosingPerson(amb, returnTo: nil)), "got \(vm.phase.brief)")

        vm.choosePerson(pickable[0])
        await waitForPhase(vm, "results") { $0.resultsSession != nil }
        let first = try #require(vm.phase.resultsSession)
        #expect(first.choice == .track(pickable[0]))
        #expect(stableReport(first.report) == stableReport(referenceReanalysis(amb, .track(pickable[0]))))

        vm.changePerson()
        try #require(same(vm.phase, .choosingPerson(first, returnTo: first)), "got \(vm.phase.brief)")
        vm.choosePerson(pickable[0])
        await waitForPhase(vm, "results again") { $0.resultsSession != nil }
        var second = try #require(vm.phase.resultsSession)
        #expect(stableReport(second.report) == stableReport(first.report))
        second.report.diagnostics.processingTime = first.report.diagnostics.processingTime
        #expect(same(second, first), "same person again: the same session apart from processingTime")
        #expect(analyzer.callCount == 1)
        await vm.waitForInFlightWork()
    }

    @Test func choosingTheAutomaticPersonFromChosenResultsGivesTheAutomaticReport() async throws {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        let (chosen, _) = try chosenSession(url: importer.copyURL(1))
        let auto = try #require(chosen.selection.autoChoice)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(chosen)
        await waitForPhase(vm, "results") { $0.resultsSession != nil || $0.isChoosingPerson }
        try #require(same(vm.phase, .results(chosen)))

        vm.changePerson()
        vm.choosePerson(auto)
        await waitForPhase(vm, "results again") { $0.resultsSession?.choice == .track(auto) }
        let again = try #require(vm.phase.resultsSession)
        #expect(stableReport(again.report) == stableReport(chosen.report), "re-choosing the auto subject reproduces its report")
        #expect(again.choice == .track(auto))
        #expect(analyzer.callCount == 1)
        await vm.waitForInFlightWork()
    }
}
