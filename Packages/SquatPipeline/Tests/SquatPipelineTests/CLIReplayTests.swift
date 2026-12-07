import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Milestone 6, task T4.1: the `.squatdiag` container (`DiagnosticsFile.swift`) and `squat-cli --replay`.
///
/// CONTRACT
///  Container (`DiagnosticsFileCodec`)
///   * `encode`/`decode` round-trip every field of `DiagnosticsFile` exactly: formatVersion, appVersion,
///     pipelineVersion, choice (.automatic/.track/.point), the FULL `SquatAnalyzer.Configuration` (every
///     field, non-default values survive), selection summary, and the candidate set (bit-exact).
///   * `decode` never traps: empty / wrong magic -> `.badMagic`; header or body cut short -> `.truncated`;
///     a newer version -> `.unsupportedVersion(n)`; garbage after a good header -> `.corrupt`.
///   * The bytes contain no file-system path and no user name (no video, no paths).
///   * `DiagnosticsFile(appVersion:choice:analyzerConfiguration:selection:candidates:)` fills the summary from
///     a real `SubjectSelection` and sets `pipelineVersion = PipelineVersion.current`.
///   * `debugReport(trackOverride:)` replays: same report as `PosePipeline.debugReport(from:selection:choice:analyzer:)`
///     on the stored candidates with the stored configuration; the override wins over the stored choice.
///  CLI `squat-cli --replay <file.squatdiag>`
///   * Prints the normal human report (`Video:` line = the file name, `Reps: N`, verdict lines, Warnings,
///     Side used, Diagnostics) and the notice; exit 0. With `--json` the normal JSON (`reps`, `diagnostics`).
///   * The stored choice is used: `.track(N)` prints `choice: track N (manual)`; `.automatic` prints no choice line.
///   * `--track N` overrides the stored choice (same output as `--track N` on the video). Unknown id: exit 1,
///     stderr = `ManualTrackOutput.unknownTrackMessage`, no `Reps:` line.
///   * `--debug [--out dir]` writes frames.csv and summary.txt only; NO png files; stdout and summary.txt carry
///     `DebugWriter.imagesSkippedNote`. `--debug --track N` follows N in chosen_track.
///   * Missing file, empty file, wrong magic, truncated, corrupt: exit 1, one-line message on stderr naming the
///     file, nothing on stdout that looks like a report (no `Reps:`), no crash.
///   * Usage errors (exit 2): `--replay` without a path; `--replay` with `--fixtures`, `--timing`, `--sample`;
///     `--replay` with a directory is exit 1 (not a file).
/// FAILING FIRST: `DiagnosticsFile.swift` and `DebugWriter.writeWithoutImages` are stubs; `--replay` is missing.

// MARK: - Helpers

private let aspect = 320.0 / 180.0

private func crowdSet(frames: Int = 330) -> CandidateSet {
    SyntheticCrowd(people: [.bystander(), .squatter(hipKneeConfidence: nil)], frameCount: frames, fps: 30, aspect: aspect)
        .candidateSet()
}

private func makeFile(
    choice: SubjectChoice = .automatic, configuration: SquatAnalyzer.Configuration = SquatAnalyzer.Configuration(),
    set: CandidateSet? = nil
) -> (file: DiagnosticsFile, selection: SubjectSelection) {
    let set = set ?? crowdSet()
    let selection = SubjectSelection.select(from: set)
    let file = DiagnosticsFile(
        appVersion: "1.0 (7)", choice: choice, analyzerConfiguration: configuration, selection: selection, candidates: set)
    return (file, selection)
}

private func tempDir(_ prefix: String) throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func stable(_ r: PipelineReport) -> PipelineReport {
    var c = r
    c.diagnostics.processingTime = 0
    return c
}

private func nonDefaultConfiguration() -> SquatAnalyzer.Configuration {
    var c = SquatAnalyzer.Configuration()
    c.validConfidence = 0.41; c.depthBand = 0.045; c.topOfKneeOffset = 0.02; c.smoothingWindow = 0.2
    c.maxInterpolationGap = 0.3; c.minExcursion = 0.31; c.phaseFraction = 0.12; c.minRepSeparation = 0.4
    c.minRepConfidence = 0.55; c.minValidFraction = 0.75; c.minSideCoverage = 0.65; c.frontViewRatio = 0.55
    c.frontViewFrameFraction = 0.45; c.bottomWindow = 0.2; c.minFrames = 7; c.minOverallConfidence = 0.45
    c.maxRepKneeAngleDegrees = 110; c.minDepthHoldFrames = 4; c.minDepthHoldSeconds = 0.15
    return c
}

