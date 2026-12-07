import Foundation
import Observation
import SquatCore
import SquatPipeline

/// Owns the single in-flight task and the current `Phase`. Created once by the root view.
///
/// Semantics (all on the main actor):
/// - `importVideo(from:)` is synchronous: it cancels any in-flight run, discards the previous working
///   copy, sets `.importing` immediately, then runs copy -> analyze in ONE task, surfacing progress in
///   order, ending in `.results`, `.failed` (mapped via `FailureMapping`) or `.cancelled`.
/// - `cancel()` is synchronous: while importing/processing it sets `.cancelled` immediately and cancels the
///   task; a result that arrives afterwards (or from a superseded run) is discarded. No-op otherwise.
/// - `reset()` from results/failed/cancelled/choosingPerson discards the working copy and returns to `.idle`.
/// - The working copy is discarded on new import, reset and failure, always after `playback.tearDown()`.
/// - An ambiguous run with >= 2 pickable tracks ends in `.choosingPerson(session, returnTo: nil)` with playback
///   NOT loaded; every other run ends in `.results` and loads `playback` (the overlay is built off the main actor).
/// - Person choice (milestone 5): `changePerson()` (only when `canChangePerson`: `.results` with >= 2 pickable)
///   pauses playback and opens the picker returning to those results. `choosePerson(_:)` (only in the picker)
///   sets `isRechoosing`, re-runs stage 3 via `reanalyze` OFF the main actor (never the `VideoAnalyzing` service)
///   as a new run number, so the last pick wins and reset / new import / dismiss discard it; its result applies
///   `.finished` with the same clip, candidates, selection and configuration, `choice = .track(id)`. Playback then
///   loads (picker reached from an ambiguous run) or `replaceSession`s (reached from results; same item).
///   `dismissChoice()` returns to `returnTo ?? session`, loading playback only when reached from an ambiguous run.
///   The working copy is kept throughout.
/// - `waitForInFlightWork()` covers imports and re-runs alike (both live in `tasks`).
@MainActor @Observable
public final class AnalysisViewModel {
    public private(set) var phase: Phase = .idle

    private let analyzer: any VideoAnalyzing
    private let importer: any VideoImporting

    /// Identifies the run whose results may still be applied. Bumped by every new import, `cancel()`, `reset()`,
    /// `choosePerson(_:)` and `dismissChoice()`, so anything a superseded or cancelled run (or re-run) delivers later
    /// is recognised and dropped.
    private var currentRun = 0
    /// Every task that has not finished yet, by run number (the current one and superseded stragglers).
    private var tasks: [Int: Task<Void, Never>] = [:]
    /// The app-owned copy of the clip behind the current phase; discarded on new import, reset, failure.
    private var workingCopy: URL?

    /// Playback of the current results (D4): `playback.load(session:)` when results arrive (or
    /// `replaceSession` after re-choosing from results);
    /// `playback.tearDown()` inside `discardWorkingCopy()` BEFORE `importer.discard` (reset, new import,
    /// failure), so the player never holds an item for a deleted file.
    let playback: PlaybackModel

    /// Uses the AVPlayer adapter on iOS; the macOS build (which runs `swift test`) gets a no-op player.
    public convenience init(analyzer: any VideoAnalyzing, importer: any VideoImporting) {
        #if os(iOS)
        let player: any PlayerControlling = AVPlayerAdapter()
        #else
        let player: any PlayerControlling = NoOpPlayer()
        #endif
        self.init(analyzer: analyzer, importer: importer, playback: PlaybackModel(player: player))
    }

    /// Re-analyzes a finished session for another subject choice without decoding or Vision (milestone 5, P5).
    /// Pure and synchronous; the view model runs it off the main actor.
    @ObservationIgnored private let reanalyze: @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport

    /// Test seam: inject the playback model (with a fake player / build closure) and the re-analysis closure.
    init(
        analyzer: any VideoAnalyzing, importer: any VideoImporting, playback: PlaybackModel,
        reanalyze: @escaping @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport = AnalysisViewModel.reanalyze,
        history: (any HistoryRecording)? = nil, historySettings: any HistorySettings = KeepVideosOff(),
        thumbnails: any FrameImageProviding = LiveFrameImageProvider()
    ) {
        // TODO(engineer): store history/historySettings/thumbnails; auto-save on .finished, updateChoice on re-pick,
        // saves tracked in `tasks` so waitForInFlightWork covers them.
        self.analyzer = analyzer
        self.importer = importer
        self.playback = playback
        self.reanalyze = reanalyze
    }

    // MARK: Person choice (milestone 5, P5) -- contract: Tests/SquatUITests/PersonChoiceViewModelTests.swift

    /// True while a `choosePerson` re-run is in flight (the picker disables its buttons). Set synchronously by
    /// `choosePerson`; cleared when the current re-run's result is applied, or by `reset()`, a new import or
    /// `dismissChoice()` (which discard it).
    public private(set) var isRechoosing = false

    /// True only in `.results` when the session has >= 2 pickable tracks.
    public var canChangePerson: Bool {
        guard case .results(let session) = phase else { return false }
        return session.selection.offersPersonChoice
    }

    /// "Change person" on results: pauses playback, then `.changePerson`. No-op unless `canChangePerson`.
    public func changePerson() {
        guard canChangePerson else { return }
        playback.pause()
        apply(.changePerson)
    }

