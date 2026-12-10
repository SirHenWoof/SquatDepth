import Foundation
import SquatCore
import Synchronization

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
    /// Time ranges (normalized clip time) the analysis was restricted to; `[]` = the whole clip.
    /// Equals `AnalysisTrace.analysisWindows` of the analysed subject on every report path. Not part of
    /// squat-cli `--json` output.
    public var analysisWindows: [ClosedRange<TimeInterval>]

    public init(
        frameCount: Int, framesWithLegDetected: Int, detectionRate: Double,
        originalStartTime: TimeInterval, processingTime: TimeInterval,
        analysisWindows: [ClosedRange<TimeInterval>] = []
    ) {
        self.analysisWindows = analysisWindows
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
    /// Subject tracks, scores and status behind `poseFrames` (additive; `.empty` when not computed).
    public var selection: SubjectSelection
    /// Who `poseFrames` belong to (milestone 5, P3: `squat-cli --debug --track N`). `.automatic` means
    /// `selection.autoChoice`. The debug writer highlights `selection.resolve(choice)`, not `autoChoice`.
    /// Contract: Tests/SquatPipelineTests/CLITrackChoiceTests.swift.
    public var choice: SubjectChoice
    /// Both passes' scores and why one was picked (mirror pass), when stage 1 ran both; nil when only the plain
    /// pass ran (an injected `candidateSource` without `mirroredSource`) or the report was built from stored
    /// candidates (the unchosen mirrored set is not kept). For the `--debug` summary.
    public var passDecision: PassDecision?

    public init(report: PipelineReport, trace: AnalysisTrace, poseFrames: [PoseFrame],
                imageAspectRatio: Double, configuration: SquatAnalyzer.Configuration,
                selection: SubjectSelection = .empty, choice: SubjectChoice = .automatic,
                passDecision: PassDecision? = nil) {
        self.selection = selection
        self.choice = choice
        self.passDecision = passDecision
        self.report = report
        self.trace = trace
        self.poseFrames = poseFrames
        self.imageAspectRatio = imageAspectRatio
        self.configuration = configuration
    }
}

/// Pipeline stages reported to a `StageTimingHandler` (T0.1, `squat-cli --timing`).
/// Contract: Tests/SquatPipelineTests/CLITimingTests.swift.
public enum PipelineStage: String, Sendable, CaseIterable {
    /// Asset/track/reader setup, before the first frame is delivered.
    case open
    /// Frame decode, orientation and downscale conversion (decode wall time minus Vision time).
    case decodeConvert
    /// Summed time inside the candidate source (Vision).
    case vision
    /// `SubjectSelection.select` (link, score, choose).
    case linkScore
    /// `SquatAnalyzer` on the chosen frames.
    case analyze
}

/// Receives (stage, seconds), each stage at most once per run, in `PipelineStage.allCases` order.
public typealias StageTimingHandler = @Sendable (PipelineStage, TimeInterval) -> Void

/// All stage timings of one run plus throughput and memory; what `--timing` prints and encodes.
/// JSON keys: open, decodeConvert, vision, linkScore, analyze, total, framesPerSecond, peakFootprintMB
/// (`frameCount` is folded into `framesPerSecond`).
public struct StageTimings: Sendable, Equatable, Encodable {
    public var open: Double
    public var decodeConvert: Double
    public var vision: Double
    public var linkScore: Double
    public var analyze: Double
    public var total: Double
    public var frameCount: Int
    public var peakFootprintMB: Double

    public init(open: Double, decodeConvert: Double, vision: Double, linkScore: Double, analyze: Double,
                total: Double, frameCount: Int, peakFootprintMB: Double) {
        self.open = open; self.decodeConvert = decodeConvert; self.vision = vision
        self.linkScore = linkScore; self.analyze = analyze; self.total = total
        self.frameCount = frameCount; self.peakFootprintMB = peakFootprintMB
    }

