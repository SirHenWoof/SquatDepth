import Foundation
import SquatCore
import SquatPipeline

/// Command-line front end. All human output goes to stdout, progress/diagnostic noise to stderr,
/// so `--json` stdout stays machine-parseable.
enum CLI {
    static let usage = """
        usage: squat-cli [--json] [--timing] [--passes plain|auto] [--no-scout] [--] <video-or-directory>
               squat-cli [--json] [--timing] [--passes plain|auto] [--no-scout] --track <id> [--] <video>
               squat-cli --fixtures [--strict] [--passes plain|auto] [--no-scout] [--] [Fixtures-directory]
               squat-cli --debug [--sample <N>] [--out <dir>] [--track <id>] [--passes plain|auto] [--no-scout] [--] <video>
               squat-cli --replay [--json | --debug [--out <dir>]] [--track <id>] [--] <file.squatdiag>

        options:
          --json       machine-readable output on stdout
          --timing     per-stage wall times (open, decode+convert, Vision, link/score, analyze, total),
                       frames/s and peak memory footprint; with --json a "timing" object per clip
                       (peak footprint is process-wide, so with a directory it is the peak so far)
          --passes <m> detection passes: auto (default) runs Vision on the plain and the mirrored frame and
                       picks one pass per clip; plain runs the plain pass only (the pre-mirror baseline and
                       escape hatch). A mirrored clip prints `pass: mirrored` (JSON "pass": "mirrored"), a
                       plain one prints nothing extra; --fixtures adds a pass column; --debug summary.txt
                       lists both passes' scores and the margin decision. Not with --replay
          --no-scout   analyze every frame of a long clip at full rate (today's path before scouting; for A/B).
                       By default a clip of 45 s or more is scouted: the plain pass on every 3rd frame of the
                       whole clip (plus full rate where that could split a squatting person's track) finds the
                       reps, then the passes run at full rate only around them (each rep padded by the trim
                       padding plus 1 s) and the pass is chosen on those frames. Shorter clips are never
                       scouted. Not with --replay
          --fixtures   run every labelled clip in Fixtures/ and print a table
          --strict     (with --fixtures) treat 'uncertain' vs definite labels as failures
                       (also enabled by SQUAT_STRICT_FIXTURES=1/true/yes)
          --debug      write frames.csv (columns ..., trimmed, chosen_track: trimmed = outside every analysis
                       window), summary.txt (an 'analysis windows' line: one window per set, or whole clip;
                       selection + track table), annotated key-frame PNGs (every track drawn in its own colour,
                       chosen = thick white) and index.html for ONE clip
                       (default folder: <repo>/Fixtures/debug/<clip>/, gitignored: contains images of people)
          --sample <N> (with --debug) also write N evenly spaced skeleton-annotated frames (1...60) as
                       sample_NNN_fNNNN.png, even when no reps are detected
          --out <dir>  (with --debug) output folder; generated files in it (frames.csv, summary.txt,
                       index.html, keyframe_NNN_fNNNN_<reason>.png, sample_NNN_fNNNN.png) are replaced
          --track <id> analyze track <id> (an integer; ids are listed by --debug and in summary.txt) of ONE
                       video instead of the automatic choice; not with a directory or --fixtures
          --replay     re-analyze a .squatdiag diagnostics file (keypoints exported by the app; no video)
                       with its stored analyzer configuration and person choice; --track overrides the
                       choice; --debug writes frames.csv, summary.txt and index.html only (no PNGs);
                       not with --fixtures, --timing or --sample
          --           end of options (for paths starting with '-')
          -h, --help   show this help
        """

    static let notice = """
        Note: Vision's hip joint approximates the hip crease, and results on macOS are a \
        provisional proxy for iPhone; verify on device.
        """

    /// `--passes`: `auto` = both passes and the chooser, `plain` = the plain pass only.
    enum PassesMode: String {
        case plain, auto

