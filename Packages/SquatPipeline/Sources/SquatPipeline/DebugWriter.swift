import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import SquatCore
import UniformTypeIdentifiers

/// Writes a frame-by-frame debug bundle for one analyzed clip:
/// `frames.csv` (every frame), `summary.txt`, `keyframe_*.png` (ONLY `AnalysisTrace.keyFrames()`,
/// annotated) and `index.html`. The bundle contains images of people: keep it out of git
/// (`Fixtures/debug/` is gitignored).
///
/// Key-frame images come from a second streaming pass over the video through `VideoProcessor`
/// (same orientation/downscale path as analysis); only the wanted frames are rendered, the pass stops
/// after the last one, and no frames are retained.
public enum DebugWriter {
    public struct Output: Sendable, Equatable {
        public var directory: URL
        public var csv: URL
        public var summary: URL
        public var index: URL
        /// Key-frame PNGs actually written, in time order.
        public var keyFramePNGs: [URL]
        /// Sample PNGs actually written, in time order.
        public var samplePNGs: [URL]
        /// Key frames then samples (compatibility).
        public var pngs: [URL] { keyFramePNGs + samplePNGs }
        public var keyFrames: [KeyFrame]
    }

    /// Writes everything under `outputDirectory` (created if needed; existing files are overwritten; stale generated keyframe_*.png and sample_*.png files are removed).
    public static func write(
        _ debug: DebugReport, clipName: String, videoURL: URL, outputDirectory: URL,
        sampleCount: Int = 0, processor: VideoProcessor = VideoProcessor()
    ) async throws -> Output {
        let fm = FileManager.default
        try prepareDirectory(outputDirectory)

        let csvURL = outputDirectory.appendingPathComponent("frames.csv")
        let summaryURL = outputDirectory.appendingPathComponent("summary.txt")
        let indexURL = outputDirectory.appendingPathComponent("index.html")
        try csv(debug).write(to: csvURL, atomically: true, encoding: .utf8)

        let keyFrames = debug.trace.keyFrames()
        let items = keyFrames.enumerated().map { annotation(for: $1, number: $0, debug: debug) }
        try summary(debug, clipName: clipName, keyFrames: keyFrames).write(to: summaryURL, atomically: true, encoding: .utf8)

        let sampleItems = DebugSampling.indices(frameCount: debug.trace.frames.count, samples: sampleCount)
            .enumerated().map { sampleItem(frameIndex: $1, number: $0, debug: debug) }

        var written: [Item] = []
        var writtenSamples: [SampleItem] = []
        if !items.isEmpty || !sampleItems.isEmpty {
            try await renderFrames(items, sampleItems, videoURL: videoURL, directory: outputDirectory, processor: processor)
            written = items.filter { fm.fileExists(atPath: outputDirectory.appendingPathComponent($0.fileName).path) }
            writtenSamples = sampleItems.filter { fm.fileExists(atPath: outputDirectory.appendingPathComponent($0.fileName).path) }
        }
        try indexHTML(clipName: clipName, items: written, samples: writtenSamples, showSamples: sampleCount > 0, debug: debug)
            .write(to: indexURL, atomically: true, encoding: .utf8)
        return Output(
            directory: outputDirectory, csv: csvURL, summary: summaryURL, index: indexURL,
            keyFramePNGs: written.map { outputDirectory.appendingPathComponent($0.fileName) },
            samplePNGs: writtenSamples.map { outputDirectory.appendingPathComponent($0.fileName) },
            keyFrames: keyFrames)
    }

    /// Note written to summary.txt and printed by `squat-cli --replay --debug`: a replayed `.squatdiag` has no video.
    public static let imagesSkippedNote = "PNGs skipped: replay of a diagnostics file has no video"

    /// Replay mode (`squat-cli --replay --debug`): there is no video to grab frames from, so this writes
    /// frames.csv, summary.txt (the normal summary plus `imagesSkippedNote` as its own last line) and
    /// index.html (no figures) under `outputDirectory`, and NO png files. Stale generated PNGs are still
    /// removed so the folder matches this run. `Output.keyFramePNGs`/`samplePNGs` are empty; `keyFrames`
    /// lists the frames that would have been rendered.
    public static func writeWithoutImages(_ debug: DebugReport, clipName: String, outputDirectory: URL) throws -> Output {
        try prepareDirectory(outputDirectory)
        let csvURL = outputDirectory.appendingPathComponent("frames.csv")
        let summaryURL = outputDirectory.appendingPathComponent("summary.txt")
        let indexURL = outputDirectory.appendingPathComponent("index.html")
        try csv(debug).write(to: csvURL, atomically: true, encoding: .utf8)
        let keyFrames = debug.trace.keyFrames()
        try (summary(debug, clipName: clipName, keyFrames: keyFrames) + imagesSkippedNote + "\n")
            .write(to: summaryURL, atomically: true, encoding: .utf8)
        try indexHTML(clipName: clipName, items: [], debug: debug).write(to: indexURL, atomically: true, encoding: .utf8)
        return Output(directory: outputDirectory, csv: csvURL, summary: summaryURL, index: indexURL,
                      keyFramePNGs: [], samplePNGs: [], keyFrames: keyFrames)
    }

