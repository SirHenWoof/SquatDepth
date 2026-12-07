import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// T1.5 (model) + T1.6: background pause/resume (D1), `.interrupted`, and "Analyze again" (`retry()`).
//
// CONTRACT
//  * `scenePhaseChanged(.background)` closes `vm.pauseGate`; `.active` opens it; `.inactive` changes nothing.
//  * A run that THROWS (not a user cancel) after a `.background` event during that run ends in `.interrupted`
//    instead of `.failed`; the working copy is kept (not discarded). The marker belongs to the run: a background
//    episode while idle, or before the run started, does not turn a later failure into `.interrupted`.
//  * A run that succeeds after a background episode ends in `.results` as usual. A user `cancel()` stays `.cancelled`.
//  * `.interrupted` saves nothing to history.
//  * `retry()` only from `.cancelled` / `.interrupted` WITH a kept working copy: `.processing(progress: 0)` and a new
//    analyzer call on the same copy; the importer is never called again. No-op in every other phase (and when the
//    cancel happened before the copy existed). A retried run can end in results, failed (copy discarded),
//    interrupted again (new background episode) or cancelled. `reset()` from `.interrupted` / `.cancelled`
//    discards the copy exactly once; a retried-then-cancelled run is reset the same way.
//  * `.interrupted` is not busy (`Phase.isBusy` false).
@MainActor
@Suite("AnalysisViewModel background and retry", .timeLimit(.minutes(1)))
struct AnalysisViewModelBackgroundTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")

    struct Rig {
        let vm: AnalysisViewModel
        let analyzer: FakeAnalyzer
        let importer: FakeImporter
    }

    func make(history: (any HistoryRecording)? = nil, hold: Bool = false) -> Rig {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter(hold: hold)
        let timeline = OverlayTimeline(frames: (0..<10).map { OverlayFrame(time: Double($0) / 30, hasDetection: true) })
        let playback = PlaybackModel(
            player: FakePlayer(recorder: OrderRecorder()), buildTimeline: BuildProbe(.ready(timeline)).closure)
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: importer, playback: playback, reanalyze: ReanalyzeProbe().closure,
            history: history, thumbnails: FakeFrameImageProvider(width: 1280, height: 720))
        return Rig(vm: vm, analyzer: analyzer, importer: importer)
    }

    /// Import -> analyzer call #1 running (`.processing`).
    func startRun(_ rig: Rig) async throws {
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        let ok = await waitForPhase(rig.vm, "processing") { if case .processing = $0 { true } else { false } }
        try #require(ok)
    }

    func interrupt(_ rig: Rig) async throws {
        try await startRun(rig)
        rig.vm.scenePhaseChanged(.background)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        let ok = await waitForPhase(rig.vm, "interrupted") { $0 == .interrupted }
        try #require(ok)
    }

    // MARK: Gate

    @Test func backgroundClosesTheGateAndActiveOpensIt() {
        let rig = make()
        #expect(rig.vm.pauseGate.isOpen)
        rig.vm.scenePhaseChanged(.background)
        #expect(!rig.vm.pauseGate.isOpen)
        rig.vm.scenePhaseChanged(.active)
        #expect(rig.vm.pauseGate.isOpen)
    }

    @Test func inactiveChangesNothing() {
        let rig = make()
        rig.vm.scenePhaseChanged(.inactive)
        #expect(rig.vm.pauseGate.isOpen)
        rig.vm.scenePhaseChanged(.background)
        rig.vm.scenePhaseChanged(.inactive)
        #expect(!rig.vm.pauseGate.isOpen, "inactive must not open a closed gate")
    }

    // MARK: Interrupted

    @Test func failureAfterABackgroundEpisodeIsInterruptedAndKeepsTheCopy() async throws {
        let rig = make()
        try await interrupt(rig)
        #expect(rig.importer.discarded.isEmpty, "the copy is kept for 'Analyze again'")
        #expect(!rig.vm.phase.isBusy)
    }

    @Test func failureAfterBackgroundThenActiveIsStillInterrupted() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.scenePhaseChanged(.background)
        rig.vm.scenePhaseChanged(.active)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        let ok = await waitForPhase(rig.vm, "interrupted") { $0 == .interrupted }
        #expect(ok)
    }

    @Test func failureWithoutABackgroundEpisodeIsStillFailed() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.scenePhaseChanged(.inactive)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        let ok = await waitForPhase(rig.vm, "failed") { $0.failure != nil }
        #expect(ok)
        #expect(rig.vm.phase == .failed(.unreadable))
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
    }

    @Test func aBackgroundEpisodeBeforeTheRunDoesNotInterruptALaterFailure() async throws {
        let rig = make()
        rig.vm.scenePhaseChanged(.background)  // while idle
        rig.vm.scenePhaseChanged(.active)
        try await startRun(rig)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        let ok = await waitForPhase(rig.vm, "failed") { $0.failure != nil }
        #expect(ok)
    }

    @Test func successAfterABackgroundEpisodeIsResults() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.scenePhaseChanged(.background)
        rig.vm.scenePhaseChanged(.active)
        rig.analyzer.complete(Fixtures.session(url: rig.importer.copyURL(1)))
        let ok = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(ok)
    }

    @Test func userCancelAfterBackgroundStaysCancelled() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.scenePhaseChanged(.background)
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        #expect(rig.vm.phase == .cancelled)
    }

    @Test func interruptedSavesNothingToHistory() async throws {
        let history = FakeHistory()
        let rig = make(history: history)
        try await interrupt(rig)
        await rig.vm.waitForInFlightWork()
        #expect(history.saves.isEmpty)
        #expect(history.updates.isEmpty)
    }

    // MARK: Retry

    @Test func retryFromInterruptedRerunsOnTheKeptCopy() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.scenePhaseChanged(.active)
        rig.vm.retry()
        #expect(rig.vm.phase == .processing(progress: 0))
        await rig.analyzer.waitForCalls(2)
        #expect(rig.analyzer.urls == [rig.importer.copyURL(1), rig.importer.copyURL(1)])
        #expect(rig.importer.sources == [picked], "importer called once in total")
        rig.analyzer.complete(Fixtures.session(url: rig.importer.copyURL(1)), call: 1)
        let ok = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(ok)
        #expect(rig.importer.discarded.isEmpty)
    }

    @Test func retryFromCancelledRerunsOnTheKeptCopy() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        #expect(rig.vm.phase == .cancelled)
        rig.vm.retry()
        #expect(rig.vm.phase == .processing(progress: 0))
        await rig.analyzer.waitForCalls(2)
        #expect(rig.analyzer.urls == [rig.importer.copyURL(1), rig.importer.copyURL(1)])
        #expect(rig.importer.sources.count == 1)
        rig.analyzer.complete(Fixtures.session(url: rig.importer.copyURL(1)), call: 1)
        let ok = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        #expect(ok)
    }

    @Test func aStaleResultFromTheCancelledRunIsDroppedAfterRetry() async throws {
        let analyzer = FakeAnalyzer(honorsCancellation: false)
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        vm.importVideo(from: picked)
        await analyzer.waitForCalls(1)
        vm.cancel()
        vm.retry()
        await analyzer.waitForCalls(2)
        analyzer.complete(Fixtures.session(url: importer.copyURL(1)), call: 0)  // late result of the cancelled run
        #expect(vm.phase == .processing(progress: 0), "a superseded run must not apply")
        analyzer.complete(Fixtures.session(url: importer.copyURL(1)), call: 1)
        let ok = await waitForPhase(vm, "results") { $0.resultsSession != nil }
        #expect(ok)
    }

    @Test func retryFailureWithoutBackgroundIsFailedAndDiscardsTheCopy() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.scenePhaseChanged(.active)
        rig.vm.retry()
        await rig.analyzer.waitForCalls(2)
        rig.analyzer.fail(VideoProcessorError.unreadable, call: 1)
        let ok = await waitForPhase(rig.vm, "failed") { $0.failure != nil }
        #expect(ok)
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
    }

    @Test func retryCanBeInterruptedAgain() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.scenePhaseChanged(.active)
        rig.vm.retry()
        await rig.analyzer.waitForCalls(2)
        rig.vm.scenePhaseChanged(.background)
        rig.analyzer.fail(VideoProcessorError.unreadable, call: 1)
        let ok = await waitForPhase(rig.vm, "interrupted") { $0 == .interrupted }
        #expect(ok)
        #expect(rig.importer.discarded.isEmpty)
    }

    @Test func retryIsANoOpOutsideCancelledAndInterrupted() async throws {
        let rig = make()
        rig.vm.retry()
        #expect(rig.vm.phase == .idle)
        try await startRun(rig)
        rig.vm.retry()
        #expect(rig.analyzer.callCount == 1)
        rig.analyzer.complete(Fixtures.session(url: rig.importer.copyURL(1)))
        _ = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        rig.vm.retry()
        #expect(rig.vm.phase.resultsSession != nil)
        #expect(rig.analyzer.callCount == 1)
        #expect(rig.importer.sources.count == 1)
    }

    @Test func retryIsANoOpAfterAFailure() async throws {
        let rig = make()
        try await startRun(rig)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        _ = await waitForPhase(rig.vm, "failed") { $0.failure != nil }
        rig.vm.retry()
        #expect(rig.vm.phase == .failed(.unreadable))
        #expect(rig.analyzer.callCount == 1)
    }

    @Test func retryIsANoOpWhenCancelledBeforeTheCopyExisted() async throws {
        let rig = make(hold: true)
        rig.vm.importVideo(from: picked)
        await rig.importer.waitForImportStart()
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        #expect(rig.vm.phase == .cancelled)
        rig.vm.retry()
        #expect(rig.vm.phase == .cancelled)
        #expect(rig.analyzer.callCount == 0)
    }

    @Test func canRetryOnlyWithAKeptCopyInCancelledOrInterrupted() async throws {
        let rig = make()
        #expect(!rig.vm.canRetry)
        try await startRun(rig)
        #expect(!rig.vm.canRetry)  // processing
        rig.vm.scenePhaseChanged(.background)
        rig.analyzer.fail(VideoProcessorError.unreadable)
        _ = await waitForPhase(rig.vm, "interrupted") { $0 == .interrupted }
        #expect(rig.vm.canRetry)
        rig.vm.reset()
        #expect(!rig.vm.canRetry)
    }

    @Test func canRetryAfterCancellingWithACopy() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        #expect(rig.vm.phase == .cancelled)
        #expect(rig.vm.canRetry)
    }

    @Test func cannotRetryWhenCancelledBeforeTheCopyExisted() async throws {
        let rig = make(hold: true)
        rig.vm.importVideo(from: picked)
        await rig.importer.waitForImportStart()
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        #expect(rig.vm.phase == .cancelled)
        #expect(!rig.vm.canRetry)  // RootView passes nil, so "Analyze again" is not shown
    }

    // MARK: Reset / new import

    @Test func resetFromInterruptedDiscardsTheCopyOnce() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.reset()
        #expect(rig.vm.phase == .idle)
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
        rig.vm.retry()
        #expect(rig.vm.phase == .idle)
        #expect(rig.analyzer.callCount == 1)
    }

    @Test func resetAfterRetryThenCancelDiscardsTheCopy() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.retry()
        await rig.analyzer.waitForCalls(2)
        rig.vm.reset()  // ignored while processing (cancel first)
        #expect(rig.vm.phase == .processing(progress: 0))
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        rig.vm.reset()
        #expect(rig.vm.phase == .idle)
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
    }

    @Test func resetFromCancelledDiscardsTheKeptCopy() async throws {
        let rig = make()
        try await startRun(rig)
        rig.vm.cancel()
        await rig.vm.waitForInFlightWork()
        rig.vm.reset()
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
    }

    @Test func aNewImportFromInterruptedDiscardsTheOldCopy() async throws {
        let rig = make()
        try await interrupt(rig)
        rig.vm.importVideo(from: picked)
        #expect(rig.vm.phase == .importing)
        #expect(rig.importer.discarded == [rig.importer.copyURL(1)])
    }
}