    /// `frameCount / total`, 0 when `total <= 0`.
    public var framesPerSecond: Double { total > 0 ? Double(frameCount) / total : 0 }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        let fields: [(String, Double)] = [
            ("open", open), ("decodeConvert", decodeConvert), ("vision", vision), ("linkScore", linkScore),
            ("analyze", analyze), ("total", total), ("framesPerSecond", framesPerSecond),
            ("peakFootprintMB", peakFootprintMB),
        ]
        for (key, value) in fields { try c.encode(value, forKey: AnyKey(key)) }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// Human text for `--timing`. Pure.
public enum TimingOutput {
    /// 8 lines, in this order, seconds `%.3f`, fps `%.1f`, MB `%.1f`:
    ///   timing open: 0.012s / timing decode+convert: 1.000s / timing vision: 2.000s / timing link/score: 0.003s /
    ///   timing analyze: 0.004s / timing total: 3.500s / timing frames/s: 85.7 / timing peak footprint: 123.4 MB
    public static func lines(_ t: StageTimings) -> [String] {
        func s(_ label: String, _ v: Double) -> String { String(format: "timing %@: %.3fs", label as NSString, v) }
        return [
            s("open", t.open), s("decode+convert", t.decodeConvert), s("vision", t.vision),
            s("link/score", t.linkScore), s("analyze", t.analyze), s("total", t.total),
            String(format: "timing frames/s: %.1f", t.framesPerSecond),
            String(format: "timing peak footprint: %.1f MB", t.peakFootprintMB),
        ]
    }
}

/// Per-frame candidate source (Vision by default; scripted in tests). Order of the people is unspecified.
/// A mirrored source returns people already mapped back to the original image (`MirrorMapping`).
public typealias CandidateSource = @Sendable (VideoFrame) async throws -> [[SquatCore.Joint: Keypoint]]

/// Receives the pass decision once per `detectCandidates` run that ran both passes (never for plain-only runs).
public typealias PassDecisionHandler = @Sendable (PassDecision) -> Void

/// P2b (STUB): receives the scout plan outcome once per `detectCandidates` run (`.noScout` for clips that are
/// not scouted, including `scoutConfig == nil`).
public typealias ScoutOutcomeHandler = @Sendable (ScoutPlan.Outcome) -> Void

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
    /// Stages: `detectCandidates` (Vision, every person per frame) -> `SubjectSelection` (link, score,
    /// choose `.automatic`) -> `report(from:)`. Throws `VideoProcessorError` for missing/unreadable files
    /// and `CancellationError` when the calling task is cancelled; source errors propagate unchanged.
    /// - Parameters:
    ///   - url: Video file.
    ///   - processor: Frame reader configuration (downsampling, frame-rate cap).
    ///   - analyzer: Analyzer (and thresholds) to apply to the keypoint series.
    ///   - progress: Optional progress stream (0...1); always finished.
    ///   - candidateSource: Per-frame people source; Vision when nil (tests inject scripted detections).
    ///   - mirroredSource: Per-frame mirrored-pass source (people already unmirrored). When both sources are
    ///     nil, Vision runs both passes on every frame; an injected `candidateSource` alone runs plain only.
    ///   - pauseGate: Awaited before each source call (D1 background pause); nil = never pauses.
    public static func report(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        progress: AsyncStream<Double>.Continuation? = nil,
        candidateSource: CandidateSource? = nil,
        mirroredSource: CandidateSource? = nil,
        stageTiming: StageTimingHandler? = nil,
        pauseGate: PauseGate? = nil,
        scoutConfig: ScoutPlan.Config? = ScoutPlan.Config()
    ) async throws -> PipelineReport {
        let started = ContinuousClock.now
        let set = try await detectCandidates(
            videoAt: url, processor: processor, progress: progress, candidateSource: candidateSource,
            mirroredSource: mirroredSource, stageTiming: stageTiming, pauseGate: pauseGate,
            analyzer: analyzer, scoutConfig: scoutConfig)
        guard let stageTiming else { return report(from: set, choice: .automatic, analyzer: analyzer, started: started) }
        // Same steps as `report(from:choice:analyzer:started:)`, split so link/score and analyze are timed apart.
        let selecting = ContinuousClock.now
        let resolved = resolve(set, choice: .automatic)
        stageTiming(.linkScore, seconds(since: selecting))
        let analyzing = ContinuousClock.now
        let result = makeReport(resolved.frames, set: set, analyzer: analyzer, started: started)
        stageTiming(.analyze, seconds(since: analyzing))
        return result
    }