        /// The injected plain-only source for `plain` (Vision on the plain frame, one person list per frame);
        /// nil for `auto`, which lets the pipeline run both passes itself.
        var plainOnlySource: CandidateSource? {
            guard self == .plain else { return nil }
            let provider = VisionPoseProvider()
            return { frame in try await provider.detectCandidates(in: frame) }
        }
    }

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "hevc"]

    /// Makes Ctrl-C cancel `task`. Deliberately a nonisolated function: a handler closure written in
    /// main.swift would inherit main-actor isolation and trap when libdispatch runs it on another queue.
    static func cancelOnSigint(_ task: Task<Int32, Never>) -> any DispatchSourceSignal {
        signal(SIGINT, SIG_IGN)  // default action would kill the process before the source fires
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { task.cancel() }
        source.resume()
        return source
    }

    /// Returns the process exit code: 0 ok, 1 error or fixture failure, 2 usage, 130 cancelled.
    static func run(arguments: [String]) async -> Int32 {
        var json = false, fixtures = false, strict = false, debug = false, timing = false, replay = false
        var outDir: String?
        var sampleCount: Int?
        var track: TrackID?
        var passes = PassesMode.auto
        var passesGiven = false
        var scout = true
        var positional: [String] = []
        var optionsEnded = false
        var args = arguments[...]
        while let a = args.popFirst() {
            if optionsEnded { positional.append(a); continue }
            switch a {
            case "--debug": debug = true
            case "--replay": replay = true
            case "--out":
                guard let value = args.popFirst() else { printError("--out needs a directory\n\(usage)"); return 2 }
                outDir = value
            case "--sample":
                guard let value = args.popFirst(), let n = Int(value), (1...60).contains(n) else {
                    printError("--sample needs an integer from 1 to 60\n\(usage)"); return 2
                }
                sampleCount = n
            case "--track":
                guard let value = args.popFirst(), let id = TrackID(value) else {
                    printError("--track needs an integer track id\n\(usage)"); return 2
                }
                track = id
            case "--passes":
                guard let value = args.popFirst(), let mode = PassesMode(rawValue: value) else {
                    printError("--passes needs plain|auto\n\(usage)"); return 2
                }
                passes = mode
                passesGiven = true
            case "--": optionsEnded = true
            case "--no-scout": scout = false
            case "--json": json = true
            case "--timing": timing = true
            case "--fixtures": fixtures = true
            case "--strict": strict = true
            case "-h", "--help":
                print(usage)
                return 0
            default:
                if a.hasPrefix("-") && a.count > 1 {
                    printError("unknown option '\(a)'\n\(usage)")
                    return 2
                }
                positional.append(a)
            }
        }
        if let env = ProcessInfo.processInfo.environment["SQUAT_STRICT_FIXTURES"],
           ["1", "true", "yes"].contains(env.trimmingCharacters(in: .whitespaces).lowercased()) {
            strict = true
        }
        if strict && !fixtures { printError("warning: --strict only applies with --fixtures; ignored") }

        if replay {
            // Checked before any file work: usage errors exit 2 whether or not the file exists.
            if fixtures || timing || sampleCount != nil {
                printError("--replay does not apply with --fixtures, --timing or --sample\n\(usage)"); return 2
            }
            if passesGiven { printError("--passes does not apply with --replay (the file records its pass)\n\(usage)"); return 2 }
            if !scout { printError("--no-scout does not apply with --replay (the file holds its frames)\n\(usage)"); return 2 }
            if outDir != nil && !debug { printError("--out only applies with --debug\n\(usage)"); return 2 }
            if debug && json { printError("--debug does not apply with --json\n\(usage)"); return 2 }
            guard positional.count == 1, let path = positional.first else {
                printError("--replay takes exactly one .squatdiag file\n\(usage)"); return 2
            }
            return runReplay(path: path, json: json, debug: debug, out: outDir, track: track)
        }
        if outDir != nil && !debug { printError("--out only applies with --debug\n\(usage)"); return 2 }
        if sampleCount != nil && !debug { printError("--sample only applies with --debug\n\(usage)"); return 2 }
        if track != nil {
            // Track ids are per clip, so --track needs exactly one video; checked before any video work.
            if fixtures { printError("--track does not apply with --fixtures (track ids are per clip)\n\(usage)"); return 2 }
            var isDir: ObjCBool = false
            if positional.count == 1, FileManager.default.fileExists(atPath: positional[0], isDirectory: &isDir), isDir.boolValue {
                printError("--track takes a single video file, not a directory\n\(usage)"); return 2
            }
        }
        if timing && (debug || fixtures) {
            printError("--timing does not apply with --debug or --fixtures\n\(usage)"); return 2
        }
        if debug {
            guard !fixtures, !json, positional.count == 1, let path = positional.first else { printError(usage); return 2 }
            return await runDebug(path: path, out: outDir, sampleCount: sampleCount ?? 0, track: track, passes: passes, scout: scout)
        }
        if fixtures {
            guard positional.count <= 1 else { printError(usage); return 2 }
            return await runFixtures(directory: positional.first, strict: strict, json: json, passes: passes, scout: scout)
        }
        guard positional.count == 1, let path = positional.first else { printError(usage); return 2 }
        if let track {
            return await runManualTrack(path: path, track: track, json: json, timing: timing, passes: passes, scout: scout)
        }
        return await runAnalysis(path: path, json: json, timing: timing, passes: passes, scout: scout)
    }

    // MARK: - Replay (--replay file.squatdiag)

    /// Re-analyzes a `.squatdiag` file: no video, so no decode and no progress. One `SubjectSelection.select`
    /// on the stored candidates, then the stored configuration and choice (or `--track`). Every bad input
    /// (missing, directory, unreadable, empty, wrong magic, truncated, corrupt, newer version) is exit 1 with
    /// one line on stderr naming the file and nothing on stdout.
    private static func runReplay(path: String, json: Bool, debug: Bool, out: String?, track: TrackID?) -> Int32 {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            printError("\(name): no such file: \(path)"); return 1
        }
        guard !isDir.boolValue else { printError("\(name): is a directory, not a .squatdiag file"); return 1 }
        let file: DiagnosticsFile
        do {
            file = try DiagnosticsFileCodec.decode(try Data(contentsOf: url))
        } catch let e as DiagnosticsFileError {
            printError("\(name): \(describeDiagnostics(e))"); return 1
        } catch {
            printError("\(name): could not read the file (\(error.localizedDescription))"); return 1
        }

        let started = ContinuousClock.now
        let selection = file.replaySelection()
        // The stored track is checked too: a stale/foreign id would otherwise analyze nobody and look like "no reps".
        let choice = file.effectiveChoice(trackOverride: track)
        if case let .track(id) = choice, let message = ManualTrackOutput.unknownTrackMessage(id, in: selection) {
            printError(message); return 1
        }
        if file.pipelineVersion != PipelineVersion.current {
            printError("warning: \(name) was exported with pipeline version \(file.pipelineVersion); this build is \(PipelineVersion.current), results may differ")
        }
        if DiagnosticsSelectionSummary(selection) != file.selection {
            printError("warning: \(name): the automatic selection differs from the one recorded at export")
        }
        var d = file.debugReport(trackOverride: track, selection: selection)
        d.report.diagnostics.processingTime = seconds(since: started)
        // Manual choice line: a `.point` choice is shown as the track it resolves to.
        let manualTrack: TrackID? = switch choice {
        case .automatic: nil
        case let .track(id): id
        case .point: selection.resolve(choice)
        }
        let versions = "Replay: exported by app \(file.appVersion), pipeline version \(file.pipelineVersion)"

        if debug {
            let clip = url.deletingPathExtension().lastPathComponent
            let outURL = debugOutputDirectory(out: out, clip: clip)
            do {
                _ = try DebugWriter.writeWithoutImages(d, clipName: clip, outputDirectory: outURL)
            } catch {
                printError("\(name): could not write debug output (\(error.localizedDescription))"); return 1
            }
            printHuman(file: url, report: d.report, showName: false, choice: manualTrack, pass: file.candidates.pass)
            printSelection(d.selection, automaticLabel: manualTrack != nil)
            print(versions)
            print(DebugWriter.imagesSkippedNote)
            print("Debug output: \(outURL.path)")
            return 0
        }
        if json {
            var item = JSONReport(file: name, report: d.report, error: nil)
            item.choice = manualTrack.map { .track($0) }
            item.pass = PassOutput.jsonValue(for: file.candidates.pass)
            emitJSON(.single(item))
        } else {
            printHuman(file: url, report: d.report, showName: false, choice: manualTrack, pass: file.candidates.pass)
            print(versions)
            print(notice)
        }
        return 0
    }

    private static func describeDiagnostics(_ e: DiagnosticsFileError) -> String {
        switch e {
        case .badMagic: "not a .squatdiag diagnostics file"
        case .truncated: "diagnostics file is truncated (incomplete copy?)"
        case let .unsupportedVersion(v): "diagnostics file format version \(v) is newer than this build reads"
        case .corrupt: "diagnostics file is corrupt"
        }
    }

    /// `--out` if given, else `<repo>/Fixtures/debug/<clip>/` (gitignored).
    private static func debugOutputDirectory(out: String?, clip: String) -> URL {
        if let out { return URL(fileURLWithPath: out, isDirectory: true).standardizedFileURL }
        if let fixtures = locateFixtures() {
            return fixtures.appendingPathComponent("debug/\(clip)", isDirectory: true).standardizedFileURL
        }
        printError("warning: Fixtures/ not found; default output folder is relative to the current directory and may not be gitignored")
        return URL(fileURLWithPath: "Fixtures/debug/\(clip)", isDirectory: true).standardizedFileURL
    }

    // MARK: - Manual track (--track N)

    /// One decode, one `SubjectSelection.select`, then the chosen track is analyzed with the selection as
    /// built (never relinked or rescored). Exit 1 with no reps for an id the selection does not know.
    private static func runManualTrack(
        path: String, track: TrackID, json: Bool, timing: Bool, passes: PassesMode, scout: Bool
    ) async -> Int32 {
        guard FileManager.default.fileExists(atPath: path) else {
            printError("no such file: \(path)")
            return 1
        }
        let file = URL(fileURLWithPath: path)
        do {
            let started = ContinuousClock.now
            let recorder = timing ? StageRecorder() : nil
            let (set, selection, _) = try await candidatesAndSelection(
                file, passes: passes, scout: scout, stageTiming: recorder?.handler)
            if let message = ManualTrackOutput.unknownTrackMessage(track, in: selection) {
                printError(message)
                return 1
            }
            var report = PosePipeline.report(from: set, selection: selection, choice: .track(track), analyzer: SquatAnalyzer(),
                                             stageTiming: recorder?.handler)
            report.diagnostics.processingTime = seconds(since: started)
            let timings = recorder?.timings(total: seconds(since: started), frameCount: report.diagnostics.frameCount)
            if json {
                var item = JSONReport(file: file.lastPathComponent, report: report, error: nil)
                item.choice = .track(track)
                item.pass = PassOutput.jsonValue(for: set.pass)
                item.timing = timings
                emitJSON(.single(item))
            } else {
                printHuman(file: file, report: report, showName: false, choice: track, pass: set.pass)
                if let timings { printTiming(timings) }
                print(notice)
            }
            return 0
        } catch is CancellationError {
            printError("\ncancelled")
            return 130
        } catch {
            printError("\(file.lastPathComponent): \(describe(error, file: file))")
            return 1
        }
    }

    /// Stage 1 (decode + Vision, with progress) and the single automatic selection over its tracks.
    /// `scout` false = `--no-scout` (every frame at full rate, today's path before P2b).
    private static func candidatesAndSelection(
        _ file: URL, passes: PassesMode, scout: Bool, stageTiming: StageTimingHandler? = nil
    ) async throws -> (CandidateSet, SubjectSelection, PassDecision?) {
        let decision = DecisionBox()
        let set = try await withProgress(file) { continuation in
            try await PosePipeline.detectCandidates(
                videoAt: file, progress: continuation, candidateSource: passes.plainOnlySource,
                stageTiming: stageTiming, passDecision: { decision.set($0) }, scoutConfig: scoutConfig(scout))
        }
        let selecting = ContinuousClock.now
        let selection = SubjectSelection.select(from: set)
        stageTiming?(.linkScore, seconds(since: selecting))
        return (set, selection, decision.value)
    }

    /// The pipeline's scout setting for `--no-scout` (false) or the default (true).
    static func scoutConfig(_ scout: Bool) -> ScoutPlan.Config? { scout ? ScoutPlan.Config() : nil }

    private final class DecisionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: PassDecision?
        var value: PassDecision? { lock.withLock { stored } }
        func set(_ d: PassDecision) { lock.withLock { stored = d } }
    }

    /// Wall-clock seconds since `start`, so `processed in` with --track covers decoding as it does without.
    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let e = start.duration(to: .now)
        return Double(e.components.seconds) + Double(e.components.attoseconds) / 1e18
    }

    // MARK: - Analysis

    private static func runAnalysis(path: String, json: Bool, timing: Bool, passes: PassesMode, scout: Bool) async -> Int32 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            printError("no such file or directory: \(path)")
            return 1
        }
        let url = URL(fileURLWithPath: path)
        let files: [URL]
        if isDir.boolValue {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            // Regular files only (symlinks to files count); a directory named *.mov is not a clip.
            files = contents.filter {
                videoExtensions.contains($0.pathExtension.lowercased())
                    && (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !files.isEmpty else {
                printError("no video files (\(videoExtensions.sorted().joined(separator: ", "))) in \(path)")
                return 1
            }
        } else {
            files = [url]
        }

        var failed = false
        var jsonItems: [JSONReport] = []
        for file in files {
            if Task.isCancelled { printError("cancelled"); return 130 }
            do {
                let started = ContinuousClock.now
                let recorder = timing ? StageRecorder() : nil
                let (report, pass) = try await analyzeWithProgress(
                    file, passes: passes, scout: scout, stageTiming: recorder?.handler)
                let timings = recorder?.timings(total: seconds(since: started), frameCount: report.diagnostics.frameCount)
                if json {
                    var item = JSONReport(file: file.lastPathComponent, report: report, error: nil)
                    item.pass = PassOutput.jsonValue(for: pass)
                    item.timing = timings
                    jsonItems.append(item)
                } else {
                    printHuman(file: file, report: report, showName: files.count > 1, pass: pass)
                    if let timings { printTiming(timings) }
                }
            } catch is CancellationError {
                printError("\ncancelled")
                return 130
            } catch {
                failed = true
                let message = describe(error, file: file)
                printError("\(file.lastPathComponent): \(message)")
                if json { jsonItems.append(JSONReport(file: file.lastPathComponent, report: nil, error: message)) }
            }
        }
        if json {
            emitJSON(isDir.boolValue ? .array(jsonItems) : .single(jsonItems[0]))
        } else {
            print(notice)
        }
        return failed ? 1 : 0
    }

    // MARK: - Debug bundle

    private static func runDebug(
        path: String, out: String?, sampleCount: Int, track: TrackID?, passes: PassesMode, scout: Bool
    ) async -> Int32 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            printError("no such file: \(path)")
            return 1
        }
        guard !isDir.boolValue else { printError("--debug takes a single video file, not a directory"); return 2 }
        let file = URL(fileURLWithPath: path)
        let clip = file.deletingPathExtension().lastPathComponent
        let outURL = debugOutputDirectory(out: out, clip: clip)
        do {
            let debug: DebugReport
            if let track {
                let started = ContinuousClock.now
                let (set, selection, decision) = try await candidatesAndSelection(file, passes: passes, scout: scout)
                if let message = ManualTrackOutput.unknownTrackMessage(track, in: selection) {
                    printError(message)
                    return 1
                }
                var d = PosePipeline.debugReport(from: set, selection: selection, choice: .track(track), analyzer: SquatAnalyzer())
                d.report.diagnostics.processingTime = seconds(since: started)
                d.passDecision = decision
                debug = d
            } else {
                debug = try await withProgress(file) { continuation in
                    try await PosePipeline.debugReport(
                        videoAt: file, progress: continuation, candidateSource: passes.plainOnlySource,
                        scoutConfig: scoutConfig(scout))
                }
            }
            let output = try await DebugWriter.write(debug, clipName: clip, videoURL: file, outputDirectory: outURL, sampleCount: sampleCount)
            printHuman(file: file, report: debug.report, showName: false, choice: track, pass: debug.passDecision?.chosen ?? .plain)
            printSelection(debug.selection, automaticLabel: track != nil)
            if sampleCount > 0 {
                print("Wrote \(output.samplePNGs.count) sample PNGs.")
                if output.samplePNGs.count < sampleCount {
                    printError("warning: requested \(sampleCount) sample PNGs but only \(output.samplePNGs.count) were written")
                }
            }
            if output.keyFrames.isEmpty {
                print("No reps detected (no key frames): wrote frames.csv, summary.txt and index.html, no key-frame PNGs.")
            } else {
                print("Wrote \(output.keyFramePNGs.count) key-frame PNGs (of \(output.keyFrames.count)) plus index.html.")
            }
            print("Debug output: \(outURL.path)")
            return 0
        } catch is CancellationError {
            printError("\ncancelled")
            return 130
        } catch {
            printError("\(file.lastPathComponent): \(describe(error, file: file))")
            return 1
        }
    }

    /// Runs the pipeline while rendering progress on stderr.
    /// Same stages and numbers as `PosePipeline.report(videoAt:)` (one selection over the chosen pass, then the
    /// automatic analysis), split so the chosen pass can be shown. `--passes plain` injects the plain-only source.
    private static func analyzeWithProgress(
        _ file: URL, passes: PassesMode, scout: Bool, stageTiming: StageTimingHandler? = nil
    ) async throws -> (PipelineReport, DetectionPass) {
        let started = ContinuousClock.now
        let (set, selection, _) = try await candidatesAndSelection(file, passes: passes, scout: scout, stageTiming: stageTiming)
        var report = PosePipeline.report(from: set, selection: selection, choice: .automatic, analyzer: SquatAnalyzer(),
                                         stageTiming: stageTiming)
        report.diagnostics.processingTime = seconds(since: started)
        return (report, set.pass)
    }

    // MARK: - Timing (--timing)

    private static func printTiming(_ t: StageTimings) {
        for line in TimingOutput.lines(t) { print(line) }
    }

    /// Collects the stage callbacks of one clip; a stage that never fired (e.g. an empty clip) reads 0.
    private final class StageRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: [PipelineStage: TimeInterval] = [:]
        var handler: StageTimingHandler { { [self] stage, s in lock.withLock { seconds[stage] = s } } }
        func timings(total: TimeInterval, frameCount: Int) -> StageTimings {
            let s = lock.withLock { seconds }
            return StageTimings(
                open: s[.open] ?? 0, decodeConvert: s[.decodeConvert] ?? 0, vision: s[.vision] ?? 0,
                linkScore: s[.linkScore] ?? 0, analyze: s[.analyze] ?? 0, total: total, frameCount: frameCount,
                peakFootprintMB: PeakFootprint.megabytes())
        }
    }

    private static func withProgress<T: Sendable>(
        _ file: URL, _ body: (AsyncStream<Double>.Continuation) async throws -> T
    ) async throws -> T {
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        let interactive = isatty(STDERR_FILENO) != 0
        let renderer = Task {
            var lastShown = -1
            for await value in stream {
                let pct = Int((min(max(value, 0), 1) * 100).rounded())
                // TTY: redraw every percent. Piped/logged: a line every 10% to avoid spam.
                guard pct != lastShown, interactive || pct % 10 == 0 else { continue }
                lastShown = pct
                if interactive {
                    FileHandle.standardError.write(Data("\r\(file.lastPathComponent): \(pct)%".utf8))
                } else {
                    printError("\(file.lastPathComponent): \(pct)%")
                }
            }
            if interactive { FileHandle.standardError.write(Data("\n".utf8)) }
        }
        do {
            let value = try await body(continuation)
            await renderer.value
            return value
        } catch {
            continuation.finish()
            await renderer.value
            throw error
        }
    }

    private static func describe(_ error: Error, file: URL) -> String {
        if let e = error as? VideoProcessorError {
            switch e {
            case .fileNotFound: return "file not found"
            case .noVideoTrack: return "file has no video track"
            case .unreadable: return "file could not be read as a video (corrupt or unsupported)"
            }
        }
        return error.localizedDescription
    }

    // MARK: - Human output

    private static func printHuman(file: URL, report: PipelineReport, showName: Bool, choice: TrackID? = nil,
                                   pass: DetectionPass = .plain) {
        let a = report.analysis, d = report.diagnostics
        print(showName ? "== \(file.lastPathComponent) ==" : "Video: \(file.lastPathComponent)")
        if let choice { print(ManualTrackOutput.choiceLine(track: choice)) }
        if let line = PassOutput.line(for: pass) { print(line) }
        if a.reps.isEmpty {
            print("Reps: none detected")
        } else {
            print("Reps: \(a.reps.count)")
            for (i, r) in a.reps.enumerated() {
                let angle = r.minHipKneeAnkleAngleDegrees.map { String(format: "%.0f deg", $0) } ?? "n/a"
                print(String(
                    format: "  #%d  %-9@  min hip-knee-ankle %@  bottom %.2fs  duration %.2fs  confidence %.2f",
                    i + 1, verdictName(r.verdict) as NSString, angle as NSString, r.bottomTime, r.duration, r.confidence))
            }
        }
        if a.warnings.isEmpty {
            print("Warnings: none")
        } else {
            print("Warnings: " + a.warnings.map(warningText).joined(separator: "; "))
        }
        print("Side used: \(a.sideUsed.map(sideName) ?? "none")")
        print(String(
            format: "Diagnostics: %d frames, %d with hip+knee+ankle (%.0f%%), source start %.3fs, processed in %.1fs",
            d.frameCount, d.framesWithLegDetected, d.detectionRate * 100, d.originalStartTime, d.processingTime))
    }

    /// Subject-selection summary for --debug (the plain report/--json shapes do not carry the selection).
    private static func printSelection(_ sel: SubjectSelection, automaticLabel: Bool) {
        print(selectionText(sel, automaticLabel: automaticLabel))
    }

    /// Pure formatter behind `printSelection` (no trailing newline).
    /// `automaticLabel` (with --track): the line says `Subject (automatic):` because the selection, its status
    /// and the `*` describe the automatic outcome, not the manual track that was analyzed.
    static func selectionText(_ sel: SubjectSelection, automaticLabel: Bool = false) -> String {
        let n = sel.tracks.count
        let subject = automaticLabel ? "Subject (automatic):" : "Subject:"
        var lines: [String] = []
        switch sel.status {
        case .chosen: lines.append("\(subject) chosen track \(sel.autoChoice.map(String.init) ?? "?") of \(n) tracks")
        case .ambiguous: lines.append("\(subject) ambiguous (\(n) tracks, none chosen automatically)")
        case .none: lines.append("\(subject) none (\(n) tracks)")
        }
        if sel.loneEligibleOfMany { lines.append("selection note: only 1 of \(n) tracks eligible") }
        for t in sel.tracks.sorted(by: { $0.id < $1.id }) {
            guard let sc = sel.scores[t.id] else { continue }
            lines.append(String(format: "  track %d%@  frames %d  validCoverage %.2f  squatMotion %.3f  score %.3f  eligible %@",
                                t.id, (t.id == sel.autoChoice ? " *" : "") as NSString, sc.frames, sc.validCoverage, sc.squatMotion,
                                sc.score, (sc.eligible ? "yes" : "no") as NSString))
        }
        return lines.joined(separator: "\n")
    }

    static func verdictName(_ v: DepthVerdict) -> String {
        switch v {
        case .pass: "pass"
        case .fail: "fail"
        case .uncertain: "uncertain"
        }
    }

    static func sideName(_ s: Side) -> String { s == .left ? "left" : "right" }

    static func warningText(_ w: AnalysisWarning) -> String {
        switch w {
        case .frontViewSuspected: "frontViewSuspected (camera looks head-on; depth unreliable)"
        case .insufficientData: "insufficientData (too few frames with a detected leg)"
        case .lowOverallConfidence: "lowOverallConfidence (keypoints were low confidence)"
        }
    }

    // MARK: - JSON

    private struct JSONReport: Encodable {
        struct Rep: Encodable {
            var verdict: String
            var minHipKneeAnkleAngleDegrees: Double?
            var bottomTime: Double
            var duration: Double
            var confidence: Double
        }
        struct Diagnostics: Encodable {
            var frameCount: Int
            var framesWithLegDetected: Int
            var detectionRate: Double
            var originalStartTime: Double
            var processingTime: Double
        }
        var file: String
        var reps: [Rep]?
        var warnings: [String]?
        var sideUsed: String?
        var diagnostics: Diagnostics?
        var error: String?
        var notice: String = CLI.notice
        /// Only set with --track; nil is omitted by the synthesized encoder, so output without it is unchanged.
        var choice: ManualTrackOutput.JSONChoice?
        /// Only set for a mirrored clip ("mirrored"); omitted when nil, so plain output is unchanged.
        var pass: String?
        /// Only set with --timing; omitted when nil, so output without the flag is unchanged.
        var timing: StageTimings?

        init(file: String, report: PipelineReport?, error: String?) {
            self.file = file
            self.error = error
            guard let report else { return }
            reps = report.analysis.reps.map {
                Rep(verdict: CLI.verdictName($0.verdict), minHipKneeAnkleAngleDegrees: $0.minHipKneeAnkleAngleDegrees,
                    bottomTime: $0.bottomTime, duration: $0.duration, confidence: $0.confidence)
            }
            warnings = report.analysis.warnings.map(FixtureNames.warning)
            sideUsed = report.analysis.sideUsed.map(CLI.sideName)
            let d = report.diagnostics
            diagnostics = Diagnostics(
                frameCount: d.frameCount, framesWithLegDetected: d.framesWithLegDetected,
                detectionRate: d.detectionRate, originalStartTime: d.originalStartTime, processingTime: d.processingTime)
        }
    }

    private enum JSONPayload { case single(JSONReport), array([JSONReport]) }

    private static func emitJSON(_ payload: JSONPayload) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data: Data
            switch payload {
            case .single(let r): data = try encoder.encode(r)
            case .array(let rs): data = try encoder.encode(rs)
            }
            print(String(decoding: data, as: UTF8.self))
        } catch {
            printError("could not encode JSON: \(error.localizedDescription)")
        }
    }

    static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
