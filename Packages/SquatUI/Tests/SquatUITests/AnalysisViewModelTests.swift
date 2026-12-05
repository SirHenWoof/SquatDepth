import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

@MainActor
@Suite("AnalysisViewModel", .timeLimit(.minutes(1)))
struct AnalysisViewModelTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")

    func make(
        honorsCancellation: Bool = true, importer: FakeImporter = FakeImporter()
    ) -> (AnalysisViewModel, FakeAnalyzer, FakeImporter) {
        let analyzer = FakeAnalyzer(honorsCancellation: honorsCancellation)
        return (AnalysisViewModel(analyzer: analyzer, importer: importer), analyzer, importer)
    }

    // MARK: Basic flow

    @Test func startsIdle() {
        let (vm, _, _) = make()
        #expect(vm.phase == .idle)
    }

    @Test func importVideoSetsImportingSynchronously() {
        let (vm, _, importer) = make(importer: FakeImporter(hold: true))
        vm.importVideo(from: picked)
        #expect(vm.phase == .importing)
        importer.release()
    }

    @Test func importThenAnalyzeEndsInResultsRetainingTheSession() async {
        let (vm, analyzer, importer) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        #expect(analyzer.urls == [importer.copyURL(1)], "the analyzer gets the working copy, not the picked file")
        #expect(importer.sources == [picked])
        #expect(vm.phase.progressValue != nil)

        let session = Fixtures.session(
            url: importer.copyURL(1), status: .ambiguous, choice: .track(7),
            candidates: Fixtures.candidates(frames: 5, originalStart: 1.25))
        analyzer.complete(session)
        await waitForPhase(vm, "results") { $0.session != nil }
        #expect(vm.phase == .results(session))
        #expect(vm.phase.session?.candidates == session.candidates)
        #expect(vm.phase.session?.selection.status == .ambiguous)
        #expect(vm.phase.session?.choice == .track(7))
        #expect(vm.phase.session?.report.diagnostics.originalStartTime == 0.25)
        #expect(importer.discarded.isEmpty, "the clip must survive while results are shown")
    }

    @Test func progressIsSurfacedInOrder() async {
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        var seen: [Double] = []
        for value in [0.25, 0.5, 0.75, 1.0] {
            analyzer.send(value)
            await waitForPhase(vm, "progress \(value)") { ($0.progressValue ?? -1) >= value }
            seen.append(vm.phase.progressValue ?? -1)
        }
        #expect(seen == [0.25, 0.5, 0.75, 1.0])
        analyzer.complete(Fixtures.session())
        await waitForPhase(vm, "results") { $0.session != nil }
    }

    // MARK: Cancellation

    @Test func cancelWhileProcessingEndsCancelledAndTheTaskObservesIt() async {
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        vm.cancel()
        #expect(vm.phase == .cancelled, "cancel is synchronous")
        await analyzer.waitForCancellation()
        await vm.waitForInFlightWork()
        #expect(vm.phase == .cancelled)
    }

    @Test func cancelWhileImportingEndsCancelledAndNeverAnalyzes() async {
        let (vm, analyzer, importer) = make(importer: FakeImporter(hold: true))
        vm.importVideo(from: picked)
        await importer.waitForImportStart()
        #expect(vm.phase == .importing)
        vm.cancel()
        #expect(vm.phase == .cancelled)
        await vm.waitForInFlightWork()
        #expect(vm.phase == .cancelled)
        #expect(importer.cancellationObserved)
        #expect(analyzer.callCount == 0)
    }

    @Test func serviceThrowingCancellationIsTheCancelledPhase() async {
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.fail(CancellationError())
        await waitForPhase(vm, "cancelled") { $0 == .cancelled }
        #expect(vm.phase == .cancelled)
    }

    @Test func cancelWhenIdleOrFinishedIsANoOp() async {
        let (vm, analyzer, _) = make()
        vm.cancel()
        #expect(vm.phase == .idle)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        let session = Fixtures.session()
        analyzer.complete(session)
        await waitForPhase(vm, "results") { $0.session != nil }
        vm.cancel()
        #expect(vm.phase == .results(session))
    }

    @Test func aLateResultAfterCancelIsDiscarded() async {
        let (vm, analyzer, _) = make(honorsCancellation: false)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        vm.cancel()
        await analyzer.waitForCancellation()
        analyzer.complete(Fixtures.session())
        await vm.waitForInFlightWork()
        #expect(vm.phase == .cancelled)
    }

    @Test func aLateFailureAfterCancelIsDiscarded() async {
        let (vm, analyzer, _) = make(honorsCancellation: false)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        vm.cancel()
        analyzer.fail(VideoProcessorError.unreadable)
        await vm.waitForInFlightWork()
        #expect(vm.phase == .cancelled)
    }

    // MARK: Failures

    @Test(arguments: [
        (VideoProcessorError.fileNotFound, AnalysisFailure.fileMissing),
        (VideoProcessorError.unreadable, AnalysisFailure.unreadable),
        (VideoProcessorError.noVideoTrack, AnalysisFailure.noVideoTrack),
    ])
    func processorErrorsBecomeMappedFailures(error: VideoProcessorError, expected: AnalysisFailure) async {
        let (vm, analyzer, importer) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.fail(error)
        await waitForPhase(vm, "failed") { $0.failure != nil }
        #expect(vm.phase == .failed(expected))
        #expect(importer.discarded == [importer.copyURL(1)], "failure deletes the working copy")
    }

    @Test func unknownServiceErrorIsUnexpected() async {
        struct Boom: Error {}
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.fail(Boom())
        await waitForPhase(vm, "failed") { $0.failure != nil }
        #expect(vm.phase == .failed(.unexpected))
    }

    @Test func importerErrorIsCouldNotImportAndNeverAnalyzes() async {
        let (vm, analyzer, _) = make(importer: FakeImporter(error: VideoImportError.copyFailed))
        vm.importVideo(from: picked)
        await waitForPhase(vm, "failed") { $0.failure != nil }
        #expect(vm.phase == .failed(.couldNotImport))
        await vm.waitForInFlightWork()
        #expect(analyzer.callCount == 0)
    }

    // MARK: Superseding imports

    @Test func secondImportCancelsTheFirstWithoutAStaleResultRace() async {
        let (vm, analyzer, importer) = make(honorsCancellation: false)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)

        let second = URL(fileURLWithPath: "/fake/second.mov")
        vm.importVideo(from: second)
        #expect(vm.phase == .importing)
        await analyzer.waitForCancellation(call: 0)
        await analyzer.waitForCalls(2)
        #expect(importer.sources == [picked, second])

        let fresh = Fixtures.session(url: importer.copyURL(2), analysis: AnalysisResult(reps: [Fixtures.rep(.fail)]))
        analyzer.complete(fresh, call: 1)
        await waitForPhase(vm, "results") { $0.session != nil }

        // The superseded run now delivers a result (it ignored cancellation): must not replace `fresh`.
        analyzer.complete(Fixtures.session(url: importer.copyURL(1)), call: 0)
        await vm.waitForInFlightWork()
        #expect(vm.phase == .results(fresh))
    }

    @Test func staleProgressFromASupersededRunIsIgnored() async {
        let (vm, analyzer, _) = make(honorsCancellation: false)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(2)
        analyzer.send(0.2, call: 1)
        await waitForPhase(vm, "progress 0.2") { $0.progressValue == 0.2 }
        analyzer.send(0.9, call: 0)  // stale run
        analyzer.send(0.3, call: 1)
        await waitForPhase(vm, "progress 0.3") { $0.progressValue == 0.3 }
        #expect(vm.phase == .processing(progress: 0.3))
        analyzer.fail(CancellationError(), call: 0)
        analyzer.fail(CancellationError(), call: 1)
        await vm.waitForInFlightWork()
    }

    @Test func newImportDeletesThePreviousClip() async {
        let (vm, analyzer, importer) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(Fixtures.session(url: importer.copyURL(1)))
        await waitForPhase(vm, "results") { $0.session != nil }
        #expect(importer.discarded.isEmpty)

        vm.importVideo(from: picked)
        await analyzer.waitForCalls(2)
        #expect(importer.discarded == [importer.copyURL(1)])
        analyzer.fail(CancellationError(), call: 1)
        await vm.waitForInFlightWork()
    }

    // MARK: Reset

    @Test func resetFromResultsDeletesTheClipAndGoesIdle() async {
        let (vm, analyzer, importer) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.complete(Fixtures.session(url: importer.copyURL(1)))
        await waitForPhase(vm, "results") { $0.session != nil }
        vm.reset()
        #expect(vm.phase == .idle)
        #expect(importer.discarded == [importer.copyURL(1)])
    }

    @Test func resetFromFailedAndCancelledGoesIdle() async {
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.fail(VideoProcessorError.unreadable)
        await waitForPhase(vm, "failed") { $0.failure != nil }
        vm.reset()
        #expect(vm.phase == .idle)

        vm.importVideo(from: picked)
        await analyzer.waitForCalls(2)
        vm.cancel()
        #expect(vm.phase == .cancelled)
        vm.reset()
        #expect(vm.phase == .idle)
        await vm.waitForInFlightWork()
        #expect(vm.phase == .idle, "a cancelled run must not resurrect itself after reset")
    }

    @Test func canImportAgainAfterEveryTerminalPhase() async {
        let (vm, analyzer, _) = make()
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        analyzer.fail(VideoProcessorError.noVideoTrack)
        await waitForPhase(vm, "failed") { $0.failure != nil }
        vm.importVideo(from: picked)
        #expect(vm.phase == .importing)
        await analyzer.waitForCalls(2)
        let session = Fixtures.session()
        analyzer.complete(session, call: 1)
        await waitForPhase(vm, "results") { $0.session != nil }
        #expect(vm.phase == .results(session))
    }
}
