import Foundation
import SquatCore
import SquatPipeline
@testable import SquatUI

/// Builders for synthetic values (no video, no Vision).
enum Fixtures {
    static func rep(
        _ verdict: DepthVerdict = .pass, angle: Double? = 92, bottom: TimeInterval = 1.5,
        duration: TimeInterval = 2.4, confidence: Double = 0.86,
        reason: RepUncertaintyReason? = nil
    ) -> RepResult {
        RepResult(
            verdict: verdict, minHipKneeAnkleAngleDegrees: angle, bottomTime: bottom, duration: duration,
            confidence: confidence, uncertaintyReason: reason)
    }

    static func selection(_ status: SubjectSelection.Status) -> SubjectSelection {
        var s = SubjectSelection.empty
        s.status = status
        return s
    }

    /// A tiny but non-empty candidate set so retention can be checked by equality.
    static func candidates(frames: Int = 3, aspect: Double = 0.5625, originalStart: TimeInterval = 0.25) -> CandidateSet {
        let person = PersonDetection(joints: [.leftHip: Keypoint(x: 0.5, y: 0.5, confidence: 0.9)])
        return CandidateSet(
            times: (0..<frames).map { Double($0) / 30 }, candidates: Array(repeating: [person], count: frames),
            imageAspectRatio: aspect, originalStartTime: originalStart)
    }

    static func diagnostics(originalStart: TimeInterval = 0.25) -> PipelineDiagnostics {
        PipelineDiagnostics(
            frameCount: 3, framesWithLegDetected: 3, detectionRate: 1, originalStartTime: originalStart,
            processingTime: 0.1)
    }

    static func session(
        url: URL = URL(fileURLWithPath: "/fake/imports/clip.mov"),
        analysis: AnalysisResult = AnalysisResult(reps: [rep()], warnings: [], sideUsed: .left),
        status: SubjectSelection.Status = .chosen,
        choice: SubjectChoice = .automatic,
        candidates: CandidateSet = Fixtures.candidates()
    ) -> AnalysisSession {
        AnalysisSession(
            videoURL: url, candidates: candidates, selection: selection(status), choice: choice,
            report: PipelineReport(analysis: analysis, diagnostics: diagnostics()),
            analyzerConfiguration: SquatAnalyzer.Configuration())
    }

    static func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SquatUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
