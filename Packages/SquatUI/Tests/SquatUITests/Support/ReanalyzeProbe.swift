import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// The reference re-analysis (P2) the view model's default seam must agree with.
func referenceReanalysis(_ session: AnalysisSession, _ choice: SubjectChoice) -> PipelineReport {
    PosePipeline.report(
        from: session.candidates, selection: session.selection, choice: choice,
        analyzer: SquatAnalyzer(configuration: session.analyzerConfiguration))
}

/// A report without the wall-clock field, for equality.
func stableReport(_ report: PipelineReport) -> PipelineReport {
    var r = report
    r.diagnostics.processingTime = 0
    return r
}

/// Scriptable `reanalyze` closure for `AnalysisViewModel` (milestone 5, P5). Records, per call, the session,
/// the choice and whether it ran on the main thread. Returns `results[i]` for call i, else `compute(...)`
/// (default: the real P2 re-analysis). `gate(call:)` makes call i block (bounded: at most 5 s, so a wrong
/// implementation fails instead of hanging) until `open(call:)`.
final class ReanalyzeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [AnalysisSession] = []
    private var _choices: [SubjectChoice] = []
    private var _onMainThread: [Bool] = []
    private var _returned: Set<Int> = []
    private var results: [Int: PipelineReport]
    private let compute: @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport
    private var gates: [Int: DispatchSemaphore] = [:]
    private var startWaiters: [(count: Int, shot: OneShot)] = []
    private var returnWaiters: [(index: Int, shot: OneShot)] = []

    init(
        results: [Int: PipelineReport] = [:],
        compute: @escaping @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport = referenceReanalysis
    ) {
        self.results = results
        self.compute = compute
    }

    var callCount: Int { lock.withLock { _sessions.count } }
    var sessions: [AnalysisSession] { lock.withLock { _sessions } }
    var choices: [SubjectChoice] { lock.withLock { _choices } }
    var onMainThread: [Bool] { lock.withLock { _onMainThread } }

    func gate(call index: Int) { lock.withLock { gates[index] = DispatchSemaphore(value: 0) } }
    func open(call index: Int) { lock.withLock { gates[index] }?.signal() }

    var closure: @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport { { [self] in run($0, $1) } }

    private func run(_ session: AnalysisSession, _ choice: SubjectChoice) -> PipelineReport {
        let main = Thread.isMainThread
        let (index, gate, ready): (Int, DispatchSemaphore?, [OneShot]) = lock.withLock {
            _sessions.append(session)
            _choices.append(choice)
            _onMainThread.append(main)
            let i = _sessions.count - 1
            let ready = startWaiters.filter { $0.count <= _sessions.count }.map(\.shot)
            startWaiters.removeAll { $0.count <= _sessions.count }
            return (i, gates[i], ready)
        }
        ready.forEach { $0.fire(true) }
        if let gate { _ = gate.wait(timeout: .now() + 5) }
        let scripted = lock.withLock { results[index] }
        let report = scripted ?? compute(session, choice)
        let done: [OneShot] = lock.withLock {
            _returned.insert(index)
            let d = returnWaiters.filter { $0.index == index }.map(\.shot)
            returnWaiters.removeAll { $0.index == index }
            return d
        }
        done.forEach { $0.fire(true) }
        return report
    }

    /// Suspends until at least `count` re-runs have started.
    func waitForCalls(_ count: Int) async {
        await awaitSignal("re-run #\(count) to start") { shot in
            let already = lock.withLock { () -> Bool in
                if _sessions.count >= count { return true }
                startWaiters.append((count, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }

    /// Suspends until call `index` has returned its report (the view model may not have applied it yet).
    func waitForReturn(call index: Int) async {
        await awaitSignal("re-run #\(index) to return") { shot in
            let already = lock.withLock { () -> Bool in
                if _returned.contains(index) { return true }
                returnWaiters.append((index, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }
}

/// Synthetic multi-person scenes for the person-choice tests (real selection, no video).
enum PersonScenes {
    private static func lifter(_ f: (inout SyntheticLifter) -> Void) -> SyntheticLifter {
        var l = SyntheticLifter()
        f(&l)
        return l
    }

    /// Two squatters, left one does 3 reps, right one 1: scores within the dominance ratio => `.ambiguous`,
    /// both pickable, and their reports differ (3 reps vs 1).
    static var ambiguousCandidates: CandidateSet {
        SyntheticScene.candidates([
            lifter { $0.cx = 0.3; $0.depths = [0.4, 0.4, 0.4] },
            lifter { $0.cx = 0.75; $0.depths = [0.4] },
        ])
    }

    /// One deep squatter (left) and one shallow bobber (right): `.chosen` (the deep one) but both pickable.
    static var chosenCandidates: CandidateSet {
        SyntheticScene.candidates([
            lifter { $0.cx = 0.3; $0.depths = [0.4] },
            lifter { $0.cx = 0.75; $0.depths = [-0.3] },
        ])
    }

    /// The automatic session for `set`, with `videoURL` replaced.
    static func session(_ set: CandidateSet, url: URL) -> AnalysisSession {
        var s = SyntheticScene.session(set)
        s.videoURL = url
        return s
    }

    /// A report no real analysis produces, so tests can tell exactly which report was applied.
    static func sentinelReport(_ marker: Int) -> PipelineReport {
        PipelineReport(
            analysis: AnalysisResult(
                reps: [Fixtures.rep(.fail, angle: Double(100 + marker), bottom: Double(marker) + 0.5)],
                warnings: [], sideUsed: .left),
            diagnostics: PipelineDiagnostics(
                frameCount: 1000 + marker, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0,
                processingTime: 0))
    }
}
