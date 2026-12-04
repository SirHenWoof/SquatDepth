import Foundation
import ImageIO
import SquatCore
import Testing
@testable import SquatPipeline

@Suite("DebugSampling.indices")
struct DebugSamplingTests {
    @Test func twelveSamplesOver300Frames() throws {
        let idx = DebugSampling.indices(frameCount: 300, samples: 12)
        try #require(idx.count == 12)
        #expect(idx == idx.sorted() && Set(idx).count == 12)
        #expect((idx.first ?? 0) > 0)
        #expect((idx.last ?? 299) < 299)
        for (a, b) in zip(idx, idx.dropFirst()) { #expect(abs(Double(b - a) - 25) <= 1) }
        // bin centers: (i + 0.5) / 12 * 300 = 12.5, 37.5, ...
        #expect(abs(Double(idx[0]) - 12.5) <= 1 && abs(Double(idx[11]) - 287.5) <= 1)
    }

    @Test func singleSampleIsMiddle() {
        let idx = DebugSampling.indices(frameCount: 300, samples: 1)
        #expect(idx.count == 1)
        #expect(abs((idx.first ?? -100) - 150) <= 1)
    }

    @Test func moreSamplesThanFramesGivesEveryFrameOnce() {
        #expect(DebugSampling.indices(frameCount: 5, samples: 20) == [0, 1, 2, 3, 4])
        #expect(DebugSampling.indices(frameCount: 5, samples: 5) == [0, 1, 2, 3, 4])
        #expect(DebugSampling.indices(frameCount: 1, samples: 3) == [0])
    }

    @Test func zeroAndNegativeCases() {
        #expect(DebugSampling.indices(frameCount: 100, samples: 0).isEmpty)
        #expect(DebugSampling.indices(frameCount: 100, samples: -3).isEmpty)
        #expect(DebugSampling.indices(frameCount: 0, samples: 5).isEmpty)
        #expect(DebugSampling.indices(frameCount: -10, samples: 5).isEmpty)
    }

    @Test func deterministicSortedUniqueInRange() {
        for (n, s) in [(300, 12), (7, 3), (61, 60), (10, 9), (1000, 60)] {
            let a = DebugSampling.indices(frameCount: n, samples: s)
            #expect(a == DebugSampling.indices(frameCount: n, samples: s))
            #expect(a.count == s)
            #expect(a == a.sorted() && Set(a).count == a.count)
            #expect(a.allSatisfy { (0..<n).contains($0) })
        }
    }
}

/// Writer-level sampling tests. Poses are hand-built; video is a generated 640x360 clip rotated 90 degrees
/// (upright 360x640).
@Suite("DebugWriter sampling", .avExclusive)
struct DebugWriterSamplingTests {
    private let fps = 30.0
    private let frameCount = 60

    private func standing(count: Int) -> [PoseFrame] {
        (0..<count).map { i in
            func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }
            return PoseFrame(time: Double(i) / fps, keypoints: [
                .leftShoulder: k(0.5, 0.80), .leftHip: k(0.5, 0.55), .leftKnee: k(0.55, 0.40), .leftAnkle: k(0.5, 0.10),
            ])
        }
    }