// MARK: LiveVideoAnalyzer takes the gate

@Suite("LiveVideoAnalyzer pause gate", .timeLimit(.minutes(1)))
struct LiveVideoAnalyzerGateTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func bump() { lock.withLock { n += 1 } }
    }

    @Test func aClosedGateStopsVisionCallsAndCancelThrowsPromptly() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 75)  // 2.5 s: passes the probe's 2 s minimum (T1.4b)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate(isOpen: false)
        let calls = Counter()
        let person = EndToEndTests.standing
        let analyzer = LiveVideoAnalyzer(candidateSource: { _ in calls.bump(); return [person] }, pauseGate: gate)
        let (_, continuation) = AsyncStream.makeStream(of: Double.self)
        let task = Task { try await analyzer.analyze(videoAt: url, progress: continuation) }
        // A closed gate must hold the run still; a real-time settle is the only way to observe 'nothing happens'.
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(calls.value == 0, "no candidate call may start while the gate is closed")
    }

    @Test func openingTheGateLetsTheRunFinish() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 75)  // 2.5 s: passes the probe's 2 s minimum (T1.4b)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate(isOpen: false)
        let calls = Counter()
        let person = EndToEndTests.standing
        let analyzer = LiveVideoAnalyzer(candidateSource: { _ in calls.bump(); return [person] }, pauseGate: gate)
        let (_, continuation) = AsyncStream.makeStream(of: Double.self)
        let task = Task { try await analyzer.analyze(videoAt: url, progress: continuation) }
        // A closed gate must hold the run still; a real-time settle is the only way to observe 'nothing happens'.
        try await Task.sleep(for: .milliseconds(400))
        #expect(calls.value == 0)
        gate.open()
        let session = try await task.value
        #expect(session.candidates.times.count == 75)
        #expect(calls.value == 75)
    }
}
