import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Regression: stale-file cleanup in DebugWriter.write must only remove REGULAR FILES whose names match
/// the generated patterns exactly. It must never delete directories (recursively), names with a trailing
/// newline (regex `$` matches before it), or follow symlinks to their targets.
@Suite("DebugWriter stale cleanup safety", .avExclusive)
struct DebugCleanupRegressionTests {
    private static let patterns: [(label: String, exact: String, newline: String)] = [
        ("sample", "sample_001_f0001.png", "sample_003_f0003.png\n"),
        ("keyframe", "keyframe_001_f0001_bottom.png", "keyframe_002_f0002_standing.png\n"),
    ]

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("debugcleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Standing still: no key frames and no samples requested, so no video is read or rendered.
    private func runWrite(into out: URL) async throws {
        let fps = 30.0
        let poses = (0..<30).map { i -> PoseFrame in
            func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }
            return PoseFrame(time: Double(i) / fps, keypoints: [
                .leftShoulder: k(0.5, 0.80), .leftHip: k(0.5, 0.55), .leftKnee: k(0.55, 0.40), .leftAnkle: k(0.5, 0.10),
            ])
        }
        let analyzer = SquatAnalyzer()
        let aspect = 360.0 / 640.0
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: aspect)
        let debug = DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: poses.count, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: aspect, configuration: analyzer.configuration)
        try #require(debug.trace.keyFrames().isEmpty)
        _ = try await DebugWriter.write(
            debug, clipName: "c", videoURL: out.appendingPathComponent("no-such-video.mov"),
            outputDirectory: out, sampleCount: 0)
    }

    @Test(arguments: patterns)
    func directoryWithMatchingNameKeepsContents(p: (label: String, exact: String, newline: String)) async throws {
        let out = try tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let dir = out.appendingPathComponent(p.exact, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let inner = dir.appendingPathComponent("precious.txt")
        try "keep me".write(to: inner, atomically: true, encoding: .utf8)

        try await runWrite(into: out)

        #expect(FileManager.default.fileExists(atPath: inner.path), "\(p.label): file inside matching-name directory was deleted")
        #expect((try? String(contentsOf: inner, encoding: .utf8)) == "keep me")
    }

    @Test(arguments: patterns)
    func trailingNewlineNameSurvives(p: (label: String, exact: String, newline: String)) async throws {
        let out = try tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let file = out.appendingPathComponent(p.newline)
        try "keep me".write(to: file, atomically: true, encoding: .utf8)

        try await runWrite(into: out)

        #expect(FileManager.default.fileExists(atPath: file.path), "\(p.label): file named with trailing newline was deleted")
    }

    @Test(arguments: patterns)
    func symlinkTargetSurvives(p: (label: String, exact: String, newline: String)) async throws {
        let out = try tempDir()
        let elsewhere = try tempDir()
        defer {
            try? FileManager.default.removeItem(at: out)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        // Target is a regular file and a directory with contents; the link itself may be removed or left.
        let targetFile = elsewhere.appendingPathComponent("target.txt")
        try "keep me".write(to: targetFile, atomically: true, encoding: .utf8)
        let targetDir = elsewhere.appendingPathComponent("targetdir", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let inner = targetDir.appendingPathComponent("inner.txt")
        try "keep me".write(to: inner, atomically: true, encoding: .utf8)

        let name2 = p.exact.replacingOccurrences(of: "_001_", with: "_002_")
        try FileManager.default.createSymbolicLink(at: out.appendingPathComponent(p.exact), withDestinationURL: targetFile)
        try FileManager.default.createSymbolicLink(at: out.appendingPathComponent(name2), withDestinationURL: targetDir)

        try await runWrite(into: out)

        #expect((try? String(contentsOf: targetFile, encoding: .utf8)) == "keep me", "\(p.label): symlink target file lost")
        #expect((try? String(contentsOf: inner, encoding: .utf8)) == "keep me", "\(p.label): symlink target dir contents lost")
    }

    @Test(arguments: patterns)
    func exactStaleRegularFilesAreStillRemovedAndUserFilesSurvive(p: (label: String, exact: String, newline: String)) async throws {
        let out = try tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let stale = out.appendingPathComponent(p.exact)
        try Data([1, 2, 3]).write(to: stale)
        let notes = out.appendingPathComponent("notes.txt")
        try "mine".write(to: notes, atomically: true, encoding: .utf8)
        let nearMiss = out.appendingPathComponent("x" + p.exact)
        try "mine".write(to: nearMiss, atomically: true, encoding: .utf8)

        try await runWrite(into: out)

        #expect(!FileManager.default.fileExists(atPath: stale.path), "\(p.label): stale generated file was not removed")
        #expect(FileManager.default.fileExists(atPath: notes.path), "notes.txt was deleted")
        #expect(FileManager.default.fileExists(atPath: nearMiss.path), "near-miss name was deleted")
    }
}