    /// Like `report`, but also keeps the per-frame `AnalysisTrace`, the chosen pose frames and the
    /// `SubjectSelection` so a debug writer can inspect them. `debug.report.analysis` equals what
    /// `report` returns (one shared analyzer implementation). Never holds video frames.
    public static func debugReport(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        progress: AsyncStream<Double>.Continuation? = nil,
        candidateSource: CandidateSource? = nil,
        mirroredSource: CandidateSource? = nil
    ) async throws -> DebugReport {
        let started = ContinuousClock.now
        let (set, decision) = try await detectPasses(
            videoAt: url, processor: processor, progress: progress, candidateSource: candidateSource,
            mirroredSource: mirroredSource, stageTiming: nil, pauseGate: nil)
        let (selection, frames) = resolve(set, choice: .automatic)
        let (analysis, trace) = analyze(frames: frames, set: set, analyzer: analyzer)
        let diag = diagnostics(
            frames: frames, originalStartTime: set.originalStartTime, analysisWindows: trace.analysisWindows,
            analyzer: analyzer, started: started)
        return DebugReport(
            report: PipelineReport(analysis: analysis, diagnostics: diag),
            trace: trace, poseFrames: frames, imageAspectRatio: set.imageAspectRatio,
            configuration: analyzer.configuration, selection: selection, passDecision: decision)
    }

    /// THE shared analysis entry (mirror pass): `analyzer.analyzeWithTrace(frames:imageAspectRatio:)` on the
    /// chosen subject's `frames`, then, when `set.pass == .mirrored`, `PlainConfirmation.reconcile` against the
    /// analysis (same analyzer) of `PlainShadow.poseFrames(...)` built from `set.plainCandidates` (no companion =
    /// no plain evidence, so every mirrored fail becomes `.uncertain`). `makeReport`, both `debugReport`
    /// overloads, `report(from:selection:...)`, `DiagnosticsFile.debugReport` and `OverlayTimelineBuilder` must all go
    /// through it so reports, replays and overlays agree.
    ///
    /// `frames` must be one per `set.times` entry (as `SubjectSelection.poseFrames(for:in:)` builds them): frame i
    /// is matched against `set.plainCandidates[i]`. The trace is always the chosen frames' own (reconciliation
    /// changes verdicts, never what the overlay draws). A plain set returns exactly `analyzeWithTrace`'s output;
    /// a mirrored result without any `.fail` rep skips the shadow analysis (only fails can change).
    public static func analyze(
        frames: [PoseFrame], set: CandidateSet, analyzer: SquatAnalyzer
    ) -> (result: AnalysisResult, trace: AnalysisTrace) {
        let (result, trace) = analyzer.analyzeWithTrace(frames: frames, imageAspectRatio: set.imageAspectRatio)
        guard set.pass == .mirrored, result.reps.contains(where: { $0.verdict == .fail }) else { return (result, trace) }
        let shadow = PlainShadow.poseFrames(
            chosen: frames, plain: set.plainCandidates ?? [], times: frames.map(\.time),
            imageAspectRatio: set.imageAspectRatio)
        let plain = analyzer.analyze(frames: shadow, imageAspectRatio: set.imageAspectRatio)
        return (PlainConfirmation.reconcile(chosen: result, plain: plain), trace)
    }

    /// Stage 1: runs the video through the candidate source(s) and keeps every candidate per frame, keyed by
    /// frame index. The handler returns no keypoints (selection happens afterwards, once whole tracks can be
    /// judged); no pixel buffers are retained, only joint dictionaries.
    ///
    /// Passes (mirror pass): with no sources injected, Vision runs the plain and the mirrored pass on every frame
    /// (`VisionPoseProvider.detectCandidatePair`) and `PassChooser` picks one pass for the whole clip; the
    /// returned set is that pass (with the plain companion when mirrored wins), so everything downstream is
    /// unchanged. An injected `candidateSource` without `mirroredSource` runs the plain pass only and returns
    /// exactly what it did before the mirror pass. `passDecision` is called once, only when both passes ran.
    /// Stage timing: `vision` covers both passes; the pass choice (linking and scoring both passes) runs after
    /// the stage-1 timings are taken, so it is in no stage, only in the caller's total.
    public static func detectCandidates(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        progress: AsyncStream<Double>.Continuation? = nil,
        candidateSource: CandidateSource? = nil,
        mirroredSource: CandidateSource? = nil,
        stageTiming: StageTimingHandler? = nil,
        pauseGate: PauseGate? = nil,
        passDecision: PassDecisionHandler? = nil,
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        scoutConfig: ScoutPlan.Config? = ScoutPlan.Config(),
        scoutOutcome: ScoutOutcomeHandler? = nil
    ) async throws -> CandidateSet {
        let (set, decision) = try await detectPasses(
            videoAt: url, processor: processor, progress: progress, candidateSource: candidateSource,
            mirroredSource: mirroredSource, stageTiming: stageTiming, pauseGate: pauseGate)
        if let decision { passDecision?(decision) }
        return set
    }

