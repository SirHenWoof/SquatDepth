import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// END-TO-END (real video decoding): the only suite that decodes a file. Vision is replaced by a scripted
/// candidate source, so no model runs. The scripted person just stands still (rep detection is covered in
/// SquatPipeline's own tests); this checks the wiring of `LiveVideoAnalyzer`.
@Suite("End-to-end (real decoding, scripted candidates)", .timeLimit(.minutes(1)))
struct EndToEndTests {
    static let standing: [Joint: Keypoint] = [
        .nose: Keypoint(x: 0.5, y: 0.9, confidence: 0.9), .neck: Keypoint(x: 0.5, y: 0.8, confidence: 0.9),
        .leftShoulder: Keypoint(x: 0.5, y: 0.8, confidence: 0.9), .rightShoulder: Keypoint(x: 0.5, y: 0.8, confidence: 0.9),
        .leftHip: Keypoint(x: 0.5, y: 0.5, confidence: 0.9), .rightHip: Keypoint(x: 0.5, y: 0.5, confidence: 0.9),
        .leftKnee: Keypoint(x: 0.5, y: 0.3, confidence: 0.9), .rightKnee: Keypoint(x: 0.5, y: 0.3, confidence: 0.9),
        .leftAnkle: Keypoint(x: 0.5, y: 0.1, confidence: 0.9), .rightAnkle: Keypoint(x: 0.5, y: 0.1, confidence: 0.9),
    ]

    @Test func liveAnalyzerRunsDetectionThenSelectionAndForwardsProgress() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 75)  // 2.5 s: above the 2 s minimum (T1.4b)
        defer { try? FileManager.default.removeItem(at: url) }
        let person = Self.standing
        let analyzer = LiveVideoAnalyzer(candidateSource: { _ in [person] })

        var continuation: AsyncStream<Double>.Continuation!
        let stream = AsyncStream<Double> { continuation = $0 }
        let collector = Task { var values: [Double] = []; for await v in stream { values.append(v) }; return values }

        let session = try await analyzer.analyze(videoAt: url, progress: continuation)
        let progress = await collector.value  // returns only if the stream was finished

        #expect(session.videoURL == url)
        #expect(session.choice == .automatic)
        #expect(session.candidates.times.count == 75)
        #expect(session.candidates.candidates.allSatisfy { $0.count == 1 })
        #expect(progress.last == 1.0)
        #expect(progress == progress.sorted())

        let expected = PosePipeline.reportWithSelection(from: session.candidates, choice: .automatic)
        #expect(session.selection == expected.selection)
        #expect(session.report.analysis == expected.report.analysis)
        #expect(session.report.diagnostics.originalStartTime == session.candidates.originalStartTime)
        #expect(session.analyzerConfiguration == SquatAnalyzer.Configuration())
    }

    @Test func liveAnalyzerMapsMissingFileToProcessorError() async {
        let analyzer = LiveVideoAnalyzer(candidateSource: { _ in [] })
        var continuation: AsyncStream<Double>.Continuation!
        _ = AsyncStream<Double> { continuation = $0 }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).mov")
        await #expect(throws: VideoProcessorError.fileNotFound) {
            try await analyzer.analyze(videoAt: missing, progress: continuation)
        }
    }
}
