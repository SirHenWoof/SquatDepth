import Foundation
import Observation
import SwiftUI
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
/// - `reset()` from results/failed/cancelled/interrupted/choosingPerson discards the working copy and returns to `.idle`.
/// - The working copy is discarded on new import, reset and failure, always after `playback.tearDown()` (and after the
///   clip's pending history write, if any; see History).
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
/// - History (D12, T3.3): every `.finished` the user sees is saved once through `history`, OFF the main actor, with a
///   320 px JPEG thumbnail (`HistoryThumbnail`; empty if the frame cannot be grabbed) and the working copy as the video
///   source only when `historySettings.keepVideos`. That covers a run ending in results, the first pick after an
///   ambiguous run and "None of these" after one (saved as shown). A re-pick from results updates the same entry
///   (`updateChoice` with the id the save returned, after the save finished; a new save if it failed). Failed and
///   cancelled runs save nothing. Errors are swallowed: phase and playback never depend on history. Discarding the
///   working copy (reset, new import, failure) waits for the clip's pending history write, so it still sees the copy.
/// - Background (D1, T1.5): `scenePhaseChanged(_:)` closes `pauseGate` on `.background` and opens it on `.active`
///   (`.inactive` is ignored); `LiveVideoAnalyzer` awaits the same gate before each Vision call. A `.background` while
///   importing/processing marks that run; if the marked run then throws (not a user cancel) while still current, and
///   a working copy exists, it ends in `.interrupted` with the copy kept (nothing saved to history). Without a copy
///   (it failed while copying) the error maps as usual, since there is nothing to analyze again.
/// - "Analyze again" (T1.6): `retry()` from `.cancelled`/`.interrupted` with a kept working copy starts a new run
///   (`.retried` -> `.processing(progress: 0)`) on that copy; the importer is not called again. No-op otherwise.
/// - `waitForInFlightWork()` covers imports, re-runs and history writes (`tasks` and `historyTasks`).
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

    /// Production wiring with history: as `init(analyzer:importer:)`, plus auto-save into `history`.
    /// `pauseGate` must be the gate the analyzer awaits (D1), so backgrounding pauses the run.
    public convenience init(
        analyzer: any VideoAnalyzing, importer: any VideoImporting, history: (any HistoryRecording)?,
        historySettings: any HistorySettings = KeepVideosOff(), pauseGate: PauseGate = PauseGate(),
        diagnostics: DiagnosticsExport? = nil
    ) {
        #if os(iOS)
        let player: any PlayerControlling = AVPlayerAdapter()
        #else
        let player: any PlayerControlling = NoOpPlayer()
        #endif
        self.init(
            analyzer: analyzer, importer: importer, playback: PlaybackModel(player: player),
            history: history, historySettings: historySettings, pauseGate: pauseGate, diagnostics: diagnostics)
    }

    @ObservationIgnored private let history: (any HistoryRecording)?
    @ObservationIgnored private let historySettings: any HistorySettings
    @ObservationIgnored private let thumbnails: any FrameImageProviding
    /// The history entry of the clip on screen: its pending or finished save, resolving to the entry id (nil when the
    /// save failed). Cleared with the working copy, so a new clip starts a new entry.
    @ObservationIgnored private var historyEntry: Task<UUID?, Never>?
    /// History writes, and working-copy deletions waiting for one, not finished yet (never cancelled: a shown result
    /// is saved, with its thumbnail and kept video, even after reset or a new import).
    @ObservationIgnored private var historyTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextHistoryTask = 0

    /// Test seam: inject the playback model (with a fake player / build closure) and the re-analysis closure.
    init(
        analyzer: any VideoAnalyzing, importer: any VideoImporting, playback: PlaybackModel,
        reanalyze: @escaping @Sendable (AnalysisSession, SubjectChoice) -> PipelineReport = AnalysisViewModel.reanalyze,
        history: (any HistoryRecording)? = nil, historySettings: any HistorySettings = KeepVideosOff(),
        thumbnails: any FrameImageProviding = LiveFrameImageProvider(), pauseGate: PauseGate = PauseGate(),
        diagnostics: DiagnosticsExport? = nil
    ) {
        self.pauseGate = pauseGate
        self.analyzer = analyzer
        self.importer = importer
        self.playback = playback
        self.reanalyze = reanalyze
        self.history = history
        self.historySettings = historySettings
        self.thumbnails = thumbnails
        self.diagnostics = diagnostics
    }

    // MARK: Share diagnostics (T4.2) -- contract: Tests/SquatUITests/DiagnosticsExportTests.swift

    @ObservationIgnored private let diagnostics: DiagnosticsExport?
    /// Bumped by every `prepareDiagnostics()` and `finishSharing()`, so an export that finishes after a newer prepare,
    /// a finish, reset or a new import is deleted instead of remembered.
    @ObservationIgnored private var diagnosticsGeneration = 0

    /// True when results are on screen and an exporter is wired (the results footer shows "Share diagnostics").
    public var canShareDiagnostics: Bool {
        guard diagnostics != nil, case .results = phase else { return false }
        return true
    }

    /// The exported `.squatdiag` of the results on screen, while it awaits sharing; nil otherwise.
    public private(set) var diagnosticsFileURL: URL?

    /// In `.results` with an exporter: writes the current session to the import workspace (off the main actor),
    /// remembers and returns the file; nil otherwise or when writing fails (any earlier file is removed first).
    /// Keypoints only: the exporter never reads the video.
    public func prepareDiagnostics() async -> URL? {
        guard let diagnostics, case .results(let session) = phase else { return nil }
        finishSharing()
        let generation = diagnosticsGeneration
        let run = currentRun
        let url = await Task.detached(priority: .userInitiated) { try? diagnostics.export(session) }.value
        guard let url else { return nil }
        // Superseded meanwhile (another prepare, finish, reset, new import, re-pick): never leave the file behind.
        guard generation == diagnosticsGeneration, run == currentRun, case .results(let current) = phase,
              current == session
        else {
            diagnostics.remove(url)
            return nil
        }
        diagnosticsFileURL = url
        return url
    }

    /// Deletes the exported file (after the share sheet closes or the user cancels). Safe when there is none.
    public func finishSharing() {
        diagnosticsGeneration += 1
        guard let url = diagnosticsFileURL else { return }
        diagnosticsFileURL = nil
        diagnostics?.remove(url)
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
        finishSharing()  // a re-pick changes the results the file describes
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
        if returnTo == nil {
            playback.load(session: session)
            recordInHistory(session)  // "None of these": the ambiguous results are saved as shown
        }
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
        recordInHistory(chosen)
        if returnTo == nil {
            playback.load(session: chosen)  // nothing was loaded while picking after an ambiguous run
        } else {
            playback.replaceSession(chosen)  // same clip, same item: only the overlay changes
        }
    }

    // MARK: Background and retry (D1; T1.5, T1.6)

    /// Shared with `LiveVideoAnalyzer` (D1): closed in the background, open when active.
    let pauseGate: PauseGate

    /// The run that saw a `.background` while importing/processing (nil when none). A later failure of that run is
    /// reported as `.interrupted`; a background episode while idle (or in any other phase) marks nothing.
    @ObservationIgnored private var backgroundedRun: Int?

    /// `.background` closes the gate (and marks a run in flight), `.active` opens it, `.inactive` changes nothing.
    public func scenePhaseChanged(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .background:
            pauseGate.close()
            if phase.isBusy { backgroundedRun = currentRun }
        case .active:
            pauseGate.open()
        default:
            break
        }
    }

    /// True when `retry()` would start a new run: `.cancelled`/`.interrupted` with a kept working copy. False when the
    /// user cancelled while the file was still being copied (no copy to re-run), so the view hides "Analyze again".
    public var canRetry: Bool {
        switch phase {
        case .cancelled, .interrupted:
            return workingCopy != nil
        default:
            return false
        }
    }

    /// "Analyze again" from `.cancelled`/`.interrupted`: re-runs the analyzer on the kept working copy as a new run.
    /// No-op in every other phase, and when no copy was kept (cancelled while copying).
    public func retry() {
        guard canRetry, let copy = workingCopy else { return }
        currentRun += 1  // anything the cancelled/interrupted run still delivers is dropped
        let run = currentRun
        apply(.retried)
        tasks[run] = Task { [self] in
            await analyze(run: run, copy: copy)
            tasks[run] = nil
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
        while true {
            if let task = tasks.values.first {
                await task.value
                // The task removes itself on the main actor right after finishing; yield until it has.
                while tasks.values.contains(where: { $0 == task }) { await Task.yield() }
            } else if let task = historyTasks.values.first {
                await task.value
                while historyTasks.values.contains(where: { $0 == task }) { await Task.yield() }
            } else {
                return
            }
        }
    }

    // MARK: History (T3.3)

    /// Saves `session` as a new entry, or updates the clip's entry after a re-pick. Off the main actor; errors ignored.
    private func recordInHistory(_ session: AnalysisSession) {
        guard let history else { return }
        // The export (if any) runs inside the entry task, so `discardWorkingCopy` waits for it.
        let videoSource: HistoryVideoSource? = historySettings.keepVideos ? Self.historyVideoSource(for: session) : nil
        let thumbnails = thumbnails
        let entry: Task<UUID?, Never>
        if let previous = historyEntry {
            entry = Task.detached(priority: .utility) {
                guard let id = await previous.value else {
                    return await Self.save(session, to: history, thumbnails: thumbnails, videoSource: videoSource)
                }
                try? await history.updateChoice(id: id, session: session, video: videoSource)
                return id
            }
        } else {
            entry = Task.detached(priority: .utility) {
                await Self.save(session, to: history, thumbnails: thumbnails, videoSource: videoSource)
            }
        }
        historyEntry = entry
        track { _ = await entry.value }
    }

    /// Runs `work` as a history task (never cancelled) that `waitForInFlightWork()` waits for.
    private func track(_ work: @escaping @Sendable () async -> Void) {
        nextHistoryTask += 1
        let key = nextHistoryTask
        historyTasks[key] = Task { [self] in
            await work()
            historyTasks[key] = nil
        }
    }

    /// The saved video for `session`: only the analysed segments (source player time, the same map the trimmed
    /// playback uses) when there are windows, else the whole working copy.
    nonisolated static func historyVideoSource(for session: AnalysisSession) -> HistoryVideoSource {
        let segments = PlaybackTimeMap.make(
            windows: session.report.diagnostics.analysisWindows, times: session.candidates.times,
            timeOffset: session.candidates.originalStartTime
        ).segments.map(\.sourceRange)
        return segments.isEmpty ? .full(session.videoURL) : .trimmed(session.videoURL, segments: segments)
    }

    /// Grabs the thumbnail (empty on failure, the result is still saved), then saves. Nil if the save throws.
    private nonisolated static func save(
        _ session: AnalysisSession, to history: any HistoryRecording, thumbnails: any FrameImageProviding,
        videoSource: HistoryVideoSource?
    ) async -> UUID? {
        let thumbnail = (try? await HistoryThumbnail.jpegData(for: session, frames: thumbnails)) ?? Data()
        return try? await history.save(session, thumbnail: thumbnail, video: videoSource)
    }

    // MARK: Run

    private func apply(_ event: PhaseEvent) {
        let next = PhaseReducer.reduce(phase, event: event)
        if next != phase { phase = next }
    }

    /// Tears the player down first (pause, release the item), then deletes the copy. While the clip's history entry
    /// is still being written (thumbnail grab, keep-video clone, re-pick update), the deletion waits for it, so a shown
    /// result is saved complete even after reset, a new import or a failure. The wait is scheduled here, before the
    /// next import starts; that import copies into its own `<uuid>` directory, so it never waits for the old save.
    /// The deferred deletion is tracked in `historyTasks` (covered by `waitForInFlightWork()`); if the app dies first,
    /// the launch sweep removes the copy.
    private func discardWorkingCopy() {
        finishSharing()  // the diagnostics file belongs to the results being left
        playback.tearDown()
        let pendingEntry = historyEntry
        historyEntry = nil  // the next clip gets its own entry
        guard let clip = workingCopy else { return }
        workingCopy = nil
        guard let pendingEntry else {
            importer.discard(clip)
            return
        }
        let importer = importer
        track { [importer] in
            _ = await pendingEntry.value
            importer.discard(clip)
        }
    }

    private func isCurrent(_ run: Int) -> Bool { run == currentRun && !Task.isCancelled }

    private func receive(progress value: Double, run: Int) {
        if isCurrent(run) { apply(.progress(value)) }
    }

    /// Copy -> analyze (consuming progress meanwhile). Applies its outcome only while `run` is current.
    private func perform(run: Int, source: URL) async {
        let copy: URL
        do {
            copy = try await importer.importVideo(from: source)
        } catch {
            fail(run: run, error: error)
            return
        }
        guard isCurrent(run) else {
            importer.discard(copy)  // superseded or cancelled while copying
            return
        }
        workingCopy = copy
        apply(.imported)
        await analyze(run: run, copy: copy)
    }

    /// Analyzes the working copy (first run or "Analyze again"). Applies its outcome only while `run` is current.
    private func analyze(run: Int, copy: URL) async {
        do {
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
                    recordInHistory(session)
                }
            }
        } catch {
            fail(run: run, error: error)
        }
    }

    /// A current run threw: `.interrupted` (copy kept) after a background episode, else the mapped outcome.
    private func fail(run: Int, error: any Error) {
        guard isCurrent(run) else { return }
        if backgroundedRun == run, workingCopy != nil {
            backgroundedRun = nil
            apply(.interrupted)
            return
        }
        switch FailureMapping.outcome(for: error) {
        case .cancelled:
            apply(.cancelled)
        case .failure(let failure):
            apply(.failed(failure))
            discardWorkingCopy()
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
