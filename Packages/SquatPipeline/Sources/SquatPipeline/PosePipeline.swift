import Foundation
import SquatCore

// STUB (tester): declarations only.

/// End-to-end: video file -> VideoProcessor + VisionPoseProvider -> SquatAnalyzer.
public enum PosePipeline {
    /// Result times (e.g. `RepResult.bottomTime`) are on the NORMALIZED timeline (first frame = 0).
    public static func analyze(
        videoAt url: URL,
        progress: AsyncStream<Double>.Continuation? = nil
    ) async throws -> AnalysisResult {
        throw PipelineStubError.notImplemented
    }
}
