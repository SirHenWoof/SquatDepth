import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Task T0.1: `squat-cli --timing` and the optional stage-timing callback in `PosePipeline`.
///
/// CONTRACT
///  * `PipelineStage` (open, decodeConvert, vision, linkScore, analyze) and `StageTimingHandler`.
///  * `PosePipeline.detectCandidates(..., stageTiming:)` reports .open, .decodeConvert, .vision (each once, in
///    that order); `report(videoAt:..., stageTiming:)` reports all five in `allCases` order;
///    `report(from:selection:choice:analyzer:stageTiming:)` reports .analyze. Durations are finite and >= 0.
///    `.vision` covers at least the time spent inside the candidate source.
///  * The callback never changes results; `PipelineDiagnostics` (and its Equatable) are untouched.
///  * `TimingOutput.lines` / `StageTimings` JSON encoding: see the stub docs in PosePipeline.swift.
///  * CLI: `--timing` appends the 8 timing lines to stdout; with `--json` adds a top-level `timing` object
///    (keys open, decodeConvert, vision, linkScore, analyze, total, framesPerSecond, peakFootprintMB).
///    Without the flag stdout/JSON are byte-identical to before (no `timing` text or key).
/// FAILING FIRST: the callback never fires, `TimingOutput.lines` is empty, JSON encoding is empty, and the
/// CLI rejects `--timing` as an unknown option.

private let sample = StageTimings(
    open: 0.0123, decodeConvert: 1.0, vision: 2.0, linkScore: 0.003, analyze: 0.004,
    total: 3.5, frameCount: 300, peakFootprintMB: 123.46)

// MARK: - Pure formatting

@Suite("TimingOutput")
struct TimingOutputTests {
    @Test func textLinesAreInOrderAndFormatted() {
        #expect(TimingOutput.lines(sample) == [
            "timing open: 0.012s",
            "timing decode+convert: 1.000s",
            "timing vision: 2.000s",
            "timing link/score: 0.003s",
            "timing analyze: 0.004s",
            "timing total: 3.500s",
            "timing frames/s: 85.7",
            "timing peak footprint: 123.5 MB",
        ])
    }

    @Test func framesPerSecondIsZeroForZeroTotal() {
        var t = sample
        t.total = 0
        #expect(t.framesPerSecond == 0)
        #expect(TimingOutput.lines(t).contains("timing frames/s: 0.0"))
    }

    @Test func jsonHasExactlyTheDocumentedKeys() throws {
        let data = try JSONEncoder().encode(sample)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(obj.keys) == ["open", "decodeConvert", "vision", "linkScore", "analyze", "total",
                                  "framesPerSecond", "peakFootprintMB"], "keys: \(obj.keys.sorted())")
        #expect(obj["total"] as? Double == 3.5)
        #expect(obj["vision"] as? Double == 2.0)
        #expect((obj["framesPerSecond"] as? Double).map { abs($0 - 300 / 3.5) < 1e-9 } == true)
        #expect(obj["peakFootprintMB"] as? Double == 123.46)
    }
}

// MARK: - Pipeline callback

@Suite("PosePipeline stage timing", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct PipelineStageTimingTests {
    private func scripted(delay: Duration = .milliseconds(5)) -> CandidateSource {
        { _ in try await Task.sleep(for: delay); return [] }
    }

    @Test func detectCandidatesReportsOpenDecodeVisionOnceInOrder() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let seen = Recorder<StageSample>()
        _ = try await PosePipeline.detectCandidates(
            videoAt: video, candidateSource: scripted(), stageTiming: { seen.append(StageSample($0, $1)) })
        #expect(seen.all.map(\.stage) == [.open, .decodeConvert, .vision])
        #expect(seen.all.allSatisfy { $0.seconds.isFinite && $0.seconds >= 0 })
        let vision = try #require(seen.all.first { $0.stage == .vision })
        #expect(vision.seconds >= 0.04, "10 frames x 5 ms inside the source, got \(vision.seconds)")
    }

    @Test func fullReportReportsAllFiveStagesInOrder() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let seen = Recorder<StageSample>()
        _ = try await PosePipeline.report(
            videoAt: video, candidateSource: scripted(), stageTiming: { seen.append(StageSample($0, $1)) })
        #expect(seen.all.map(\.stage) == PipelineStage.allCases)
        #expect(seen.all.allSatisfy { $0.seconds.isFinite && $0.seconds >= 0 })
    }

    @Test func reportFromSelectionReportsAnalyzeOnce() async throws {
        let set = CandidateSet(times: [0, 0.1, 0.2], candidates: [[], [], []], imageAspectRatio: 1, originalStartTime: 0)
        let selection = SubjectSelection.select(from: set)
        let seen = Recorder<StageSample>()
        _ = PosePipeline.report(from: set, selection: selection, choice: .automatic, analyzer: SquatAnalyzer(),
                                stageTiming: { seen.append(StageSample($0, $1)) })
        #expect(seen.all.map(\.stage) == [.analyze])
    }

    @Test func callbackDoesNotChangeResults() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        var plain = try await PosePipeline.report(videoAt: video, candidateSource: scripted(delay: .zero))
        var timed = try await PosePipeline.report(
            videoAt: video, candidateSource: scripted(delay: .zero), stageTiming: { _, _ in })
        plain.diagnostics.processingTime = 0
        timed.diagnostics.processingTime = 0
        #expect(plain == timed)
    }
}

