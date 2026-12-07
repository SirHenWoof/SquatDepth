import Foundation
import SquatCore
import SquatPipeline

/// Runs the whole pipeline for one video and returns a retained session.
///
/// Contract: `progress` receives non-decreasing values in 0...1 and the implementation ALWAYS finishes it
/// (success, error, cancellation), mirroring `PosePipeline`. Throws `VideoProcessorError`,
/// `CancellationError` when the calling task is cancelled, or any source error unchanged.
public protocol VideoAnalyzing: Sendable {
    func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession
}

/// Production analyzer: `VideoProbe.probe` (cheap, no decode), then `PosePipeline.detectCandidates`
/// (forwarding progress), then `PosePipeline.reportWithSelection(from:choice: .automatic)`.
/// The probe rejects a clip before Vision runs: its `VideoProcessorError`s pass through unchanged,
/// a duration below `VideoProbe.minDuration` throws `AnalysisFailure.tooShort` and one above
/// `VideoProbe.maxDuration` throws `AnalysisFailure.tooLong` (exactly 2 s and 10 min are accepted).
public struct LiveVideoAnalyzer: VideoAnalyzing {
    public var processor: VideoProcessor
    public var analyzer: SquatAnalyzer
    /// Per-frame people source; Vision when nil (tests inject scripted detections).
    public var candidateSource: CandidateSource?
    /// Awaited before each Vision call (D1 background pause); nil = never pauses.
    public var pauseGate: PauseGate?
    /// Replaces the probed asset duration (tests only); passed to `VideoProbe.probe`.
    public var probeDurationProvider: (@Sendable (URL) async throws -> TimeInterval)?

    public init(
        processor: VideoProcessor = VideoProcessor(), analyzer: SquatAnalyzer = SquatAnalyzer(),
        candidateSource: CandidateSource? = nil, pauseGate: PauseGate? = nil,
        probeDurationProvider: (@Sendable (URL) async throws -> TimeInterval)? = nil
    ) {
        self.pauseGate = pauseGate
        self.probeDurationProvider = probeDurationProvider
        self.processor = processor
        self.analyzer = analyzer
        self.candidateSource = candidateSource
    }

    public func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
        // The pipeline finishes `progress` itself; this guarantees it on every other exit path too.
        defer { progress.finish() }
        let probe = try await VideoProbe.probe(url, durationProvider: probeDurationProvider)
        if probe.duration < VideoProbe.minDuration { throw AnalysisFailure.tooShort }
        if probe.duration > VideoProbe.maxDuration { throw AnalysisFailure.tooLong }
        try Task.checkCancellation()
        let candidates = try await PosePipeline.detectCandidates(
            videoAt: url, processor: processor, progress: progress, candidateSource: candidateSource,
            pauseGate: pauseGate)
        try Task.checkCancellation()
        let result = PosePipeline.reportWithSelection(from: candidates, choice: .automatic, analyzer: analyzer)
        return AnalysisSession(
            videoURL: url, candidates: candidates, selection: result.selection, choice: .automatic,
            report: result.report, analyzerConfiguration: analyzer.configuration)
    }
}
