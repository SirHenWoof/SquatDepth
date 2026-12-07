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

/// Production analyzer: `PosePipeline.detectCandidates` (forwarding progress) then
/// `PosePipeline.reportWithSelection(from:choice: .automatic)`.
public struct LiveVideoAnalyzer: VideoAnalyzing {
    public var processor: VideoProcessor
    public var analyzer: SquatAnalyzer
    /// Per-frame people source; Vision when nil (tests inject scripted detections).
    public var candidateSource: CandidateSource?
    /// Awaited before each Vision call (D1 background pause); nil = never pauses.
    public var pauseGate: PauseGate?
    /// Replaces the probed asset duration (tests only). TODO(engineer): pass to `VideoProbe.probe`.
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