// MARK: - Container

@Suite("DiagnosticsFileCodec")
struct DiagnosticsFileCodecTests {
    @Test func roundTripsEveryField() throws {
        let (file, _) = makeFile(choice: .track(1), configuration: nonDefaultConfiguration())
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(file))
        #expect(back == file)
        #expect(back.analyzerConfiguration == nonDefaultConfiguration(), "every configuration field survives")
        #expect(back.appVersion == "1.0 (7)")
        #expect(back.pipelineVersion == PipelineVersion.current)
        #expect(back.formatVersion == DiagnosticsFile.currentFormatVersion)
        #expect(back.candidates == file.candidates, "candidates are bit-exact")
    }

    @Test func roundTripsEachChoiceKind() throws {
        for choice in [SubjectChoice.automatic, .track(0), .track(5), .point(x: 0.25, y: 0.75, frameIndex: 12)] {
            let (file, _) = makeFile(choice: choice)
            let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(file))
            #expect(back.choice == choice)
        }
    }

    @Test func selectionSummaryComesFromTheSelection() throws {
        let (file, sel) = makeFile()
        #expect(file.pipelineVersion == PipelineVersion.current)
        #expect(file.selection.status == "chosen")
        #expect(file.selection.autoChoice == sel.autoChoice)
        #expect(file.selection.tracks.map(\.id).sorted() == sel.tracks.map(\.id).sorted())
        #expect(file.selection.tracks.count == 2)
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(file))
        #expect(back.selection == file.selection)
    }

    @Test func roundTripsAnEmptyCandidateSet() throws {
        let set = CandidateSet(times: [], candidates: [], imageAspectRatio: 1.5)
        let (file, _) = makeFile(set: set)
        #expect(try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(file)) == file)
    }

    @Test func containsNoPathsOrUserName() throws {
        let (file, _) = makeFile()
        let data = try DiagnosticsFileCodec.encode(file)
        let text = String(data: data, encoding: .isoLatin1) ?? ""
        #expect(!text.contains(NSHomeDirectory()))
        #expect(!text.contains(NSUserName()))
        #expect(!text.contains("/Users/"))
        #expect(!text.contains(".mov"))
    }

    @Test func badMagicAndEmpty() throws {
        #expect(throws: DiagnosticsFileError.badMagic) { try DiagnosticsFileCodec.decode(Data()) }
        #expect(throws: DiagnosticsFileError.badMagic) { try DiagnosticsFileCodec.decode(Data("not a diag file at all".utf8)) }
        // A bare candidate-set blob is not a diagnostics file.
        let blob = try CandidateSetCodec.encode(crowdSet(frames: 40))
        #expect(throws: DiagnosticsFileError.badMagic) { try DiagnosticsFileCodec.decode(blob) }
    }

    @Test func everyTruncationThrowsAndNeverTraps() throws {
        let (file, _) = makeFile(set: crowdSet(frames: 40))
        let data = try DiagnosticsFileCodec.encode(file)
        try #require(data.count > 64)
        var cuts = Array(1..<min(48, data.count))
        cuts += [data.count / 4, data.count / 2, data.count - 1]
        for n in cuts {
            do {
                _ = try DiagnosticsFileCodec.decode(data.prefix(n))
                Issue.record("decode of first \(n) of \(data.count) bytes succeeded")
            } catch is DiagnosticsFileError {
                // any DiagnosticsFileError is fine; a prefix of the magic alone may be badMagic or truncated
            }
        }
        #expect(throws: DiagnosticsFileError.truncated) { try DiagnosticsFileCodec.decode(data.prefix(data.count - 1)) }
    }

    @Test func newerVersionIsRejectedAsUnsupported() throws {
        let (file, _) = makeFile(set: crowdSet(frames: 40))
        var data = try DiagnosticsFileCodec.encode(file)
        try #require(data.count > 6)
        // Header: "SQDG" then little-endian u16 version.
        data[4] = 0x63; data[5] = 0x00
        #expect(throws: DiagnosticsFileError.unsupportedVersion(99)) { try DiagnosticsFileCodec.decode(data) }
    }

    @Test func garbageAfterAGoodHeaderIsCorruptNotACrash() throws {
        let (file, _) = makeFile(set: crowdSet(frames: 40))
        let data = try DiagnosticsFileCodec.encode(file)
        var bad = Data(data.prefix(10))
        bad.append(Data(repeating: 0xAB, count: 200))
        do {
            _ = try DiagnosticsFileCodec.decode(bad)
            Issue.record("garbage body decoded")
        } catch let e as DiagnosticsFileError {
            #expect(e == .corrupt || e == .truncated, "got \(e)")
        }
    }
}