    /// People of one frame from each pass that ran (`mirrored` nil = the plain pass only).
    private typealias FramePeople = (plain: [[SquatCore.Joint: Keypoint]], mirrored: [[SquatCore.Joint: Keypoint]]?)
    private typealias PassSource = @Sendable (VideoFrame) async throws -> FramePeople

    /// `detectCandidates` plus the pass decision (nil when only the plain pass ran).
    private static func detectPasses(
        videoAt url: URL,
        processor: VideoProcessor,
        progress: AsyncStream<Double>.Continuation?,
        candidateSource: CandidateSource?,
        mirroredSource: CandidateSource?,
        stageTiming: StageTimingHandler?,
        pauseGate: PauseGate?
    ) async throws -> (set: CandidateSet, decision: PassDecision?) {
        let opening = ContinuousClock.now
        let base: PassSource
        switch (candidateSource, mirroredSource) {
        case let (plain?, mirrored?):
            base = { frame in (try await plain(frame), try await mirrored(frame)) }
        case let (plain?, nil):
            base = { frame in (try await plain(frame), nil) }
        case let (nil, mirrored?):
            let provider = VisionPoseProvider()
            base = { frame in (try await provider.detectCandidates(in: frame), try await mirrored(frame)) }
        case (nil, nil):
            let provider = VisionPoseProvider()  // stateless for candidates; one per video anyway
            base = { frame in
                let pair = try await provider.detectCandidatePair(in: frame)
                return (pair.plain, pair.mirrored)
            }
        }
        let runsMirror = candidateSource == nil || mirroredSource != nil
        // D1: wait at the gate before each Vision call (never mid-request; both passes of a frame run after one
        // wait). No gate = the source unchanged. The wait sits inside the timed `source` call only when gated;
        // a paused stretch would then count as Vision time, but timing (CLI) and pausing (app) are never used
        // together. While paused, the processor's decode thread stops after `processor.lookahead` frames (P1).
        let source: PassSource
        if let pauseGate {
            source = { frame in
                try await pauseGate.waitUntilOpen()
                return try await base(frame)
            }
        } else {
            source = base
        }
        let accumulator = CandidateAccumulator()
        // Clock reads only when timing is requested, so the untimed path is unchanged.
        let clock = stageTiming.map { _ in StageClock() }
        let processed = try await processor.process(url: url, progress: progress) { frame in
            guard let clock else {
                accumulator.store(try await source(frame), at: frame.index)
                return [:]
            }
            clock.markFirstFrame()
            let visionStart = ContinuousClock.now
            let people = try await source(frame)
            clock.addVision(visionStart.duration(to: .now))
            accumulator.store(people, at: frame.index)
            return [:]
        }
        try Task.checkCancellation()
        let (plainByFrame, mirroredByFrame) = accumulator.snapshot()
        let count = processed.poseFrames.count
        let times = processed.poseFrames.map(\.time)
        func set(_ byFrame: [Int: [[SquatCore.Joint: Keypoint]]]) -> CandidateSet {
            CandidateSet(
                times: times,
                candidates: (0..<count).map { (byFrame[$0] ?? []).map(PersonDetection.init) },
                imageAspectRatio: processed.imageAspectRatio,
                originalStartTime: processed.originalStartTime)
        }
        let plain = set(plainByFrame)
        let mirrored = runsMirror ? set(mirroredByFrame) : nil
        if let stageTiming, let clock {
            let wall = seconds(since: opening)
            let (firstFrame, vision) = clock.snapshot()
            // No frame at all: the whole stage was setup.
            let open = firstFrame.map { seconds(from: opening, to: $0) } ?? wall
            stageTiming(.open, open)
            stageTiming(.decodeConvert, max(0, wall - open - vision))
            stageTiming(.vision, vision)
        }
        guard let mirrored else { return (plain, nil) }
        let chosen = PassChooser.chooseWithDecision(plain: plain, mirrored: mirrored)
        return (chosen.set, chosen.decision)
    }