    private func report(poses: [PoseFrame], aspect: Double = 360.0 / 640.0) -> DebugReport {
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: aspect)
        return DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: poses.count, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: aspect, configuration: analyzer.configuration)
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("debugsampling-\(UUID().uuidString)", isDirectory: true)
    }

    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func isSample(_ n: String) -> Bool {
        n.range(of: "^sample_[0-9]{3}_f[0-9]{4,}\\.png\\z", options: .regularExpression) != nil
    }

    private func pngSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) == 1,
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return (img.width, img.height)
    }

    @Test func standingPersonNoRepsWritesFiveSamplesAndNoKeyFrames() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let debug = report(poses: standing(count: frameCount))
        try #require(debug.trace.keyFrames().isEmpty, "standing still must have no key frames")

        let result = try await DebugWriter.write(debug, clipName: "stand", videoURL: video, outputDirectory: out, sampleCount: 5)
        let all = names(out)
        let samples = all.filter(isSample)
        #expect(samples.count == 5)
        #expect(all.filter { $0.hasSuffix(".png") }.count == 5, "no key-frame PNGs expected")
        #expect(!all.contains { $0.hasPrefix("keyframe_") })
        #expect(result.keyFrames.isEmpty)
        // 1-based numbering
        #expect(samples.map { String($0.prefix(10)) } == (1...5).map { String(format: "sample_%03d", $0) })
        for s in samples { #expect(pngSize(out.appendingPathComponent(s)) != nil ? pngSize(out.appendingPathComponent(s))! == (360, 640) : false) }

        let html = try String(contentsOf: result.index, encoding: .utf8)
        #expect(html.contains("Samples"))
        for s in samples { #expect(html.contains(s), "index.html must link \(s)") }
        // time order within the Samples section
        if let sec = html.range(of: "Samples") {
            let tail = String(html[sec.lowerBound...])
            let pos = samples.compactMap { tail.range(of: $0)?.lowerBound }
            #expect(pos.count == 5 && pos == pos.sorted())
        }
    }

    @Test func nothingDetectedWritesFourSamplesWithValidPNGs() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let empty = (0..<frameCount).map { PoseFrame(time: Double($0) / fps, keypoints: [:]) }

        let result = try await DebugWriter.write(
            report(poses: empty), clipName: "none", videoURL: video, outputDirectory: out, sampleCount: 4)
        let samples = names(out).filter(isSample)
        #expect(samples.count == 4)
        for s in samples {
            let size = pngSize(out.appendingPathComponent(s))
            #expect(size != nil && size! == (360, 640), "\(s) must be a valid 360x640 PNG")
        }
        let html = try String(contentsOf: result.index, encoding: .utf8)
        #expect(html.contains("Samples"))
        for s in samples { #expect(html.contains(s)) }
    }

    @Test func partialJointsWithoutChosenSideStillWriteSamples() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        // Only shoulders and one wrist: insufficient data, no side.
        let poses = (0..<frameCount).map { i in
            PoseFrame(time: Double(i) / fps, keypoints: [
                .leftShoulder: Keypoint(x: 0.4, y: 0.7, confidence: 0.9),
                .rightShoulder: Keypoint(x: 0.6, y: 0.7, confidence: 0.3),
            ])
        }
        let debug = report(poses: poses)
        try #require(debug.trace.sideUsed == nil)
        _ = try await DebugWriter.write(debug, clipName: "partial", videoURL: video, outputDirectory: out, sampleCount: 3)
        #expect(names(out).filter(isSample).count == 3)
    }

    @Test func sampleCountZeroWritesNoSamplesAndNoSamplesSection() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let result = try await DebugWriter.write(
            report(poses: standing(count: frameCount)), clipName: "stand", videoURL: video, outputDirectory: out, sampleCount: 0)
        #expect(names(out).filter(isSample).isEmpty)
        #expect(names(out).filter { $0.hasSuffix(".png") }.isEmpty)
        #expect(result.pngs.isEmpty)
        let html = try String(contentsOf: result.index, encoding: .utf8)
        #expect(!html.contains("sample_"))
    }

    @Test func cleanupRemovesStaleSamplesButNotUserFiles() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: video) }
        let out = tempDir()
        defer { try? FileManager.default.removeItem(at: out) }
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let stale = ["sample_099_f0001.png", "sample_001_f12345.png"]
        let keep = ["sample_notes.png", "sample_1_f0001.png", "sample_001_f001.png", "sample_001_f0001.png.bak",
                    "my_sample_001_f0001.png", "notes.txt"]
        for n in stale + keep { try Data("x".utf8).write(to: out.appendingPathComponent(n)) }

        // sampleCount 0: stale samples are still removed.
        _ = try await DebugWriter.write(
            report(poses: standing(count: frameCount)), clipName: "c", videoURL: video, outputDirectory: out, sampleCount: 0)
        for n in stale { #expect(!fm.fileExists(atPath: out.appendingPathComponent(n).path), "\(n) should be removed") }
        for n in keep { #expect(fm.fileExists(atPath: out.appendingPathComponent(n).path), "\(n) must be kept") }

        // With samples: stale ones from an earlier run do not linger beside the new ones.
        try Data("x".utf8).write(to: out.appendingPathComponent("sample_077_f0009.png"))
        _ = try await DebugWriter.write(
            report(poses: standing(count: frameCount)), clipName: "c", videoURL: video, outputDirectory: out, sampleCount: 2)
        #expect(names(out).filter(isSample).count == 2)
        #expect(!fm.fileExists(atPath: out.appendingPathComponent("sample_077_f0009.png").path))
        #expect(fm.fileExists(atPath: out.appendingPathComponent("sample_notes.png").path))
    }
}

/// CLI argument validation, run against the built squat-cli binary (usage errors exit before any video work).
@Suite("squat-cli --sample", .avExclusive)
struct CLISampleArgumentTests {
    private func cliBinary() -> URL? {
        var dir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        for _ in 0..<3 {
            let c = dir.appendingPathComponent("squat-cli")
            if FileManager.default.isExecutableFile(atPath: c.path) { return c }
            dir.deleteLastPathComponent()
        }
        return nil
    }
    private final class BundleToken {}

    private func exitCode(_ args: [String]) throws -> Int32 {
        let bin = try #require(cliBinary(), "squat-cli binary not found next to the test bundle (run `swift build` first)")
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    @Test func sampleWithoutDebugIsUsageError() throws {
        #expect(try exitCode(["--sample", "5", "x.mov"]) == 2)
    }

    @Test func sampleOutOfRangeOrMalformedIsUsageError() throws {
        for bad in ["0", "61", "-1", "abc", "2.5", ""] {
            #expect(try exitCode(["--debug", "--sample", bad, "/nonexistent.mov"]) == 2, "--sample \(bad)")
        }
        #expect(try exitCode(["--debug", "--sample"]) == 2)
    }

    @Test func validSampleBoundsAreAccepted() throws {
        // Valid N passes parsing, then fails on the missing file with exit 1 (not 2).
        for ok in ["1", "60"] {
            #expect(try exitCode(["--debug", "--sample", ok, "/nonexistent.mov"]) == 1, "--sample \(ok)")
        }
    }
}