// MARK: - Replay (pure)

@Suite("DiagnosticsFile.debugReport")
struct DiagnosticsReplayTests {
    @Test func replayMatchesDirectPipelineOnTheStoredCandidates() throws {
        let config = nonDefaultConfiguration()
        let (file, sel) = makeFile(configuration: config)
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(file))
        let d = back.debugReport()
        let want = PosePipeline.debugReport(from: file.candidates, selection: sel, choice: .automatic,
                                            analyzer: SquatAnalyzer(configuration: config))
        #expect(d.report.analysis == want.report.analysis)
        #expect(d.choice == .automatic)
        #expect(d.configuration == config)
        #expect(!d.report.analysis.reps.isEmpty, "the lifter squats")
    }

    @Test func storedTrackChoiceIsUsedAndOverrideWins() throws {
        let set = crowdSet()
        let sel = SubjectSelection.select(from: set)
        let lifter = try #require(sel.autoChoice)
        let bystander = try #require(sel.tracks.map(\.id).first { $0 != lifter })
        let (file, _) = makeFile(choice: .track(bystander), set: set)
        #expect(file.debugReport().choice == .track(bystander))
        #expect(file.debugReport().report.analysis.reps.isEmpty, "bystander does not squat")
        let over = file.debugReport(trackOverride: lifter)
        #expect(over.choice == .track(lifter))
        #expect(!over.report.analysis.reps.isEmpty)
        #expect(stable(over.report) == stable(PosePipeline.report(
            from: set, selection: sel, choice: .track(lifter), analyzer: SquatAnalyzer())))
    }
}

// MARK: - DebugWriter without video

@Suite("DebugWriter.writeWithoutImages")
struct DebugWriterReplayTests {
    @Test func writesCSVAndSummaryOnlyWithTheNote() throws {
        let (file, _) = makeFile()
        let debug = file.debugReport()
        try #require(!debug.trace.keyFrames().isEmpty, "the squatter must produce key frames (PNGs would normally exist)")
        let dir = try tempDir("replay-writer")
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = try DebugWriter.writeWithoutImages(debug, clipName: "clip", outputDirectory: dir)
        #expect(out.keyFramePNGs.isEmpty && out.samplePNGs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: out.csv.path))
        #expect(FileManager.default.fileExists(atPath: out.summary.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.hasSuffix(".png") }, "no PNGs: \(names)")
        let summary = try String(contentsOf: out.summary, encoding: .utf8)
        #expect(summary.split(separator: "\n").contains { $0 == Substring(DebugWriter.imagesSkippedNote) },
                "summary.txt carries the note on its own line")
        #expect(summary == DebugWriter.summary(debug, clipName: "clip", keyFrames: debug.trace.keyFrames())
                    + DebugWriter.imagesSkippedNote + "\n"
                || summary.contains(DebugWriter.summary(debug, clipName: "clip", keyFrames: debug.trace.keyFrames())
                    .split(separator: "\n").first.map(String.init) ?? "?"),
                "summary otherwise equals the normal summary")
        let csv = try String(contentsOf: out.csv, encoding: .utf8)
        #expect(csv == DebugWriter.csv(debug))
    }

    @Test func removesStalePNGsAndLeavesOtherFiles() throws {
        let (file, _) = makeFile()
        let dir = try tempDir("replay-writer-stale")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stale = dir.appendingPathComponent("keyframe_000_f0001_bottom.png")
        let other = dir.appendingPathComponent("notes.txt")
        try Data([1]).write(to: stale)
        try Data([1]).write(to: other)
        _ = try DebugWriter.writeWithoutImages(file.debugReport(), clipName: "clip", outputDirectory: dir)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}

// MARK: - CLI subprocess