    /// Per-run timing state for `detectCandidates` (the handler is `@Sendable`; frames arrive one at a time).
    private final class StageClock: Sendable {
        private struct State { var firstFrame: ContinuousClock.Instant?; var vision: Duration = .zero }
        private let state = Mutex(State())
        func markFirstFrame() { state.withLock { if $0.firstFrame == nil { $0.firstFrame = .now } } }
        func addVision(_ d: Duration) { state.withLock { $0.vision += d } }
        func snapshot() -> (ContinuousClock.Instant?, TimeInterval) {
            state.withLock { ($0.firstFrame, PosePipeline.seconds($0.vision)) }
        }
    }

    static func seconds(_ d: Duration) -> TimeInterval {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
    private static func seconds(since start: ContinuousClock.Instant) -> TimeInterval { seconds(start.duration(to: .now)) }
    private static func seconds(from a: ContinuousClock.Instant, to b: ContinuousClock.Instant) -> TimeInterval {
        max(0, seconds(a.duration(to: b)))
    }

    /// Stage 3: select the subject (per `choice`) and analyze, without a video. `.automatic` never
    /// guesses: an ambiguous scene yields empty keypoints and an `insufficientData` analysis.
    public static func report(
        from set: CandidateSet,
        choice: SubjectChoice = .automatic,
        analyzer: SquatAnalyzer = SquatAnalyzer()
    ) -> PipelineReport {
        report(from: set, choice: choice, analyzer: analyzer, started: ContinuousClock.now)
    }

    /// Like `report(from:choice:analyzer:)`, but also returns the `SubjectSelection` that produced the
    /// report so callers can tell "several people" (`.ambiguous`) from "nobody found" (`.none`).
    ///
    /// Links, scores and selects ONCE; `report` equals `report(from:choice:analyzer:)` for the same inputs
    /// (except `diagnostics.processingTime`, wall-clock) and `report.analysis` equals
    /// `debugReport(...).report.analysis` for `.automatic`. Pure, synchronous, deterministic.
    /// `.track`/`.point` overrides resolve even when `selection.status` is `.ambiguous`; the selection is
    /// returned unchanged (its status always describes the automatic outcome).
    public static func reportWithSelection(
        from set: CandidateSet,
        choice: SubjectChoice = .automatic,
        analyzer: SquatAnalyzer = SquatAnalyzer()
    ) -> (report: PipelineReport, selection: SubjectSelection) {
        let resolved = resolve(set, choice: choice)
        let report = makeReport(resolved.frames, set: set, analyzer: analyzer, started: ContinuousClock.now)
        return (report, resolved.selection)
    }

    /// Re-analyzes `choice` using an ALREADY-BUILT `selection` (milestone 5, P2: after the person picker).
    ///
    /// Never links or scores: the frames are `selection.poseFrames(for: choice, in: set)` (tracks, ids and
    /// `autoChoice` exactly as passed; `set` supplies only times, aspect and originalStartTime; a `.point` choice is
    /// matched with `selection.imageAspectRatio`). Equals
    /// `reportWithSelection(from: set, choice: choice, analyzer: analyzer).report` (except the wall-clock
    /// `diagnostics.processingTime`) whenever `selection == SubjectSelection.select(from: set)`.
    /// Contract: Tests/SquatPipelineTests/ReportFromSelectionTests.swift.
    public static func report(
        from set: CandidateSet,
        selection: SubjectSelection,
        choice: SubjectChoice,
        analyzer: SquatAnalyzer,
        stageTiming: StageTimingHandler? = nil
    ) -> PipelineReport {
        let started = ContinuousClock.now
        let result = makeReport(selection.poseFrames(for: choice, in: set), set: set, analyzer: analyzer, started: started)
        stageTiming?(.analyze, seconds(since: started))
        return result
    }

    /// Debug counterpart of `report(from:selection:choice:analyzer:)` (milestone 5, P3): never links or
    /// scores; `selection` is kept unchanged and `choice` is recorded so the debug writer follows it.
    /// Contract: Tests/SquatPipelineTests/CLITrackChoiceTests.swift.
    public static func debugReport(
        from set: CandidateSet,
        selection: SubjectSelection,
        choice: SubjectChoice,
        analyzer: SquatAnalyzer = SquatAnalyzer()
    ) -> DebugReport {
        let started = ContinuousClock.now
        let frames = selection.poseFrames(for: choice, in: set)
        let (analysis, trace) = analyze(frames: frames, set: set, analyzer: analyzer)
        let diag = diagnostics(
            frames: frames, originalStartTime: set.originalStartTime, analysisWindows: trace.analysisWindows,
            analyzer: analyzer, started: started)
        return DebugReport(
            report: PipelineReport(analysis: analysis, diagnostics: diag),
            trace: trace, poseFrames: frames, imageAspectRatio: set.imageAspectRatio,
            configuration: analyzer.configuration, selection: selection, choice: choice)
    }

    private static func report(
        from set: CandidateSet, choice: SubjectChoice, analyzer: SquatAnalyzer, started: ContinuousClock.Instant
    ) -> PipelineReport {
        makeReport(resolve(set, choice: choice).frames, set: set, analyzer: analyzer, started: started)
    }

    /// The single place where candidates are linked, scored and selected (`SubjectSelection.select`) and
    /// the chosen subject's frames are extracted. `selection` is always the automatic outcome.
    private static func resolve(
        _ set: CandidateSet, choice: SubjectChoice
    ) -> (selection: SubjectSelection, frames: [PoseFrame]) {
        let selection = SubjectSelection.select(from: set)
        return (selection, selection.poseFrames(for: choice, in: set))
    }

    private static func makeReport(
        _ frames: [PoseFrame], set: CandidateSet, analyzer: SquatAnalyzer, started: ContinuousClock.Instant
    ) -> PipelineReport {
        // The shared `analyze(frames:set:analyzer:)` (trace included: the windows are only computed alongside
        // it). Same single `analyzeCore` implementation, so the analysis is identical; the extra cost is the
        // O(n) per-frame trace (the overlay builder already pays it once more for the same frames).
        let (analysis, trace) = analyze(frames: frames, set: set, analyzer: analyzer)
        return PipelineReport(
            analysis: analysis,
            diagnostics: diagnostics(
                frames: frames, originalStartTime: set.originalStartTime, analysisWindows: trace.analysisWindows,
                analyzer: analyzer, started: started))
    }

    /// Lock-protected per-frame store for the pass-1 handler (frames may be handled concurrently). Holds each
    /// pass that ran (two passes = about twice the joint dictionaries until the pass is chosen).
    private final class CandidateAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var byFrame: [Int: [[SquatCore.Joint: Keypoint]]] = [:]
        private var mirroredByFrame: [Int: [[SquatCore.Joint: Keypoint]]] = [:]
        func store(_ people: FramePeople, at index: Int) {
            lock.withLock {
                byFrame[index] = people.plain
                if let mirrored = people.mirrored { mirroredByFrame[index] = mirrored }
            }
        }
        func snapshot() -> (plain: [Int: [[SquatCore.Joint: Keypoint]]], mirrored: [Int: [[SquatCore.Joint: Keypoint]]]) {
            lock.withLock { (byFrame, mirroredByFrame) }
        }
    }

    private static func diagnostics(
        frames: [PoseFrame], originalStartTime: TimeInterval, analysisWindows: [ClosedRange<TimeInterval>],
        analyzer: SquatAnalyzer, started: ContinuousClock.Instant
    ) -> PipelineDiagnostics {
        let floor = analyzer.configuration.validConfidence
        let detected = frames.filter { hasWholeLeg($0, minConfidence: floor) }.count
        let total = frames.count
        let elapsed = started.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return PipelineDiagnostics(
            frameCount: total,
            framesWithLegDetected: detected,
            detectionRate: total > 0 ? Double(detected) / Double(total) : 0,
            originalStartTime: originalStartTime,
            processingTime: seconds,
            analysisWindows: analysisWindows)
    }

    /// True when one side has hip, knee and ankle all at or above `minConfidence`.
    static func hasWholeLeg(_ frame: PoseFrame, minConfidence: Double) -> Bool {
        func ok(_ j: Joint) -> Bool { (frame.keypoints[j]?.confidence ?? 0) >= minConfidence }
        return (ok(.leftHip) && ok(.leftKnee) && ok(.leftAnkle))
            || (ok(.rightHip) && ok(.rightKnee) && ok(.rightAnkle))
    }
}
