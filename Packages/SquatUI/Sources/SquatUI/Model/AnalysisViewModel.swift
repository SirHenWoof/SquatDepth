import Foundation
import Observation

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
/// - Results load `playback` with the session (the overlay is built off the main actor).
@MainActor @Observable
public final class AnalysisViewModel {
    public private(set) var phase: Phase = .idle

    private let analyzer: any VideoAnalyzing
    private let importer: any VideoImporting

    /// Identifies the run whose results may still be applied. Bumped by every new import, `cancel()` and
    /// `reset()`, so anything a superseded or cancelled run delivers later is recognised and dropped.
    private var currentRun = 0
    /// Every task that has not finished yet, by run number (the current one and superseded stragglers).
    private var tasks: [Int: Task<Void, Never>] = [:]
    /// The app-owned copy of the clip behind the current phase; discarded on new import, reset, failure.
    private var workingCopy: URL?

    /// Playback of the current results (D4): `playback.load(session:)` when results arrive;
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

    /// Test seam: inject the playback model (with a fake player / build closure).
    init(analyzer: any VideoAnalyzing, importer: any VideoImporting, playback: PlaybackModel) {
        self.analyzer = analyzer
        self.importer = importer
        self.playback = playback
    }

    /// Starts the import-and-analyze flow for a picked file.
    public func importVideo(from url: URL) {
        currentRun += 1
        let run = currentRun
        for task in tasks.values { task.cancel() }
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
            currentRun += 1  // a straggler from a cancelled run must not resurrect itself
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
                apply(.finished(session))
                playback.load(session: session)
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