    /// Creates `directory` if needed and removes stale generated keyframe_*.png / sample_*.png files.
    /// Only plain regular files with generated names are deleted: symlinks (removing the link would be
    /// fine, but we leave it) and directories are skipped, and nothing is ever recursed into.
    private static func prepareDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        for old in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        where isGeneratedKeyFrameName(old.lastPathComponent) || isGeneratedSampleName(old.lastPathComponent) {
            guard let v = try? old.resourceValues(forKeys: keys),
                  v.isSymbolicLink != true, v.isDirectory != true, v.isRegularFile == true else { continue }
            try? fm.removeItem(at: old)
        }
    }

    // MARK: - frames.csv

    static func csv(_ debug: DebugReport) -> String {
        func f(_ v: Double?, _ digits: Int = 5) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "" }
        func k(_ p: Keypoint?) -> String { "\(f(p?.x)),\(f(p?.y)),\(f(p?.confidence, 3))" }
        var s = "index,time,hip_x,hip_y,hip_conf,knee_x,knee_y,knee_conf,ankle_x,ankle_y,ankle_conf,"
            + "smooth_hip_y,smooth_knee_y,smooth_ankle_y,depthD,isHole,phase,repIndex,trimmed,chosen_track\n"
        // The highlighted track follows the run's choice (`--track N`), not the automatic one.
        let chosen = highlightedTrack(debug).flatMap { id in debug.selection.tracks.first { $0.id == id } }
        for (i, fr) in debug.trace.frames.enumerated() {
            s += "\(i),\(f(fr.time, 4)),\(k(fr.hip)),\(k(fr.knee)),\(k(fr.ankle)),"
            s += "\(f(fr.smoothedHipY)),\(f(fr.smoothedKneeY)),\(f(fr.smoothedAnkleY)),\(f(fr.depthD)),"
            s += "\(fr.isHole),\(phaseName(fr.phase)),\(fr.repIndex.map(String.init) ?? ""),\(fr.isTrimmed),"
            s += (chosen.flatMap { $0.detections[i] != nil ? String($0.id) : nil } ?? "") + "\n"
        }
        return s
    }

    // MARK: - summary.txt

    /// Per-pass score lines for summary.txt (T5): `pass: <chosen>`, one `pass plain:` / `pass mirrored:` line
    /// (`coverage C, status S, lifter track N|none`; the same person on both sides, T6), then, when a counterpart
    /// was found (`matchedFrames > 0`), `pass match: plain track A <-> mirrored track B (F co-located frames)`,
    /// and `pass decision: <reason> (lead +L, margin M)`.
    /// Empty (no lines) when only the plain pass ran (nil decision). Each line ends with a newline.
    static func passSummary(_ decision: PassDecision?) -> String {
        guard let d = decision else { return "" }
        func score(_ p: PassScore, _ name: String) -> String {
            let lifter = p.lifter.map { "track \($0)" } ?? "none"
            return String(format: "pass %@: coverage %.2f, status %@, lifter %@\n", name as NSString, p.coverage,
                          statusName(p.status) as NSString, lifter as NSString)
        }
        let reason: String = switch d.reason {
        case .mirroredLeads: "mirroredLeads"
        case .withinMargin: "withinMargin"
        case .statusGuard: "statusGuard"
        case .mismatchedFrames: "mismatchedFrames"
        }
        var match = ""
        if d.matchedFrames > 0, let p = d.plain.lifter, let m = d.mirrored.lifter {
            match = "pass match: plain track \(p) <-> mirrored track \(m) (\(d.matchedFrames) co-located frames)\n"
        }
        return "pass: \(d.chosen == .mirrored ? "mirrored" : "plain")\n" + score(d.plain, "plain") + score(d.mirrored, "mirrored")
            + match
            + String(format: "pass decision: %@ (lead %+.2f, margin %.2f)\n", reason as NSString, d.lead, d.margin)
    }

    private static func statusName(_ s: SubjectSelection.Status) -> String {
        switch s {
        case .chosen: "chosen"
        case .ambiguous: "ambiguous"
        case .none: "none"
        }
    }

    /// Suffix for a rep line whose mirrored fail the plain pass did not confirm (`uncertaintyReason ==
    /// .hipMayBeHidden`): starts with two spaces and `[reconciled`; empty for every other rep.
    static func reconciledMarker(_ rep: RepResult) -> String {
        rep.uncertaintyReason == .hipMayBeHidden
            ? "  [reconciled: mirrored fail not confirmed by the plain pass, hipMayBeHidden]" : ""
    }

    static func summary(_ debug: DebugReport, clipName: String, keyFrames: [KeyFrame]) -> String {
        let t = debug.trace, c = debug.configuration, a = debug.report.analysis, d = debug.report.diagnostics
        var s = "clip: \(clipName)\n"
        if case let .track(id) = debug.choice { s += ManualTrackOutput.choiceLine(track: id) + "\n" }
        s += "frames: \(t.frames.count) (\(d.framesWithLegDetected) with whole leg, detection rate \(String(format: "%.0f%%", d.detectionRate * 100)))\n"
        s += analysisWindowsLine(t) + "\n"
        s += passSummary(debug.passDecision)
        s += "aspect ratio (w/h): \(String(format: "%.4f", debug.imageAspectRatio))\n"
        s += "side: \(a.sideUsed.map { $0 == .left ? "left" : "right" } ?? "none")\n"
        // Under a manual choice the `*` column still marks autoChoice, so it is headed `auto` (the manual track
        // is the one drawn "N *" in the PNGs); `.automatic` keeps the historical `chosen`.
        s += selectionSummary(debug.selection, markColumn: { if case .track = debug.choice { "auto" } else { "chosen" } }())
        s += pickerSummary(debug)
        s += String(format: "thighLength: %.5f (aspect-corrected hip-knee, image-height units)\n", t.thighLength)
        s += String(format: "baselineY: %.5f (standing hip y, y-up)\n", t.baselineY)
        s += String(format: "minExcursion: %.5f (= %.2f thigh lengths)\n", t.minExcursion, c.minExcursion)
        s += String(format: "depthBand: %.3f thigh lengths (pass if d >= band, fail if d <= -band, else uncertain)\n", c.depthBand)
        if let m = t.frontViewMedianRatio, let fr = t.frontViewOverFraction {
            s += String(format: "front-view separation: median %.3f thigh lengths (threshold %.2f); %.0f%% of frames over it (warning above %.0f%%)\n",
                        m, c.frontViewRatio, fr * 100, c.frontViewFrameFraction * 100)
        } else {
            s += "front-view separation: n/a (no frame with both shoulders or both hips)\n"
        }
        let holes = t.frames.filter(\.isHole).count
        s += "hole frames: \(holes)\n"
        if a.reps.isEmpty { s += "reps: none detected\n" } else {
            s += "reps: \(a.reps.count)   (#N here = repIndex N-1 in frames.csv)\n"
            for (i, r) in a.reps.enumerated() {
                let angle = r.minHipKneeAnkleAngleDegrees.map { String(format: "%.0f deg", $0) } ?? "n/a"
                s += String(format: "  #%d  %@  angle %@  bottom %.2fs  duration %.2fs  confidence %.2f",
                            i + 1, verdictName(r.verdict) as NSString, angle as NSString, r.bottomTime, r.duration, r.confidence)
                    + reconciledMarker(r) + "\n"
            }
        }
        s += "warnings: " + (a.warnings.isEmpty ? "none" : a.warnings.map(warningName).joined(separator: ", ")) + "\n"
        if keyFrames.isEmpty {
            s += "key frames: none (no reps detected; no PNGs written)\n"
        } else {
            s += "key frames: \(keyFrames.count)\n"
            for k in keyFrames {
                s += String(format: "  frame %d  t=%.3fs  %@\n", k.frameIndex, k.time, reasonName(k.reason) as NSString)
            }
        }
        return s
    }

    /// `analysis windows: A-Bs, C-Ds (trimmed, whole clip X-Ys)` (one entry per set, in trace order), or
    /// `analysis windows: whole clip` when nothing was trimmed. The whole-clip span is the first to the last
    /// trace frame time.
    static func analysisWindowsLine(_ t: AnalysisTrace) -> String {
        guard !t.analysisWindows.isEmpty else { return "analysis windows: whole clip" }
        let list = t.analysisWindows.map { String(format: "%.2f-%.2fs", $0.lowerBound, $0.upperBound) }
            .joined(separator: ", ")
        let clip = String(format: "%.2f-%.2fs", t.frames.first?.time ?? 0, t.frames.last?.time ?? 0)
        return "analysis windows: \(list) (trimmed, whole clip \(clip))"
    }

    static func selectionSummary(_ sel: SubjectSelection, markColumn: String = "chosen") -> String {
        let m = sel.tracks.count
        var s: String
        switch sel.status {
        case .chosen:
            s = "selection: chosen (track \(sel.autoChoice.map(String.init) ?? "?") of \(m) tracks)\n"
        case .ambiguous:
            s = "selection: ambiguous (\(m) tracks, no clear lifter; none chosen automatically)\n"
        case .none:
            s = "selection: none (\(m) tracks, no usable subject)\n"
        }
        if sel.loneEligibleOfMany { s += "selection note: only 1 of \(m) tracks eligible\n" }
        if sel.tracks.isEmpty { return s + "tracks: none\n" }
        s += "tracks:\n  id  frames  validCoverage  squatMotion  score  eligible  \(markColumn)\n"
        for track in sel.tracks.sorted(by: { $0.id < $1.id }) {
            guard let sc = sel.scores[track.id] else {
                s += "  \(track.id)  \(track.detections.count)  n/a  n/a  n/a  n/a  \(track.id == sel.autoChoice ? "*" : "-")\n"
                continue
            }
            s += String(format: "  %d  %d  %.2f  %.3f  %.3f  %@  %@\n", track.id, sc.frames, sc.validCoverage, sc.squatMotion,
                        sc.score, (sc.eligible ? "yes" : "no") as NSString, (track.id == sel.autoChoice ? "*" : "-") as NSString)
        }
        return s
    }

    /// The track drawn/flagged as chosen: `selection.resolve(choice)` (nil for an unknown manual id).
    static func highlightedTrack(_ debug: DebugReport) -> TrackID? {
        debug.selection.resolve(debug.choice)
    }

    /// `pickable:`, `picker frame:`, `picker basis:` and `card frame:` lines, only when the picker would be offered (>= 2 pickable tracks).
    /// Independent of `choice`. The clip length is the kept-frame count (same index space as the track
    /// detections), which `poseFrames` has whenever it was built from the CandidateSet.
    static func pickerSummary(_ debug: DebugReport) -> String {
        let sel = debug.selection
        // One config for both calls, so the picker frame's minSquatMotion gate matches the pickable rule.
        let config = SubjectSelection.Config()
        let pickable = sel.pickableTracks(config: config)
        guard pickable.count >= 2 else { return "" }
        let frameCount = debug.poseFrames.isEmpty ? debug.trace.frames.count : debug.poseFrames.count
        func list(_ ids: [TrackID]) -> String { "[" + ids.map(String.init).joined(separator: ", ") + "]" }
        var s = "pickable: \(list(pickable))\n"
        // `t=1.900` from poseFrames, else the trace, else `?` (shared by the picker and card lines).
        func timeText(_ i: Int) -> String {
            let time: Double? = i >= 0 && i < debug.poseFrames.count ? debug.poseFrames[i].time
                : (i >= 0 && i < debug.trace.frames.count ? debug.trace.frames[i].time : nil)
            return "t=" + (time.map { String(format: "%.3f", $0) } ?? "?")
        }
        if let pf = sel.pickerFrame(for: pickable, clipFrameCount: frameCount, config: config) {
            let missing = pf.missing.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            s += "picker frame: \(pf.frameIndex) (\(timeText(pf.frameIndex))s) "
                + "present \(list(pf.present)) missing {\(missing)}\n"
            s += pickerBasisLine(pf) + "\n"
        }
        // T2: one card line per pickable track, in `pickable` order (same config and clip length as above).
        let cards = sel.cardFrames(for: pickable, clipFrameCount: frameCount, config: config)
        for id in pickable {
            guard let card = cards[id] else { continue }
            s += "card frame: track \(id) frame \(card.frameIndex) (\(timeText(card.frameIndex))s) "
                + cardBasisText(card.basis) + "\n"
        }
        return s
    }

    /// `basis deepest rep (frames 40-80)` or `basis clearest`.
    static func cardBasisText(_ basis: CardFrameBasis) -> String {
        switch basis {
        case let .deepestRep(window):
            return "basis deepest rep (frames \(window.lowerBound)-\(window.upperBound))"
        case .clearest:
            return "basis clearest"
        }
    }

    /// The `picker basis:` summary line for T4.3 (no trailing newline).
    /// `.mostPeople` -> `picker basis: most people present`;
    /// `.strongestRep(track: 1, window: 40...80)` -> `picker basis: strongest rep of track 1 (frames 40-80)`.
    /// Emitted by `pickerSummary` right after the `picker frame:` line.
    static func pickerBasisLine(_ pf: PickerFrame) -> String {
        switch pf.basis {
        case .mostPeople:
            return "picker basis: most people present"
        case let .strongestRep(track, window):
            return "picker basis: strongest rep of track \(track) (frames \(window.lowerBound)-\(window.upperBound))"
        }
    }

    /// One track's raw detection on one frame, with how to draw it.
    struct DrawnTrack: Sendable {
        var id: TrackID
        var chosen: Bool
        var joints: [Joint: Keypoint]
    }

    static func drawnTracks(frameIndex: Int, selection: SubjectSelection, highlighted: TrackID?) -> [DrawnTrack] {
        // Non-chosen first so the chosen skeleton is drawn on top.
        selection.tracks.compactMap { t in
            t.detections[frameIndex].map { DrawnTrack(id: t.id, chosen: t.id == highlighted, joints: $0.joints) }
        }.sorted { ($0.chosen ? 1 : 0, $0.id) < ($1.chosen ? 1 : 0, $1.id) }
    }

    // MARK: - Annotation model

    struct Item: Sendable {
        var keyFrame: KeyFrame
        var fileName: String
        var frame: FrameTrace
        var shoulder: Keypoint?
        var lines: [String]
        var holeLine: String?
        var baselineY: Double
        var kneeLineY: Double?
        var hipLineY: Double?
        var validConfidence: Double
        /// Every subject track detected on this frame (empty selection: the old poseFrames drawing is used).
        var tracks: [DrawnTrack] = []
        var hasSelection = false
        /// Rows for index.html.
        var detail: String
    }

    static func annotation(for k: KeyFrame, number: Int, debug: DebugReport) -> Item {
        let t = debug.trace, c = debug.configuration
        let fr = t.frames[k.frameIndex]
        var shoulder: Keypoint?
        if debug.poseFrames.count == t.frames.count, abs(debug.poseFrames[k.frameIndex].time - fr.time) < 1e-6,
           let side = t.sideUsed {
            shoulder = debug.poseFrames[k.frameIndex].keypoints[side == .left ? .leftShoulder : .rightShoulder]
        }
        let rep = fr.repIndex.flatMap { $0 < debug.report.analysis.reps.count ? debug.report.analysis.reps[$0] : nil }
        let repText = fr.repIndex.map { "rep #\($0 + 1)" } ?? "no rep"
        var lines = [
            String(format: "t=%.3fs  frame %d  [%@]", k.time, k.frameIndex, reasonName(k.reason).uppercased() as NSString),
            "phase: \(phaseName(fr.phase))   \(repText)",
        ]
        if let d = fr.depthD {
            let side = d >= c.depthBand ? "pass side" : (d <= -c.depthBand ? "fail side" : "inside band")
            lines.append(String(format: "d = %+.3f thigh (band +/-%.3f): %@", d, c.depthBand, side as NSString))
        } else {
            lines.append("d = n/a (no smoothed hip/knee)")
        }
        if k.reason == .bottom, let rep, let r = fr.repIndex {
            let angle = rep.minHipKneeAnkleAngleDegrees.map { String(format: "%.0f deg", $0) } ?? "n/a"
            lines.append(String(format: "rep #%d verdict: %@  angle %@  conf %.2f", r + 1, verdictName(rep.verdict).uppercased() as NSString, angle as NSString, rep.confidence))
        }
        let holeLine = fr.isHole ? "HOLE: no usable measurement on this frame" : nil
        let fileName = String(format: "keyframe_%03d_f%04d_%@.png", number + 1, k.frameIndex, reasonName(k.reason))
        let detail = lines.dropFirst().joined(separator: " | ") + (holeLine.map { " | " + $0 } ?? "")
        return Item(
            keyFrame: k, fileName: fileName, frame: fr, shoulder: shoulder, lines: lines, holeLine: holeLine,
            baselineY: t.baselineY,
            // Deliberately NOT `depthLineY`: the debug PNG still draws the line on hole frames (from the
            // smoothed knee if any, else the raw knee) so a hole key frame shows where the line would be.
            kneeLineY: fr.smoothedKneeY.map {
                SquatAnalyzer.kneeReferenceY(smoothedKneeY: $0, thighLength: t.thighLength, configuration: c)
            } ?? fr.knee?.y,
            hipLineY: fr.smoothedHipY ?? fr.hip?.y,
            validConfidence: c.validConfidence,
            tracks: drawnTracks(frameIndex: k.frameIndex, selection: debug.selection, highlighted: highlightedTrack(debug)),
            hasSelection: !debug.selection.tracks.isEmpty, detail: detail)
    }

    // MARK: - Second pass + drawing

    private struct StopPass: Error {}

    private static func renderFrames(
        _ items: [Item], _ samples: [SampleItem], videoURL: URL, directory: URL, processor: VideoProcessor
    ) async throws {
        // A frame may be both a key frame and a sample: it is rendered once per wanted file.
        // Matched by TIME, not index: a scouted long clip's frames (P2b) are a merged subset of the decoded frames
        // (scout frames outside the focus, every frame inside), so analysed frame i is not decoded frame i. The
        // kept-frame choice depends only on timestamps, so every analysed time is a decoded time; for an unscouted
        // clip time and index agree, exactly as before.
        let keyTimes = items.map { (time: $0.frame.time, item: $0) }.sorted { $0.time < $1.time }
        let sampleTimes = samples.map { (time: $0.time, item: $0) }.sorted { $0.time < $1.time }
        let last = max(keyTimes.last?.time ?? 0, sampleTimes.last?.time ?? 0)
        let tolerance = renderTimeTolerance
        do {
            // The handler returns no keypoints (Vision is not re-run); it renders wanted frames and
            // stops the pass after the last one.
            _ = try await processor.process(url: videoURL) { frame in
                for k in Self.matches(keyTimes, at: frame.time, tolerance: tolerance) {
                    try render(k.item, pixelBuffer: frame.pixelBuffer, to: directory.appendingPathComponent(k.item.fileName))
                }
                for s in Self.matches(sampleTimes, at: frame.time, tolerance: tolerance) {
                    try renderSample(s.item, pixelBuffer: frame.pixelBuffer, to: directory.appendingPathComponent(s.item.fileName))
                }
                if frame.time >= last - tolerance { throw StopPass() }
                return [:]
            }
        } catch is StopPass {}
    }

    /// A decoded frame renders an item whose analysed time is within this (seconds); far below a frame interval.
    static let renderTimeTolerance: TimeInterval = 1e-4

    /// The entries of ascending `wanted` whose time is within `tolerance` of `time`.
    private static func matches<T>(
        _ wanted: [(time: TimeInterval, item: T)], at time: TimeInterval, tolerance: TimeInterval
    ) -> ArraySlice<(time: TimeInterval, item: T)> {
        var lo = 0, hi = wanted.count  // first index with wanted[i].time >= time - tolerance
        while lo < hi {
            let mid = (lo + hi) / 2
            if wanted[mid].time < time - tolerance { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < wanted.count, wanted[end].time <= time + tolerance { end += 1 }
        return wanted[lo..<end]
    }

    /// Exact generated sample names: `sample_NNN_fNNNN.png`.
    static func isGeneratedSampleName(_ name: String) -> Bool {
        name.range(of: "^sample_[0-9]{3}_f[0-9]{4,}\\.png\\z", options: .regularExpression) != nil
    }

    struct SampleItem: Sendable {
        var frameIndex: Int
        var fileName: String
        var time: Double
        /// Raw detections for this frame; nil when the frame has no PoseFrame (treated as nobody detected).
        var keypoints: [Joint: Keypoint]?
        var side: Side?
        var validConfidence: Double
        var tracks: [DrawnTrack] = []
        var hasSelection = false
        var jointCount: Int {
            hasSelection ? (tracks.first { $0.chosen } ?? tracks.first)?.joints.count ?? 0 : keypoints?.count ?? 0
        }
    }

    static func sampleItem(frameIndex: Int, number: Int, debug: DebugReport) -> SampleItem {
        let fr = debug.trace.frames[frameIndex]
        var kps: [Joint: Keypoint]?
        if debug.poseFrames.count == debug.trace.frames.count, abs(debug.poseFrames[frameIndex].time - fr.time) < 1e-6 {
            kps = debug.poseFrames[frameIndex].keypoints
        }
        return SampleItem(
            frameIndex: frameIndex, fileName: String(format: "sample_%03d_f%04d.png", number + 1, frameIndex), time: fr.time,
            keypoints: kps, side: debug.trace.sideUsed, validConfidence: debug.configuration.validConfidence,
            tracks: drawnTracks(frameIndex: frameIndex, selection: debug.selection, highlighted: highlightedTrack(debug)),
            hasSelection: !debug.selection.tracks.isEmpty)
    }

    /// True only for names this writer generates: `keyframe_NNN_fNNNN_<reason>.png` (3 digits, 4+ digits,
    /// known reason). Anything else the user put in the folder is left alone.
    static func isGeneratedKeyFrameName(_ name: String) -> Bool {
        let reasons = ["standing", "descentStart", "bottom", "ascentEnd", "hole"].joined(separator: "|")
        return name.range(of: "^keyframe_[0-9]{3}_f[0-9]{4,}_(\(reasons))\\.png\\z", options: .regularExpression) != nil
    }

    /// Draws on a private copy of the frame. A bitmap CGContext already has a bottom-left, y-up
    /// user space (row 0 of memory is the TOP of the image), exactly SquatCore's convention, so keypoints
    /// are drawn at (x * width, y * height) with no flip.
    static func render(_ item: Item, pixelBuffer: CVPixelBuffer, to url: URL) throws {
        try renderImage(pixelBuffer: pixelBuffer, to: url) { ctx, w, h in draw(item, in: ctx, width: w, height: h) }
    }

    static func renderSample(_ sample: SampleItem, pixelBuffer: CVPixelBuffer, to url: URL) throws {
        try renderImage(pixelBuffer: pixelBuffer, to: url) { ctx, w, h in drawSample(sample, in: ctx, width: w, height: h) }
    }

    private static func renderImage(
        pixelBuffer: CVPixelBuffer, to url: URL, draw: (CGContext, Double, Double) -> Void
    ) throws {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
        guard let src = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let dst = ctx.data else { throw CocoaError(.fileWriteUnknown) }
        let srcStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for row in 0..<h { memcpy(dst + row * ctx.bytesPerRow, src + row * srcStride, min(srcStride, ctx.bytesPerRow, w * 4)) }

        draw(ctx, Double(w), Double(h))

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func draw(_ item: Item, in ctx: CGContext, width w: Double, height h: Double) {
        let unit = max(0.6, h / 900)  // line widths/fonts scale with resolution
        func px(_ k: Keypoint) -> CGPoint { CGPoint(x: k.x * w, y: k.y * h) }
        func color(_ conf: Double) -> CGColor {
            conf >= 0.7 ? CGColor(red: 0.1, green: 0.9, blue: 0.2, alpha: 1)
                : (conf >= item.validConfidence ? CGColor(red: 1, green: 0.85, blue: 0, alpha: 1) : CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1))
        }
        func hline(_ y: Double, _ col: CGColor, dashed: Bool, label: String) {
            ctx.saveGState()
            ctx.setStrokeColor(col); ctx.setLineWidth(1.5 * unit)
            if dashed { ctx.setLineDash(phase: 0, lengths: [8 * unit, 6 * unit]) }
            ctx.move(to: CGPoint(x: 0, y: y * h)); ctx.addLine(to: CGPoint(x: w, y: y * h)); ctx.strokePath()
            ctx.restoreGState()
            text(ctx, label, x: w - 4 * unit, y: y * h + 3 * unit, size: 11 * unit, color: col, align: .right, background: false)
        }
        hline(item.baselineY, CGColor(red: 1, green: 1, blue: 1, alpha: 0.9), dashed: true, label: "standing baseline (hip)")
        if let y = item.kneeLineY { hline(y, CGColor(red: 0, green: 0.9, blue: 1, alpha: 1), dashed: false, label: "knee y (depth ref)") }
        if let y = item.hipLineY { hline(y, CGColor(red: 1, green: 0.3, blue: 0.9, alpha: 1), dashed: false, label: "hip y") }

        // Text block, top-left (y-up: top is h).
        var y = h - 6 * unit - 14 * unit
        for line in item.lines {
            text(ctx, line, x: 6 * unit, y: y, size: 14 * unit, color: CGColor(gray: 1, alpha: 1), align: .left, background: true)
            y -= 19 * unit
        }
        if let hole = item.holeLine {
            text(ctx, hole, x: 6 * unit, y: y, size: 14 * unit, color: CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 1), align: .left, background: true)
        }
        // Skeletons last (after the reference lines and text) so joint markers are never covered.
        if item.hasSelection {
            drawTracks(item.tracks, in: ctx, width: w, height: h)
        } else {
            // Skeleton of the used side (raw detections), joints colored by confidence.
            drawChains([[item.shoulder, item.frame.hip, item.frame.knee, item.frame.ankle]], in: ctx, width: w, height: h,
                       validConfidence: item.validConfidence)
        }
    }

    /// Every candidate track in its palette colour (chosen: white, thicker, "id *" label). The id label sits
    /// above the person's highest joint, so it never covers hip/knee/ankle.
    private static func drawTracks(_ tracks: [DrawnTrack], in ctx: CGContext, width w: Double, height h: Double) {
        func px(_ k: Keypoint) -> CGPoint { CGPoint(x: k.x * w, y: k.y * h) }
        let outline = max(1, h / 900), unit = max(0.6, h / 900)
        for t in tracks {
            let col = DebugPalette.color(forTrack: t.id, chosen: t.chosen)
            // Explicit sRGB (CGColor(red:...) is generic RGB and would be converted, shifting the colour).
            let cg = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                             components: [col.r, col.g, col.b, 1]) ?? CGColor(red: col.r, green: col.g, blue: col.b, alpha: 1)
            let width = DebugPalette.lineWidth(chosen: t.chosen, imageHeight: h)
            let radius = max(4, h / 200) * (t.chosen ? 1.4 : 1)
            ctx.setLineCap(.round)
            for side in [Side.left, .right] {
                let chain = SkeletonTopology.chain(side: side).map { t.joints[$0] }
                for (a, b) in zip(chain, chain.dropFirst()) {
                    guard let a, let b else { continue }
                    if t.chosen {  // dark underlay keeps the white line visible on light backgrounds
                        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(width + 2 * outline)
                        ctx.move(to: px(a)); ctx.addLine(to: px(b)); ctx.strokePath()
                    }
                    ctx.setStrokeColor(cg); ctx.setLineWidth(width)
                    ctx.move(to: px(a)); ctx.addLine(to: px(b)); ctx.strokePath()
                }
            }
            for k in t.joints.values {
                let p = px(k)
                let rect = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
                ctx.setFillColor(cg); ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(outline); ctx.strokeEllipse(in: rect)
            }
            if let top = t.joints.values.map(\.y).max() {
                let xs = t.joints.values.map(\.x)
                let cx = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2 * w
                let size = 13 * unit
                let y = min(top * h + radius + 4 * unit, h - size * 1.2)
                text(ctx, t.chosen ? "\(t.id) *" : "\(t.id)", x: cx, y: y, size: size, color: cg, align: .center, background: true)
            }
        }
    }

    private static func confidenceColor(_ conf: Double, valid: Double) -> CGColor {
        conf >= 0.7 ? CGColor(red: 0.1, green: 0.9, blue: 0.2, alpha: 1)
            : (conf >= valid ? CGColor(red: 1, green: 0.85, blue: 0, alpha: 1) : CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1))
    }

    /// Segment width and joint radius scale with image height (about 6 px / 6 px radius at 1280 high), so
    /// thigh lines stay visible on 720x1280 frames.
    private static func drawChains(_ chains: [[Keypoint?]], in ctx: CGContext, width w: Double, height h: Double,
                                   validConfidence: Double) {
        func px(_ k: Keypoint) -> CGPoint { CGPoint(x: k.x * w, y: k.y * h) }
        let segment = max(3, h / 200), radius = max(5, h / 200), outline = max(1, h / 900)
        ctx.setLineWidth(segment)
        ctx.setLineCap(.round)
        for chain in chains {
            for (a, b) in zip(chain, chain.dropFirst()) {
                guard let a, let b else { continue }
                ctx.setStrokeColor(confidenceColor(min(a.confidence, b.confidence), valid: validConfidence))
                ctx.move(to: px(a)); ctx.addLine(to: px(b)); ctx.strokePath()
            }
        }
        for case let k? in chains.flatMap({ $0 }) {
            let p = px(k)
            let rect = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
            ctx.setFillColor(confidenceColor(k.confidence, valid: validConfidence))
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(outline)
            ctx.strokeEllipse(in: rect)
        }
    }

    static func sampleLines(_ s: SampleItem) -> (text: String, detected: Bool) {
        let head = String(format: "t=%.3fs  frame %d", s.time, s.frameIndex)
        if s.jointCount == 0 { return (head + "  no person detected", false) }
        return (head + "  joints: \(s.jointCount)", true)
    }

    private static func drawSample(_ s: SampleItem, in ctx: CGContext, width w: Double, height h: Double) {
        let unit = max(0.6, h / 900)
        // Chosen side if any, otherwise every available joint of both sides.
        var chains: [[Keypoint?]] = []
        if s.hasSelection {
            drawTracks(s.tracks, in: ctx, width: w, height: h)
        } else if let kps = s.keypoints {
            let sides: [Side] = s.side.map { [$0] } ?? [.left, .right]
            for side in sides {
                chains.append(SkeletonTopology.chain(side: side).map { kps[$0] })
            }
            if s.side == nil {
                // Joints outside the four chains (nose, neck) are still drawn as points.
                chains.append([kps[.nose]]); chains.append([kps[.neck]])
            }
        }
        if !s.hasSelection { drawChains(chains, in: ctx, width: w, height: h, validConfidence: s.validConfidence) }
        let (line, detected) = sampleLines(s)
        text(ctx, line, x: 6 * unit, y: h - 6 * unit - 14 * unit, size: 14 * unit,
             color: detected ? CGColor(gray: 1, alpha: 1) : CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 1),
             align: .left, background: true)
    }

    private enum Align { case left, right, center }

    private static func text(_ ctx: CGContext, _ string: String, x: Double, y: Double, size: Double,
                             color: CGColor, align: Align, background: Bool) {
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let originX = align == .left ? x : (align == .center ? x - width / 2 : x - width)
        if background {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
            ctx.fill(CGRect(x: originX - 3, y: y - size * 0.3, width: width + 6, height: size * 1.4))
        }
        ctx.textPosition = CGPoint(x: originX, y: y)
        CTLineDraw(line, ctx)
    }

    // MARK: - index.html

    static func indexHTML(clipName: String, items: [Item], samples: [SampleItem] = [], showSamples: Bool = false, debug: DebugReport) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var h = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(esc(clipName)) debug</title>"
        h += "<style>body{font-family:-apple-system,sans-serif;margin:16px}figure{display:inline-block;margin:0 12px 16px 0;vertical-align:top;max-width:420px}"
        h += "img{width:100%;border:1px solid #888}figcaption{font:12px Menlo,monospace}.hole{color:#d00;font-weight:bold}</style></head><body>"
        h += "<h1>\(esc(clipName))</h1><p><a href=\"summary.txt\">summary.txt</a> &middot; <a href=\"frames.csv\">frames.csv</a> &middot; "
        h += "\(debug.trace.frames.count) frames, \(items.count) key frames</p>"
        if items.isEmpty { h += "<p>No key frames (no reps detected, or no PNGs could be rendered).</p>" }
        for item in items {
            let f = item.frame
            h += "<figure><a href=\"\(item.fileName)\"><img src=\"\(item.fileName)\" loading=\"lazy\"></a><figcaption>"
            h += String(format: "<b>%@</b> t=%.3fs frame %d<br>", esc(reasonName(item.keyFrame.reason)), item.keyFrame.time, item.keyFrame.frameIndex)
            h += esc(item.detail.replacingOccurrences(of: "HOLE: no usable measurement on this frame", with: ""))
            if f.isHole { h += "<br><span class=\"hole\">HOLE (no usable measurement)</span>" }
            h += "</figcaption></figure>\n"
        }
        if showSamples {
            h += "<h2>Samples</h2>"
            if samples.isEmpty { h += "<p>No sample frames could be rendered.</p>" }
            for s in samples.sorted(by: { $0.frameIndex < $1.frameIndex }) {
                h += "<figure><a href=\"\(s.fileName)\"><img src=\"\(s.fileName)\" loading=\"lazy\"></a><figcaption>"
                h += esc(sampleLines(s).text) + "</figcaption></figure>\n"
            }
        }
        return h + "</body></html>\n"
    }

    // MARK: - Names

    static func phaseName(_ p: FrameTrace.Phase) -> String {
        switch p { case .standing: "standing"; case .descent: "descent"; case .bottom: "bottom"; case .ascent: "ascent" }
    }

    static func reasonName(_ r: KeyFrameReason) -> String {
        switch r {
        case .standing: "standing"
        case .descentStart: "descentStart"
        case .bottom: "bottom"
        case .ascentEnd: "ascentEnd"
        case .hole: "hole"
        }
    }

    static func verdictName(_ v: DepthVerdict) -> String {
        switch v { case .pass: "pass"; case .fail: "fail"; case .uncertain: "uncertain" }
    }

    static func warningName(_ w: AnalysisWarning) -> String {
        switch w {
        case .frontViewSuspected: "frontViewSuspected"
        case .insufficientData: "insufficientData"
        case .lowOverallConfidence: "lowOverallConfidence"
        }
    }
}
