import Foundation
import SquatCore

/// Counters and timings describing how well a video was processed.
public struct PipelineDiagnostics: Sendable, Equatable {
    /// Frames kept after downsampling to the frame-rate cap.
    public var frameCount: Int
    /// Frames in which hip, knee and ankle of one side were all detected with usable confidence.
    public var framesWithLegDetected: Int
    /// `framesWithLegDetected / frameCount` (0 when there are no frames).
    public var detectionRate: Double
    /// Source-file PTS (seconds) of the first kept frame, before normalization to 0.
    public var originalStartTime: TimeInterval
    /// Wall-clock seconds spent decoding, running Vision and analyzing.
    public var processingTime: TimeInterval

    public init(
        frameCount: Int, framesWithLegDetected: Int, detectionRate: Double,
        originalStartTime: TimeInterval, processingTime: TimeInterval
    ) {
        self.frameCount = frameCount
        self.framesWithLegDetected = framesWithLegDetected
        self.detectionRate = detectionRate
        self.originalStartTime = originalStartTime
        self.processingTime = processingTime
    }
}

/// Analysis plus the diagnostics gathered while producing it.
public struct PipelineReport: Sendable, Equatable {
    public var analysis: AnalysisResult
    public var diagnostics: PipelineDiagnostics

    public init(analysis: AnalysisResult, diagnostics: PipelineDiagnostics) {
        self.analysis = analysis
        self.diagnostics = diagnostics
    }
}

/// Everything the debug writer needs about one processed clip.
public struct DebugReport: Sendable, Equatable {
    public var report: PipelineReport
    public var trace: AnalysisTrace
    /// The pose frames as produced by the video processor (index i == video frame index i).
    public var poseFrames: [PoseFrame]
    public var imageAspectRatio: Double
    public var configuration: SquatAnalyzer.Configuration

    public init(report: PipelineReport, trace: AnalysisTrace, poseFrames: [PoseFrame],
                imageAspectRatio: Double, configuration: SquatAnalyzer.Configuration) {
        self.report = report
        self.trace = trace
        self.poseFrames = poseFrames
        self.imageAspectRatio = imageAspectRatio
        self.configuration = configuration
    }
}

/// End-to-end: video file -> VideoProcessor + VisionPoseProvider -> SquatAnalyzer.
public enum PosePipeline {
    /// Convenience over `report(videoAt:...)` that returns only the analysis.
    /// Result times (e.g. `RepResult.bottomTime`) are on the NORMALIZED timeline (first frame = 0).
    public static func analyze(
        videoAt url: URL,
        progress: AsyncStream<Double>.Continuation? = nil
    ) async throws -> AnalysisResult {
        try await report(videoAt: url, progress: progress).analysis
    }

    /// Runs the full pipeline and returns the analysis with diagnostics.
    ///
    /// Throws `VideoProcessorError` for missing/unreadable files and `CancellationError` when the
    /// calling task is cancelled.
    /// - Parameters:
    ///   - url: Video file.
    ///   - processor: Frame reader configuration (downsampling, frame-rate cap).
    ///   - analyzer: Analyzer (and thresholds) to apply to the keypoint series.
    ///   - progress: Optional progress stream (0...1); always finished.
    public static func report(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        progress: AsyncStream<Double>.Continuation? = nil
    ) async throws -> PipelineReport {
        let started = ContinuousClock.now
        let processed = try await detectPoses(videoAt: url, processor: processor, progress: progress)
        let analysis = analyzer.analyze(frames: processed.poseFrames, imageAspectRatio: processed.imageAspectRatio)
        return PipelineReport(
            analysis: analysis,
            diagnostics: diagnostics(processed, analyzer: analyzer, started: started))
    }

    /// Like `report`, but also keeps the per-frame `AnalysisTrace` and the raw pose frames so a debug
    /// writer can inspect them. `debug.report.analysis` equals what `report` returns (one shared
    /// analyzer implementation). Holds all PoseFrames (small) but never video frames.
    public static func debugReport(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        progress: AsyncStream<Double>.Continuation? = nil
    ) async throws -> DebugReport {
        let started = ContinuousClock.now
        let processed = try await detectPoses(videoAt: url, processor: processor, progress: progress)
        let (analysis, trace) = analyzer.analyzeWithTrace(
            frames: processed.poseFrames, imageAspectRatio: processed.imageAspectRatio)
        return DebugReport(
            report: PipelineReport(analysis: analysis, diagnostics: diagnostics(processed, analyzer: analyzer, started: started)),
            trace: trace, poseFrames: processed.poseFrames, imageAspectRatio: processed.imageAspectRatio,
            configuration: analyzer.configuration)
    }

    private static func detectPoses(
        videoAt url: URL, processor: VideoProcessor, progress: AsyncStream<Double>.Continuation?
    ) async throws -> VideoProcessingResult {
        // One provider per video: it holds subject-continuity state.
        let provider = VisionPoseProvider()
        let processed = try await processor.process(url: url, progress: progress) { frame in
            try await provider.detect(in: frame)
        }
        try Task.checkCancellation()
        return processed
    }

    private static func diagnostics(
        _ processed: VideoProcessingResult, analyzer: SquatAnalyzer, started: ContinuousClock.Instant
    ) -> PipelineDiagnostics {
        let floor = analyzer.configuration.validConfidence
        let detected = processed.poseFrames.filter { hasWholeLeg($0, minConfidence: floor) }.count
        let total = processed.poseFrames.count
        let elapsed = started.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return PipelineDiagnostics(
            frameCount: total,
            framesWithLegDetected: detected,
            detectionRate: total > 0 ? Double(detected) / Double(total) : 0,
            originalStartTime: processed.originalStartTime,
            processingTime: seconds)
    }

    /// True when one side has hip, knee and ankle all at or above `minConfidence`.
    static func hasWholeLeg(_ frame: PoseFrame, minConfidence: Double) -> Bool {
        func ok(_ j: Joint) -> Bool { (frame.keypoints[j]?.confidence ?? 0) >= minConfidence }
        return (ok(.leftHip) && ok(.leftKnee) && ok(.leftAnkle))
            || (ok(.rightHip) && ok(.rightKnee) && ok(.rightAnkle))
    }
}