private struct StageSample: Sendable {
    var stage: PipelineStage
    var seconds: TimeInterval
    init(_ s: PipelineStage, _ t: TimeInterval) { stage = s; seconds = t }
}

// MARK: - CLI subprocess

private enum TimingCLI {
    private final class BundleToken {}

    static var url: URL? {
        var dir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        for _ in 0..<3 {
            let c = dir.appendingPathComponent("squat-cli")
            if FileManager.default.isExecutableFile(atPath: c.path) { return c }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    struct Run { var status: Int32; var stdout: String; var stderr: String }

    static func run(_ args: [String]) throws -> Run {
        let bin = try #require(url, "squat-cli binary not found next to the test bundle (run `swift build` first)")
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SQUAT_STRICT_FIXTURES")
        p.environment = env
        try p.run()
        let errData = Recorder<Data>()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { errData.append(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return Run(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
                   stderr: String(decoding: errData.all.first ?? Data(), as: UTF8.self))
    }

    static func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
}

@Suite("squat-cli --timing (generated clip)", .avExclusive, .serialized, .timeLimit(.minutes(3)))
struct CLITimingTests {
    private static let labels = ["open", "decode+convert", "vision", "link/score", "analyze", "total", "frames/s", "peak footprint"]

    @Test func textOutputHasEightTimingLinesInOrder() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let r = try TimingCLI.run(["--timing", video.path])
        #expect(r.status == 0, "exit \(r.status), stderr: \(r.stderr)")
        let timing = TimingCLI.lines(r.stdout).filter { $0.hasPrefix("timing ") }
        #expect(timing.count == 8, "timing lines: \(timing)")
        for (line, label) in zip(timing, Self.labels) { #expect(line.hasPrefix("timing \(label): "), "\(line)") }
        #expect(timing.last?.hasSuffix(" MB") == true)
    }

    @Test func textOutputOtherwiseUnchangedByTheFlag() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let plain = try TimingCLI.run([video.path])
        let timed = try TimingCLI.run(["--timing", video.path])
        #expect(plain.status == 0 && timed.status == 0, "\(plain.stderr) \(timed.stderr)")
        // Wall-clock "processed in" differs run to run; everything else must match byte for byte.
        func core(_ s: String) -> [String] {
            TimingCLI.lines(s).filter { !$0.hasPrefix("timing ") }
                .map { $0.hasPrefix("Diagnostics:") ? String($0.prefix { $0 != "p" }) : $0 }
        }
        #expect(!plain.stdout.contains("timing"), "no timing text without the flag: \(plain.stdout)")
        #expect(core(plain.stdout) == core(timed.stdout))
    }

    @Test func jsonHasTimingObjectOnlyWithTheFlag() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let plain = try TimingCLI.run(["--json", video.path])
        #expect(plain.status == 0, "\(plain.stderr)")
        let plainObj = try #require(try JSONSerialization.jsonObject(with: Data(plain.stdout.utf8)) as? [String: Any])
        #expect(plainObj["timing"] == nil)
        #expect(Set(plainObj.keys) == ["file", "reps", "warnings", "diagnostics", "notice"], "keys: \(plainObj.keys.sorted())")
        #expect(!plain.stdout.contains("timing"))

        let timed = try TimingCLI.run(["--json", "--timing", video.path])
        #expect(timed.status == 0, "exit \(timed.status), stderr: \(timed.stderr)")
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(timed.stdout.utf8)) as? [String: Any])
        #expect(Set(obj.keys) == Set(plainObj.keys).union(["timing"]), "keys: \(obj.keys.sorted())")
        let t = try #require(obj["timing"] as? [String: Any])
        #expect(Set(t.keys) == ["open", "decodeConvert", "vision", "linkScore", "analyze", "total",
                                "framesPerSecond", "peakFootprintMB"], "keys: \(t.keys.sorted())")
        #expect(t.values.allSatisfy { ($0 as? Double).map { $0.isFinite && $0 >= 0 } == true })
        #expect((t["peakFootprintMB"] as? Double ?? 0) > 0)
    }
}
