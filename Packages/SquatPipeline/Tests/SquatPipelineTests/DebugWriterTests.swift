import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Smoke tests for the debug bundle. Poses are hand-built (no Vision); the video is a generated clip.
@Suite("DebugWriter", .avExclusive)
struct DebugWriterTests {
    private let fps = 30.0
    private let frameCount = 60

    /// One clean squat on the left side: hip drops below the knee and returns.
    private func squatFrames(count: Int) -> [PoseFrame] {
        (0..<count).map { i in
            let t = Double(i) / fps
            let phase = min(max((t - 0.5) / 1.0, 0), 1)  // 0.5s...1.5s
            let bump = sin(phase * .pi)
            func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }
            return PoseFrame(time: t, keypoints: [
                .leftShoulder: k(0.5, 0.80), .leftHip: k(0.5, 0.55 - 0.27 * bump),
                .leftKnee: k(0.55, 0.40), .leftAnkle: k(0.5, 0.10),
            ])
        }
    }

    private func debugReport(poses: [PoseFrame], aspect: Double) -> DebugReport {
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: aspect)
        return DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: poses.count, framesWithLegDetected: poses.count, detectionRate: 1,
                originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: aspect, configuration: analyzer.configuration)
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("debugwriter-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func writesCSVSummaryPNGsAndIndex() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }

        let debug = debugReport(poses: squatFrames(count: frameCount), aspect: 360.0 / 640.0)
        let keyFrames = debug.trace.keyFrames()
        try #require(!keyFrames.isEmpty, "the hand-built squat must produce key frames")

        let result = try await DebugWriter.write(debug, clipName: "clip", videoURL: video, outputDirectory: out)

        let csv = try String(contentsOf: result.csv, encoding: .utf8)
        let rows = csv.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(rows.count == frameCount + 1)  // header + every frame
        #expect(rows[0].hasPrefix("index,time,hip_x"))
        #expect(rows.dropFirst().allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count == 19 })  // was 18; plan decision 7 appends chosen_track

        let summary = try String(contentsOf: result.summary, encoding: .utf8)
        for needle in ["side: left", "thighLength:", "baselineY:", "minExcursion:", "depthBand:", "reps: 1", "warnings:"] {
            #expect(summary.contains(needle), "summary missing \(needle)")
        }

        #expect(result.pngs.count == keyFrames.count)
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".png") }
        #expect(onDisk.count == keyFrames.count)
        #expect(result.pngs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        let html = try String(contentsOf: result.index, encoding: .utf8)
        #expect(result.pngs.allSatisfy { html.contains($0.lastPathComponent) })
    }

    @Test func holeAtBottomWritesHolePNGInsteadOfBottom() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }

        // Drop the ankle across the whole bottom of the squat (peak is at t = 1.0s, frame 30). The hip
        // survives, so the rep is still found, but every bottom-phase frame is a hole (a missing joint).
        var poses = squatFrames(count: frameCount)
        for i in 18..<42 {
            var kp = poses[i].keypoints
            kp[.leftAnkle] = nil
            poses[i] = PoseFrame(time: poses[i].time, keypoints: kp)
        }
        let debug = debugReport(poses: poses, aspect: 16.0 / 9.0)
        let keyFrames = debug.trace.keyFrames()
        try #require(keyFrames.contains { $0.reason == .hole }, "blanked bottom must yield a hole key frame")
        #expect(!keyFrames.contains { $0.reason == .bottom })

        let result = try await DebugWriter.write(debug, clipName: "hole", videoURL: video, outputDirectory: out)
        let names = result.pngs.map(\.lastPathComponent)
        #expect(names.contains { $0.hasSuffix("_hole.png") })
        #expect(!names.contains { $0.hasSuffix("_bottom.png") })
        #expect(result.pngs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func csvLeavesNilKeypointsEmptyWithNineteenColumns() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: 20)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }

        let empty = (0..<20).map { PoseFrame(time: Double($0) / fps, keypoints: [:]) }
        let result = try await DebugWriter.write(
            debugReport(poses: empty, aspect: 16.0 / 9.0), clipName: "nil", videoURL: video, outputDirectory: out)
        let csv = try String(contentsOf: result.csv, encoding: .utf8)
        let rows = csv.split(separator: "\n", omittingEmptySubsequences: true).dropFirst()
        #expect(rows.count == 20)
        for row in rows {
            let cols = row.split(separator: ",", omittingEmptySubsequences: false)
            #expect(cols.count == 19)  // was 18; plan decision 7 appends chosen_track
            // index and time are present; hip_x (column 2) onward is empty for a frame with no keypoints.
            #expect(!cols[0].isEmpty && !cols[1].isEmpty)
            #expect(cols[2].isEmpty, "hip_x should be an empty field, got \(cols[2])")
        }
    }

    @Test func nothingDetectedWritesNoPNGs() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: 20)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }

        let empty = (0..<20).map { PoseFrame(time: Double($0) / fps, keypoints: [:]) }
        let debug = debugReport(poses: empty, aspect: 16.0 / 9.0)
        let result = try await DebugWriter.write(debug, clipName: "empty", videoURL: video, outputDirectory: out)

        #expect(result.keyFrames.isEmpty && result.pngs.isEmpty)
        let csv = try String(contentsOf: result.csv, encoding: .utf8)
        #expect(csv.split(separator: "\n").count == 21)
        #expect(try String(contentsOf: result.summary, encoding: .utf8).contains("no PNGs written"))
        #expect(FileManager.default.fileExists(atPath: result.index.path))
    }
}