    /// Re-runs stage 3 for `.track(id)` off the main actor, then `.finished(newSession)`. Only in `.choosingPerson`.
    public func choosePerson(_ id: TrackID) {
        guard case .choosingPerson(let session, _) = phase,
              session.selection.pickableTracks().contains(id) else { return }
        currentRun += 1  // the last pick wins: an earlier re-run's result is dropped
        let run = currentRun
        isRechoosing = true
        let reanalyze = reanalyze
        let choice = SubjectChoice.track(id)
        tasks[run] = Task { [self] in
            // Detached: the re-analysis is synchronous CPU work and must not run on the main actor.
            let report = await Task.detached(priority: .userInitiated) { reanalyze(session, choice) }.value
            finishRechoice(run: run, session: session, choice: choice, report: report)
            tasks[run] = nil
        }
    }

    /// Leaves the picker without choosing (`.dismissChoice`). Discards a re-run still in flight. From an ambiguous
    /// run (`returnTo == nil`) it loads playback for the ambiguous session; from results playback is untouched.
    public func dismissChoice() {
        guard case .choosingPerson(let session, let returnTo) = phase else { return }
        currentRun += 1
        isRechoosing = false
        apply(.dismissChoice)
        if returnTo == nil { playback.load(session: session) }
    }

    /// Default re-analysis: `PosePipeline.report(from:selection:choice:analyzer:)` with the session's candidates,
    /// selection and analyzer configuration.
    nonisolated static func reanalyze(_ session: AnalysisSession, choice: SubjectChoice) -> PipelineReport {
        PosePipeline.report(
            from: session.candidates, selection: session.selection, choice: choice,
            analyzer: SquatAnalyzer(configuration: session.analyzerConfiguration))
    }

    /// Applies a re-run's report while `run` is still current and the picker is still open.
    private func finishRechoice(run: Int, session: AnalysisSession, choice: SubjectChoice, report: PipelineReport) {
        guard run == currentRun, case .choosingPerson(_, let returnTo) = phase else { return }
        isRechoosing = false
        var chosen = session
        chosen.choice = choice
        chosen.report = report
        apply(.finished(chosen))
        if returnTo == nil {
            playback.load(session: chosen)  // nothing was loaded while picking after an ambiguous run
        } else {
            playback.replaceSession(chosen)  // same clip, same item: only the overlay changes
        }
    }

    /// Starts the import-and-analyze flow for a picked file.
    public func importVideo(from url: URL) {
        currentRun += 1
        let run = currentRun
        for task in tasks.values { task.cancel() }
        isRechoosing = false
        discardWorkingCopy()
        apply(.startedImporting)
        tasks[run] = Task { [self] in
            await perform(run: run, source: url)
            tasks[run] = nil
        }
    }

    /// Cancels an in-flight run.
    public func cancel() {
        switch phase {
        case .importing, .processing:
            currentRun += 1
            for task in tasks.values { task.cancel() }
            apply(.cancelled)
        default:
            break
        }
    }

    /// Returns to idle from a terminal phase or the person picker.
    public func reset() {
        switch phase {
        case .importing, .processing:
            return  // cancel first
        default:
            currentRun += 1  // a straggler from a cancelled run (or a re-choice) must not resurrect itself
            isRechoosing = false
            discardWorkingCopy()
            apply(.reset)
        }
    }

    /// Suspends until every task this model ever started (including superseded/cancelled ones) has
    /// finished. A seam for deterministic tests of "nothing happens afterwards".
    public func waitForInFlightWork() async {
        while let task = tasks.values.first {
            await task.value
            // The task removes itself on the main actor right after finishing; yield until it has.
            while tasks.values.contains(where: { $0 == task }) { await Task.yield() }
        }
    }

    // MARK: Run

    private func apply(_ event: PhaseEvent) {
        let next = PhaseReducer.reduce(phase, event: event)
        if next != phase { phase = next }
    }

    /// Tears the player down first (pause, release the item), then deletes the copy.
    private func discardWorkingCopy() {
        playback.tearDown()
        guard let clip = workingCopy else { return }
        workingCopy = nil
        importer.discard(clip)
    }

    private func isCurrent(_ run: Int) -> Bool { run == currentRun && !Task.isCancelled }

    private func receive(progress value: Double, run: Int) {
        if isCurrent(run) { apply(.progress(value)) }
    }

    /// Copy -> analyze (consuming progress meanwhile). Applies its outcome only while `run` is current.
    private func perform(run: Int, source: URL) async {
        do {
            let copy = try await importer.importVideo(from: source)
            guard isCurrent(run) else {
                importer.discard(copy)  // superseded or cancelled while copying
                return
            }
            workingCopy = copy
            apply(.imported)

            let (stream, continuation) = AsyncStream.makeStream(of: Double.self)
            async let analysis = Self.analyze(copy, with: analyzer, progress: continuation)
            for await value in stream { receive(progress: value, run: run) }
            let session = try await analysis
            if isCurrent(run) {
                if session.selection.status == .ambiguous, session.selection.offersPersonChoice {
                    apply(.needsPersonChoice(session))  // playback loads on pick or dismiss
                } else {
                    apply(.finished(session))
                    playback.load(session: session)
                }
            }
        } catch {
            guard isCurrent(run) else { return }
            switch FailureMapping.outcome(for: error) {
            case .cancelled:
                apply(.cancelled)
            case .failure(let failure):
                apply(.failed(failure))
                discardWorkingCopy()
            }
        }
    }

    /// Runs the analyzer off the main actor and guarantees the progress stream ends.
    private nonisolated static func analyze(
        _ clip: URL, with analyzer: any VideoAnalyzing, progress: AsyncStream<Double>.Continuation
    ) async throws -> AnalysisSession {
        defer { progress.finish() }
        return try await analyzer.analyze(videoAt: clip, progress: progress)
    }
}
