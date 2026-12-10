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

/// P2b: receives the scout plan outcome once per `detectCandidates` run (`.noScout` for clips that are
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
    /// Scouts like `detectCandidates` (same `scoutConfig` rule), so a long clip's debug bundle describes the same
    /// merged set as its report.
    public static func debugReport(
        videoAt url: URL,
        processor: VideoProcessor = VideoProcessor(),
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        progress: AsyncStream<Double>.Continuation? = nil,
        candidateSource: CandidateSource? = nil,
        mirroredSource: CandidateSource? = nil,
        scoutConfig: ScoutPlan.Config? = ScoutPlan.Config()
    ) async throws -> DebugReport {
        let started = ContinuousClock.now
        let (set, decision) = try await detectPasses(
            videoAt: url, processor: processor, progress: progress, candidateSource: candidateSource,
            mirroredSource: mirroredSource, stageTiming: nil, pauseGate: nil, analyzer: analyzer,
            scoutConfig: scoutConfig, scoutOutcome: nil)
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
    ///
    /// Scout and focus (P2b, docs/long-clip-perf-plan.md). With a non-nil `scoutConfig` (the default), a clip that
    /// `ScoutPlan.shouldScout` accepts (its video track at least `scoutMinDuration` long, and an `analyzer` that trims
    /// to squats) is scouted:
    ///  1. scout: the plain pass alone on every `ScoutPlan.scoutStride`-th kept frame of the whole clip;
    ///  2. bridges: the plain pass at full rate on `ScoutBridge.ranges` (where the stride may have split a focus
    ///     person's track; without them a split renumbers tracks and can cut a lifter in two), merged into the scout
    ///     set;
    ///  3. `ScoutPlan.plan` on that set (with `analyzer`);
    ///  4. focus: the configured passes at full rate on each focus range only (one range decode each, its frame-rate
    ///     cap seeded from the scout so the focus frames are exactly the whole-clip decode's frames there);
    ///  5. `ScoutMerge.merge`: scout frames outside the focus plus full-rate frames inside, the pass scored on the
    ///     focus frames only with `PassChooser.margin` converted from clip frames to focus frames (x clip frames /
    ///     focus frames: outside the focus only plain ran, so the passes count as equal there); that decision goes
    ///     to `passDecision`, its `margin` the converted one, and its chosen pass's `lifter` renumbered to the
    ///     returned set's track ids (the other pass's `lifter` is an id among that pass's focus-frame tracks).
    /// A frame the scout or a bridge already ran plain on is not run plain again (stages 2 and 4 reuse its people and
    /// run only the mirrored pass; Vision gives the same people for the same frame). A `.wholeClip` plan (the scout
    /// found no rep to focus on) runs the full-rate decode over the whole clip (with that reuse) and returns today's
    /// set; the scout was extra work. A nil `scoutConfig`, or a clip that is not scouted, takes
    /// today's path unchanged (plus one cheap track-duration read when `scoutConfig` is non-nil). `scoutOutcome` is
    /// called once per run, before the full-rate stage: the plan, or `.noScout`.
    /// Progress of a scouted run: one stream over both stages (see `ScoutProgress`), non-decreasing, 1.0 only at the
    /// very end, always finished. Cancellation and `pauseGate` apply in both stages (the gate before every source call).
    /// Stage timing of a scouted run: `open` = until the scout's first frame, `vision` = both stages, `decodeConvert` =
    /// the rest of the decoding wall time; the plan, the merge and the pass choice are in no stage.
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
            mirroredSource: mirroredSource, stageTiming: stageTiming, pauseGate: pauseGate, analyzer: analyzer,
            scoutConfig: scoutConfig, scoutOutcome: scoutOutcome)
        if let decision { passDecision?(decision) }
        return set
    }

    /// People of one frame from each pass that ran (`mirrored` nil = the plain pass only).
    private typealias FramePeople = (plain: [[SquatCore.Joint: Keypoint]], mirrored: [[SquatCore.Joint: Keypoint]]?)
    private typealias PassSource = @Sendable (VideoFrame) async throws -> FramePeople

    /// The per-frame sources of one run, `PauseGate` already applied.
    private struct RunSources: Sendable {
        /// Today's source: both passes, or the plain pass only when only `candidateSource` is injected.
        var full: PassSource
        /// The plain pass alone (the scout); `mirrored` is always nil.
        var plain: PassSource
        /// Whether `full` runs the mirrored pass.
        var runsMirror: Bool
        /// The mirrored pass alone (nil when `full` does not run it), for frames whose plain people are known.
        var mirroredOnly: CandidateSource?
    }

    private static func makeSources(
        candidateSource: CandidateSource?, mirroredSource: CandidateSource?, pauseGate: PauseGate?
    ) -> RunSources {
        let base: PassSource
        let plainPass: CandidateSource
        let mirroredPass: CandidateSource?
        switch (candidateSource, mirroredSource) {
        case let (plain?, mirrored?):
            base = { frame in (try await plain(frame), try await mirrored(frame)) }
            plainPass = plain
            mirroredPass = mirrored
        case let (plain?, nil):
            base = { frame in (try await plain(frame), nil) }
            plainPass = plain
            mirroredPass = nil
        case let (nil, mirrored?):
            let provider = VisionPoseProvider()
            base = { frame in (try await provider.detectCandidates(in: frame), try await mirrored(frame)) }
            plainPass = { frame in try await provider.detectCandidates(in: frame) }
            mirroredPass = mirrored
        case (nil, nil):
            let provider = VisionPoseProvider()  // stateless for candidates; one per video anyway
            base = { frame in
                let pair = try await provider.detectCandidatePair(in: frame)
                return (pair.plain, pair.mirrored)
            }
            // The same requests and orientations as the pair's halves (`detectCandidatePair` doc); checked
            // identical to the pair's output on IMG_7327 frames.
            plainPass = { frame in try await provider.detectCandidates(in: frame) }
            mirroredPass = { frame in try await provider.detectMirroredCandidates(in: frame) }
        }
        let runsMirror = candidateSource == nil || mirroredSource != nil
        let scout: PassSource = { frame in (try await plainPass(frame), nil) }
        // D1: wait at the gate before each Vision call (never mid-request; both passes of a frame run after one
        // wait). No gate = the source unchanged. The wait sits inside the timed `source` call only when gated;
        // a paused stretch would then count as Vision time, but timing (CLI) and pausing (app) are never used
        // together. While paused, the processor's decode thread stops after `processor.lookahead` frames (P1).
        guard let pauseGate else {
            return RunSources(full: base, plain: scout, runsMirror: runsMirror, mirroredOnly: mirroredPass)
        }
        var gatedMirrored: CandidateSource?
        if let mirroredPass {
            gatedMirrored = { frame in
                try await pauseGate.waitUntilOpen()
                return try await mirroredPass(frame)
            }
        }
        return RunSources(
            full: { frame in
                try await pauseGate.waitUntilOpen()
                return try await base(frame)
            },
            plain: { frame in
                try await pauseGate.waitUntilOpen()
                return try await scout(frame)
            },
            runsMirror: runsMirror,
            mirroredOnly: gatedMirrored)
    }

    /// `detectCandidates` plus the pass decision (nil when only the plain pass ran).
    private static func detectPasses(
        videoAt url: URL,
        processor: VideoProcessor,
        progress: AsyncStream<Double>.Continuation?,
        candidateSource: CandidateSource?,
        mirroredSource: CandidateSource?,
        stageTiming: StageTimingHandler?,
        pauseGate: PauseGate?,
        analyzer: SquatAnalyzer,
        scoutConfig: ScoutPlan.Config?,
        scoutOutcome: ScoutOutcomeHandler?
    ) async throws -> (set: CandidateSet, decision: PassDecision?) {
        let opening = ContinuousClock.now
        let sources = makeSources(candidateSource: candidateSource, mirroredSource: mirroredSource, pauseGate: pauseGate)
        // Clock reads only when timing is requested, so the untimed path is unchanged.
        let clock = stageTiming.map { _ in StageClock() }
        if let scoutConfig, let duration = await VideoProcessor.videoTrackDuration(of: url),
           ScoutPlan.shouldScout(clipDuration: duration, analyzer: analyzer, config: scoutConfig) {
            return try await scoutAndFocus(
                url: url, processor: processor, clipDuration: duration, progress: progress, sources: sources,
                clock: clock, stageTiming: stageTiming, opening: opening, analyzer: analyzer, config: scoutConfig,
                scoutOutcome: scoutOutcome)
        }
        scoutOutcome?(.noScout)
        // Today's path: every kept frame, the configured passes, the processor's own progress stream.
        let store = CandidateAccumulator()
        let processed = try await processor.process(
            url: url, progress: progress, handler: frameHandler(sources.full, into: store, clock: clock))
        try Task.checkCancellation()
        let (plain, mirrored) = candidateSets(processed, store, runsMirror: sources.runsMirror)
        if let stageTiming, let clock { reportStageOne(stageTiming, clock: clock, opening: opening) }
        guard let mirrored else { return (plain, nil) }
        let chosen = PassChooser.chooseWithDecision(plain: plain, mirrored: mirrored)
        return (chosen.set, chosen.decision)
    }

    /// The scouted path of `detectPasses` (see `detectCandidates`). `clipDuration` = the video track's duration.
    private static func scoutAndFocus(
        url: URL,
        processor: VideoProcessor,
        clipDuration: TimeInterval,
        progress: AsyncStream<Double>.Continuation?,
        sources: RunSources,
        clock: StageClock?,
        stageTiming: StageTimingHandler?,
        opening: ContinuousClock.Instant,
        analyzer: SquatAnalyzer,
        config: ScoutPlan.Config,
        scoutOutcome: ScoutOutcomeHandler?
    ) async throws -> (set: CandidateSet, decision: PassDecision?) {
        let bar = StagedProgress(progress)
        var succeeded = false
        defer { bar.finish(success: succeeded) }  // always finished; 1.0 only on success
        let passes = sources.runsMirror ? 2 : 1
        let scoutWeight = ScoutProgress.scoutWeight(stride: ScoutPlan.scoutStride, passes: passes)

        // 1. Scout: plain only, every `scoutStride`-th kept frame. It also records every frame the cap keeps, i.e.
        // exactly the frames a whole-clip decode keeps (the stride applies after the cap).
        let scoutStore = CandidateAccumulator()
        let scouted = try await processor.decode(
            url: url, plan: .init(stride: ScoutPlan.scoutStride, recordsCapKept: true),
            progress: { bar.report(scoutWeight * $0) },
            handler: frameHandler(sources.plain, into: scoutStore, clock: clock))
        try Task.checkCancellation()
        let rawScout = candidateSets(scouted.result, scoutStore, runsMirror: false).plain
        let kept = scouted.capKeptTimes

        // 2. Bridges (`ScoutBridge`): full-rate plain frames wherever the scout's sampling may have ended a track
        // that the whole-clip decode keeps alive, so track identities (and the plan) match a whole-clip run.
        let bridging = ContinuousClock.now
        let bridges = ScoutBridge.ranges(scout: rawScout)
        clock?.addOutside(bridging.duration(to: .now))
        let bridgeCounts = bridges.map { Self.count(in: kept, $0) }
        let bridgeTotal = bridgeCounts.reduce(0, +)
        let bridgeEnd = ScoutProgress.bridgeEnd(
            bridgeFrames: bridgeTotal, clipFrames: kept.count, passes: passes, scoutWeight: scoutWeight)
        bar.report(scoutWeight)
        let bridgeParts = try await decodeRanges(
            bridges, counts: bridgeCounts, kept: kept, origin: rawScout.originalStartTime, url: url,
            processor: processor, source: reusing(rawScout, source: sources.plain, mirroredOnly: nil),
            runsMirror: false, clock: clock,
            progress: { bar.report(scoutWeight + (bridgeEnd - scoutWeight) * $0) })
        let scout = bridges.isEmpty ? rawScout : ScoutMerge.merge(
            scout: rawScout, ranges: bridges, focusPlain: Self.joined(bridgeParts.plain, like: rawScout),
            focusMirrored: nil).set

        // 3. Plan. The clip end is the later of the track duration and the last kept frame, so a range clamped to
        // the end still covers the last frame.
        let planning = ContinuousClock.now
        let outcome = ScoutPlan.plan(
            scout: scout, clipDuration: max(clipDuration, kept.last ?? 0), analyzer: analyzer, config: config)
        clock?.addOutside(planning.duration(to: .now))
        scoutOutcome?(outcome)
        try Task.checkCancellation()

        // 4. Full rate on the focus ranges, or on the whole clip. Frames the scout or a bridge already ran plain on
        // run only the mirrored pass (Vision is deterministic per frame: same pixels, same request).
        let focusSource = reusing(scout, source: sources.full, mirroredOnly: sources.runsMirror ? sources.mirroredOnly : nil)
        guard case let .focus(ranges) = outcome else {
            let start = max(bridgeEnd, ScoutProgress.focusStart(
                scoutFrames: scout.times.count, focusFrames: kept.count, passes: passes, scoutWeight: scoutWeight))
            bar.report(start)
            let store = CandidateAccumulator()
            let full = try await processor.decode(
                url: url, plan: .init(), progress: { bar.report(start + (1 - start) * $0) },
                handler: frameHandler(focusSource, into: store, clock: clock))
            try Task.checkCancellation()
            let (plain, mirrored) = candidateSets(full.result, store, runsMirror: sources.runsMirror)
            if let stageTiming, let clock { reportStageOne(stageTiming, clock: clock, opening: opening) }
            succeeded = true
            guard let mirrored else { return (plain, nil) }
            let chosen = PassChooser.chooseWithDecision(plain: plain, mirrored: mirrored)
            return (chosen.set, chosen.decision)
        }

        let counts = ranges.map { Self.count(in: kept, $0) }
        let total = counts.reduce(0, +)
        let start = max(bridgeEnd, ScoutProgress.focusStart(
            scoutFrames: scout.times.count, focusFrames: total, passes: passes, scoutWeight: scoutWeight))
        bar.report(start)
        let parts = try await decodeRanges(
            ranges, counts: counts, kept: kept, origin: scout.originalStartTime, url: url,
            processor: processor, source: focusSource, runsMirror: sources.runsMirror, clock: clock,
            progress: { bar.report(start + (1 - start) * $0) })
        if let stageTiming, let clock { reportStageOne(stageTiming, clock: clock, opening: opening) }

        // 5. Merge. The pass is scored on the focus frames only (both passes ran only there), but the margin is a
        // fraction of the CLIP's frames (`PassChooser.margin`), so it is converted to focus frames: outside the
        // focus only plain ran and the passes count as equal there, so a focus lead x is a clip lead x * F / N.
        let margin = PassChooser.margin * Double(max(kept.count, 1)) / Double(max(total, 1))
        let focusPlain = Self.joined(parts.plain, like: scout)
        let focusMirrored = sources.runsMirror ? Self.joined(parts.mirrored, like: scout) : nil
        let merged = ScoutMerge.merge(
            scout: scout, ranges: ranges, focusPlain: focusPlain, focusMirrored: focusMirrored,
            margin: max(PassChooser.margin, margin))
        let decision = merged.decision.map { d in
            Self.renumberingChosenLifter(
                d, focusSubset: ScoutMerge.focusSubset(of: d.chosen == .mirrored ? focusMirrored ?? focusPlain : focusPlain,
                                                       ranges: ranges),
                merged: merged)
        }
        succeeded = true
        return (merged.set, decision)
    }

    /// `decision` with the chosen pass's `lifter` renumbered from the focus frames' tracks (what the decision linked)
    /// to the merged set's tracks (what everything downstream links), so it names a track of the returned set, as
    /// on today's path. The match is the merged track holding the most of the lifter's detections on the focus
    /// frames (merged index `focusIndices[k]` is focus frame k; ties to the lower id); nil when none does. The other
    /// pass's `lifter` keeps its focus-frame id (that pass's tracks are not in the returned set, as today).
    private static func renumberingChosenLifter(
        _ decision: PassDecision, focusSubset: CandidateSet, merged: ScoutMergeResult
    ) -> PassDecision {
        let chosenLifter = decision.chosen == .mirrored ? decision.mirrored.lifter : decision.plain.lifter
        guard let id = chosenLifter,
              let lifter = SubjectTracking.link(focusSubset).first(where: { $0.id == id }) else { return decision }
        var owners: [Int: [(PersonDetection, TrackID)]] = [:]  // merged frame -> its detections with their track
        for track in SubjectTracking.link(merged.set) {
            for (frame, detection) in track.detections { owners[frame, default: []].append((detection, track.id)) }
        }
        var votes: [TrackID: Int] = [:]
        for (k, detection) in lifter.detections where merged.focusIndices.indices.contains(k) {
            if let owner = owners[merged.focusIndices[k]]?.first(where: { $0.0 == detection })?.1 { votes[owner, default: 0] += 1 }
        }
        let renumbered = votes.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
        var out = decision
        if decision.chosen == .mirrored { out.mirrored.lifter = renumbered } else { out.plain.lifter = renumbered }
        return out
    }

    /// Decodes `ranges` at full rate in order (ranges with no kept frame are skipped), each with the frame-rate cap
    /// seeded from `kept` so its frames are exactly the whole-clip decode's frames there. `progress` gets 0...1 over
    /// the ranges' kept frames. Returns each pass's per-range sets (mirrored empty when it did not run).
    private static func decodeRanges(
        _ ranges: [ClosedRange<TimeInterval>], counts: [Int], kept: [TimeInterval], origin: TimeInterval,
        url: URL, processor: VideoProcessor, source: @escaping PassSource, runsMirror: Bool, clock: StageClock?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (plain: [CandidateSet], mirrored: [CandidateSet]) {
        let total = Double(max(counts.reduce(0, +), 1))
        var plainParts: [CandidateSet] = []
        var mirroredParts: [CandidateSet] = []
        var done = 0
        for (range, count) in zip(ranges, counts) where count > 0 {
            // The cap's state at the range in a whole-clip decode: its last kept frame before the range.
            let seed = Self.last(in: kept, before: range.lowerBound - VideoProcessor.rangeTolerance)
            let before = Double(done), share = Double(count)
            let store = CandidateAccumulator()
            let part = try await processor.decode(
                url: url, plan: .init(range: range, timeOrigin: origin, capSeed: seed),
                progress: { progress((before + $0 * share) / total) },
                handler: frameHandler(source, into: store, clock: clock))
            try Task.checkCancellation()
            let sets = candidateSets(part.result, store, runsMirror: runsMirror)
            plainParts.append(sets.plain)
            if let m = sets.mirrored { mirroredParts.append(m) }
            done += count
        }
        return (plainParts, mirroredParts)
    }

    /// `source`, except on a frame whose time is in `known` (ascending times): its plain people are taken from
    /// `known`, and only `mirroredOnly` runs (no Vision call at all when it is nil). Times match exactly (both
    /// decodes compute PTS - origin the same way); `rangeTolerance` only absorbs float noise.
    private static func reusing(
        _ known: CandidateSet, source: @escaping PassSource, mirroredOnly: CandidateSource?
    ) -> PassSource {
        let times = known.times
        let people = known.candidates.map { $0.map(\.joints) }
        return { frame in
            var lo = 0, hi = times.count  // first index with times[i] >= frame.time - tolerance
            let t = frame.time
            while lo < hi {
                let mid = (lo + hi) / 2
                if times[mid] < t - VideoProcessor.rangeTolerance { lo = mid + 1 } else { hi = mid }
            }
            guard lo < times.count, lo < people.count, abs(times[lo] - t) <= VideoProcessor.rangeTolerance else {
                return try await source(frame)
            }
            guard let mirroredOnly else { return (people[lo], nil) }
            try Task.checkCancellation()
            return (people[lo], try await mirroredOnly(frame))
        }
    }

    /// Range parts (ascending, disjoint) concatenated into one set with `like`'s aspect and origin.
    private static func joined(_ parts: [CandidateSet], like scout: CandidateSet) -> CandidateSet {
        CandidateSet(
            times: parts.flatMap(\.times), candidates: parts.flatMap(\.candidates),
            imageAspectRatio: scout.imageAspectRatio, originalStartTime: scout.originalStartTime)
    }

    /// How many of ascending `times` lie in `range` (closed, as `ScoutMerge` tests ranges).
    private static func count(in times: [TimeInterval], _ range: ClosedRange<TimeInterval>) -> Int {
        func firstIndex(_ pred: (TimeInterval) -> Bool) -> Int {  // first index where pred holds (pred monotonic)
            var lo = 0, hi = times.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pred(times[mid]) { hi = mid } else { lo = mid + 1 }
            }
            return lo
        }
        return firstIndex { $0 > range.upperBound } - firstIndex { $0 >= range.lowerBound }
    }

    /// The largest element of ascending `times` that is < `bound`, nil when none.
    private static func last(in times: [TimeInterval], before bound: TimeInterval) -> TimeInterval? {
        var lo = 0, hi = times.count  // first index with times[i] >= bound
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] < bound { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? times[lo - 1] : nil
    }

    /// The frame handler of one decode stage: runs `source`, stores the people under the frame's index, returns no
    /// keypoints. Times the source call when `clock` is given.
    private static func frameHandler(
        _ source: @escaping PassSource, into store: CandidateAccumulator, clock: StageClock?
    ) -> VideoProcessor.FrameHandler {
        { frame in
            guard let clock else {
                store.store(try await source(frame), at: frame.index)
                return [:]
            }
            clock.markFirstFrame()
            let visionStart = ContinuousClock.now
            let people = try await source(frame)
            clock.addVision(visionStart.duration(to: .now))
            store.store(people, at: frame.index)
            return [:]
        }
    }

    /// One decode stage's candidate sets (`mirrored` nil when that pass did not run).
    private static func candidateSets(
        _ processed: VideoProcessingResult, _ store: CandidateAccumulator, runsMirror: Bool
    ) -> (plain: CandidateSet, mirrored: CandidateSet?) {
        let (plainByFrame, mirroredByFrame) = store.snapshot()
        let count = processed.poseFrames.count
        let times = processed.poseFrames.map(\.time)
        func set(_ byFrame: [Int: [[SquatCore.Joint: Keypoint]]]) -> CandidateSet {
            CandidateSet(
                times: times,
                candidates: (0..<count).map { (byFrame[$0] ?? []).map(PersonDetection.init) },
                imageAspectRatio: processed.imageAspectRatio,
                originalStartTime: processed.originalStartTime)
        }
        return (set(plainByFrame), runsMirror ? set(mirroredByFrame) : nil)
    }

    /// Reports `open`, `decodeConvert` and `vision` for stage 1 (all decode stages of the run).
    private static func reportStageOne(
        _ stageTiming: StageTimingHandler, clock: StageClock, opening: ContinuousClock.Instant
    ) {
        let wall = seconds(since: opening)
        let (firstFrame, vision, outside) = clock.snapshot()
        // No frame at all: the whole stage was setup.
        let open = firstFrame.map { seconds(from: opening, to: $0) } ?? wall
        stageTiming(.open, open)
        stageTiming(.decodeConvert, max(0, wall - open - vision - outside))
        stageTiming(.vision, vision)
    }

    /// How a scouted run's single progress bar is split (P2b). Weights count the frames Vision sees, a frame of
    /// both passes counting twice. The scout is shown first, over `[0, scoutWeight]`, where `scoutWeight` assumes
    /// (before the scout knows anything) that the focus covers `assumedFocusShare` of the clip. Once the plan is
    /// known the full-rate stage starts at `focusStart`: the larger of `scoutWeight` and the scout's actual frame
    /// share (a step forward when the focus is small, never back), and fills the rest in proportion to its frames.
    enum ScoutProgress {
        static let assumedFocusShare = 0.25

        static func scoutWeight(stride: Int, passes: Int) -> Double {
            let scout = 1 / Double(max(1, stride))
            return scout / (scout + assumedFocusShare * Double(max(1, passes)))
        }

        /// Where the bridge decode (plain, `bridgeFrames` frames) ends on the bar: its share of the work after the
        /// scout, with the focus still assumed at `assumedFocusShare` of the clip's frames.
        static func bridgeEnd(bridgeFrames: Int, clipFrames: Int, passes: Int, scoutWeight: Double) -> Double {
            let b = Double(bridgeFrames), f = assumedFocusShare * Double(clipFrames * max(1, passes))
            return b > 0 ? scoutWeight + (1 - scoutWeight) * b / (b + f) : scoutWeight
        }

        static func focusStart(scoutFrames: Int, focusFrames: Int, passes: Int, scoutWeight: Double) -> Double {
            let s = Double(scoutFrames), f = Double(focusFrames * max(1, passes))
            return max(scoutWeight, s + f > 0 ? s / (s + f) : 1)
        }
    }

    /// Per-run timing state for `detectCandidates` (the handler is `@Sendable`; frames arrive one at a time).
    /// A scouted run shares one clock over both stages: the first frame is the scout's, Vision sums both.
    private final class StageClock: Sendable {
        private struct State {
            var firstFrame: ContinuousClock.Instant?
            var vision: Duration = .zero
            var outside: Duration = .zero
        }
        private let state = Mutex(State())
        func markFirstFrame() { state.withLock { if $0.firstFrame == nil { $0.firstFrame = .now } } }
        func addVision(_ d: Duration) { state.withLock { $0.vision += d } }
        /// Time inside the stage-1 wall time that is neither decode nor Vision (the scout plan).
        func addOutside(_ d: Duration) { state.withLock { $0.outside += d } }
        func snapshot() -> (ContinuousClock.Instant?, TimeInterval, TimeInterval) {
            state.withLock { ($0.firstFrame, PosePipeline.seconds($0.vision), PosePipeline.seconds($0.outside)) }
        }
    }

    /// One progress stream over the scout and focus stages: values are clamped to 0...0.999, only increases are
    /// sent, and `finish()` sends the single 1.0 and finishes the stream (idempotent).
    private final class StagedProgress: Sendable {
        private struct State { var last = 0.0; var finished = false }
        private let continuation: AsyncStream<Double>.Continuation?
        private let state = Mutex(State())
        init(_ continuation: AsyncStream<Double>.Continuation?) { self.continuation = continuation }

        func report(_ value: Double) {
            guard let continuation else { return }
            let v = min(max(value.isNaN ? 0 : value, 0), 0.999)
            let send = state.withLock { s -> Bool in
                guard !s.finished, v > s.last else { return false }
                s.last = v
                return true
            }
            if send { continuation.yield(v) }
        }

        /// Sends 1.0 (when `success`) and finishes the stream; later calls do nothing.
        func finish(success: Bool) {
            guard let continuation else { return }
            let first = state.withLock { s -> Bool in
                defer { s.finished = true }
                return !s.finished
            }
            guard first else { return }
            if success { continuation.yield(1.0) }
            continuation.finish()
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