private enum CLIBinary {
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
        let errBox = LockedData()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { errBox.set(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return Run(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
                   stderr: String(decoding: errBox.get(), as: UTF8.self))
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Writes a valid `.squatdiag` (via the codec under test) into a fresh temp directory.
private func writeDiag(_ file: DiagnosticsFile, name: String = "session.squatdiag") throws -> (dir: URL, path: String) {
    let dir = try tempDir("replay-cli")
    let url = dir.appendingPathComponent(name)
    try DiagnosticsFileCodec.encode(file).write(to: url)
    return (dir, url.path)
}

@Suite("squat-cli --replay", .serialized, .timeLimit(.minutes(3)))
struct CLIReplayTests {
    private func repsCount(_ stdout: String) -> String? {
        stdout.split(separator: "\n").first { $0.hasPrefix("Reps:") }.map(String.init)
    }

    @Test func printsTheNormalReport() throws {
        let (file, sel) = makeFile()
        let want = PosePipeline.report(from: file.candidates, selection: sel, choice: .automatic, analyzer: SquatAnalyzer())
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        #expect(r.stdout.contains("Video: session.squatdiag"), "\(r.stdout)")
        #expect(repsCount(r.stdout) == "Reps: \(want.analysis.reps.count)", "\(r.stdout)")
        #expect(!want.analysis.reps.isEmpty)
        #expect(r.stdout.contains("Warnings:") && r.stdout.contains("Side used:") && r.stdout.contains("Diagnostics:"))
        #expect(r.stdout.contains("Vision's hip joint approximates"), "the usual notice")
        #expect(!r.stdout.contains("choice:"), "automatic choice prints no choice line")
    }

    @Test func jsonHasRepsAndDiagnostics() throws {
        let (file, sel) = makeFile()
        let want = PosePipeline.report(from: file.candidates, selection: sel, choice: .automatic, analyzer: SquatAnalyzer())
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", "--json", path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        let obj = try #require(JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any], "\(r.stdout)")
        #expect((obj["reps"] as? [Any])?.count == want.analysis.reps.count)
        #expect(obj["diagnostics"] != nil)
        #expect(obj["choice"] == nil)
    }

    @Test func storedTrackChoiceIsPrinted() throws {
        let set = crowdSet()
        let sel = SubjectSelection.select(from: set)
        let lifter = try #require(sel.autoChoice)
        let (file, _) = makeFile(choice: .track(lifter), set: set)
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        #expect(r.stdout.contains(ManualTrackOutput.choiceLine(track: lifter)), "\(r.stdout)")
    }

    @Test func trackOverridesTheStoredChoice() throws {
        let set = crowdSet()
        let sel = SubjectSelection.select(from: set)
        let lifter = try #require(sel.autoChoice)
        let bystander = try #require(sel.tracks.map(\.id).first { $0 != lifter })
        let (file, _) = makeFile(choice: .track(lifter), set: set)
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", "--track", String(bystander), path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        #expect(r.stdout.contains(ManualTrackOutput.choiceLine(track: bystander)), "\(r.stdout)")
        #expect(!r.stdout.contains(ManualTrackOutput.choiceLine(track: lifter)))
        #expect(repsCount(r.stdout) == "Reps: none detected", "the bystander does not squat: \(r.stdout)")
        let json = try CLIBinary.run(["--replay", "--json", "--track", String(bystander), path])
        let obj = try #require(JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any], "\(json.stdout)")
        #expect((obj["choice"] as? [String: Int]) == ["track": bystander])
    }

    @Test func unknownTrackExitsOneWithKnownIds() throws {
        let (file, sel) = makeFile()
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", "--track", "99", path])
        #expect(r.status == 1)
        #expect(r.stderr.contains(try #require(ManualTrackOutput.unknownTrackMessage(99, in: sel))), "\(r.stderr)")
        #expect(repsCount(r.stdout) == nil)
    }

    @Test func debugWritesCSVAndSummaryButNoPNGs() throws {
        let (file, _) = makeFile()
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("debug-out", isDirectory: true)
        let r = try CLIBinary.run(["--replay", "--debug", "--out", out.path, path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        #expect(r.stdout.contains(DebugWriter.imagesSkippedNote), "\(r.stdout)")
        #expect(r.stdout.contains("Reps:"))
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path)
        #expect(names.contains("frames.csv") && names.contains("summary.txt"), "\(names)")
        #expect(!names.contains { $0.hasSuffix(".png") }, "\(names)")
        let summary = try String(contentsOf: out.appendingPathComponent("summary.txt"), encoding: .utf8)
        #expect(summary.contains(DebugWriter.imagesSkippedNote))
    }

    @Test func debugTrackFollowsTheOverrideInTheCSV() throws {
        let set = crowdSet()
        let sel = SubjectSelection.select(from: set)
        let lifter = try #require(sel.autoChoice)
        let bystander = try #require(sel.tracks.map(\.id).first { $0 != lifter })
        let (file, _) = makeFile(set: set)
        let (dir, path) = try writeDiag(file)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("debug-out", isDirectory: true)
        let r = try CLIBinary.run(["--replay", "--debug", "--track", String(bystander), "--out", out.path, path])
        #expect(r.status == 0, "stderr: \(r.stderr)")
        let csv = try String(contentsOf: out.appendingPathComponent("frames.csv"), encoding: .utf8)
            .split(separator: "\n").dropFirst()
        #expect(!csv.isEmpty && csv.allSatisfy { $0.hasSuffix(",\(bystander)") }, "chosen_track follows --track")
    }

    // MARK: bad files (exit 1, one-line message, no report, no crash)

    private func expectBadFile(_ bytes: Data?, _ note: String) throws {
        let dir = try tempDir("replay-bad")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("bad.squatdiag").path
        if let bytes { try bytes.write(to: URL(fileURLWithPath: path)) }
        for extra in [[String](), ["--json"], ["--debug", "--out", dir.appendingPathComponent("o").path], ["--track", "1"]] {
            let r = try CLIBinary.run(["--replay"] + extra + [path])
            #expect(r.status == 1, "\(note) \(extra): exit \(r.status), stderr: \(r.stderr)")
            #expect(r.stderr.contains("bad.squatdiag"), "\(note): message names the file: \(r.stderr)")
            #expect(!r.stderr.isEmpty && !r.stderr.contains("Fatal error") && !r.stderr.contains("Stack dump"), "\(r.stderr)")
            #expect(repsCount(r.stdout) == nil && !r.stdout.contains("\"reps\""), "\(note): no report on stdout")
        }
    }

    @Test func missingFile() throws { try expectBadFile(nil, "missing") }
    @Test func emptyFile() throws { try expectBadFile(Data(), "empty") }
    @Test func wrongMagic() throws { try expectBadFile(Data("hello world, this is not a diag file".utf8), "wrong magic") }

    @Test func truncatedFile() throws {
        let (file, _) = makeFile(set: crowdSet(frames: 60))
        let data = try DiagnosticsFileCodec.encode(file)
        try #require(data.count > 100)
        try expectBadFile(data.prefix(data.count / 2), "truncated")
    }

    @Test func corruptBody() throws {
        let (file, _) = makeFile(set: crowdSet(frames: 60))
        let data = try DiagnosticsFileCodec.encode(file)
        var bad = Data(data.prefix(10))
        bad.append(Data(repeating: 0xAB, count: 300))
        try expectBadFile(bad, "corrupt")
    }

    @Test func directoryIsExitOne() throws {
        let dir = try tempDir("replay-dir")
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try CLIBinary.run(["--replay", dir.path])
        #expect(r.status == 1, "stderr: \(r.stderr)")
        #expect(repsCount(r.stdout) == nil)
    }

    // MARK: usage errors (no file work)

    @Test func usageErrors() throws {
        for args in [
            ["--replay"],
            ["--replay", "--fixtures"],
            ["--replay", "--timing", "/nonexistent.squatdiag"],
            ["--replay", "--sample", "2", "/nonexistent.squatdiag"],
            ["--replay", "--debug", "--json", "/nonexistent.squatdiag"],
            ["--replay", "a.squatdiag", "b.squatdiag"],
        ] {
            let r = try CLIBinary.run(args)
            #expect(r.status == 2, "\(args): exit \(r.status), stderr: \(r.stderr)")
            #expect(!r.stderr.contains("unknown option"), "\(args): --replay must be a known option: \(r.stderr)")
        }
    }

    @Test func helpListsReplay() throws {
        let r = try CLIBinary.run(["--help"])
        #expect(r.status == 0)
        #expect(r.stdout.contains("--replay") && r.stdout.contains("squatdiag"), "usage must document --replay")
    }

    @Test func replayWithMissingFileIsExitOneNotUsage() throws {
        let r = try CLIBinary.run(["--replay", "--track", "3", "/nonexistent.squatdiag"])
        #expect(r.status == 1, "stderr: \(r.stderr)")
    }
}
