import CoreGraphics
import Foundation
import ImageIO
import SquatCore
import Testing
@testable import SquatPipeline

/// Milestone 5, task P3: `squat-cli --track N` and the picker-frame lines in `--debug` summary.txt.
///
/// CONTRACT
///  CLI arguments
///   * `--track N` (N an integer, `Int(N)` parses) analyzes track N of ONE video: one decode
///     (`PosePipeline.detectCandidates`), `SubjectSelection.select` once, then
///     `PosePipeline.report(from:selection:choice: .track(N), analyzer:)` (or, with `--debug`,
///     `PosePipeline.debugReport(from:selection:choice:analyzer:)`).
///   * Combines with `--json`, with `--debug` and with `--debug --sample K` (`--debug --json` stays rejected,
///     as today).
///   * Usage error (exit 2, message mentions `--track`, never "unknown option") when: the value is missing,
///     the value is not an integer, the path is a directory of clips, or `--fixtures` is given (track ids
///     are per-clip). The directory check happens before any video work.
///   * Unknown id (not in `selection.tracks`): exit 1, stderr has
///     `ManualTrackOutput.unknownTrackMessage(N, in: selection)` =
///     `unknown track N; known track ids: 0, 2, 3` (ascending; `none` with no tracks); NO reps on stdout
///     (no `Reps:` line, no `"reps"` key).
///  Output with `--track N`
///   * Text: one extra line `choice: track N (manual)` (`ManualTrackOutput.choiceLine(track:)`) directly after
///     the `Video: <name>` line; everything else is the normal output for that track.
///   * `--json`: one extra top-level key `"choice"`, encoded by `ManualTrackOutput.JSONChoice` as
///     `{"track": N}` (`.automatic` encodes as `"automatic"`, but the CLI emits the key ONLY with `--track`).
///   * `--debug`: stdout also has the choice line; frames.csv `chosen_track` and the thick white PNG
///     skeleton follow `selection.resolve(debug.choice)` (not `autoChoice`); summary.txt has the choice line.
///  Output WITHOUT `--track`: CLI text and JSON byte-identical to before P3 (baseline captured in the
///  session scratchpad, `p3-baseline/`); in particular no `choice` line or key.
///  summary.txt (with or without `--track`), only when `pickableTracks()` has >= 2 ids, after the tracks
///  table and before `thighLength:`:
///      pickable: [2, 0, 3]                                       (pickableTracks order, left to right)
///      picker frame: 123 (t=4.100s) present [2, 0] missing {3: 456}
///  `picker frame` = `selection.pickerFrame(for: pickable, clipFrameCount: <kept frames>)`; t is that frame's
///  time `%.3f`; `present` in PickerFrame order; `missing` sorted by id, `{}` when empty.
///  DEVIATION from the brief's example (`... pickable [2, 0] missing ...`): the bracket after the frame is
///  named `present` because it lists the PickerFrame's present tracks; the full list is the `pickable:` line.
/// FAILING FIRST: `ManualTrackOutput`, `PosePipeline.debugReport(from:selection:choice:analyzer:)` and the
/// CLI flag are stubs / missing.

// MARK: - Shared helpers

private func stable(_ r: PipelineReport) -> PipelineReport {
    var c = r
    c.diagnostics.processingTime = 0
    return c
}

/// Builds a DebugReport for `choice` WITHOUT the P3 pipeline API (so writer tests do not depend on it).
private func handMadeDebug(_ set: CandidateSet, _ sel: SubjectSelection, _ choice: SubjectChoice,
                           analyzer: SquatAnalyzer = SquatAnalyzer()) -> DebugReport {
    let frames = sel.poseFrames(for: choice, in: set)
    let (analysis, trace) = analyzer.analyzeWithTrace(frames: frames, imageAspectRatio: set.imageAspectRatio)
    return DebugReport(
        report: PipelineReport(analysis: analysis, diagnostics: PipelineDiagnostics(
            frameCount: frames.count, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0, processingTime: 0)),
        trace: trace, poseFrames: frames, imageAspectRatio: set.imageAspectRatio,
        configuration: analyzer.configuration, selection: sel, choice: choice)
}

// MARK: - ManualTrackOutput (pure)

@Suite("ManualTrackOutput")
struct ManualTrackOutputTests {
    private func selection(ids: [TrackID]) -> SubjectSelection {
        SubjectSelection(tracks: ids.map { SubjectTrack(id: $0, detections: [:], boxes: [:]) }, scores: [:],
                         autoChoice: nil, status: .ambiguous, imageAspectRatio: 1)
    }

    @Test func choiceLine() {
        #expect(ManualTrackOutput.choiceLine(track: 3) == "choice: track 3 (manual)")
        #expect(ManualTrackOutput.choiceLine(track: 0) == "choice: track 0 (manual)")
        #expect(ManualTrackOutput.choiceLine(track: 12) == "choice: track 12 (manual)")
    }

    @Test func knownIDHasNoMessage() {
        let sel = selection(ids: [2, 0, 3])
        for id in [0, 2, 3] { #expect(ManualTrackOutput.unknownTrackMessage(id, in: sel) == nil, "id \(id)") }
    }

    @Test func unknownIDListsKnownIDsAscendingAndUnique() {
        #expect(ManualTrackOutput.unknownTrackMessage(7, in: selection(ids: [2, 0, 3]))
                == "unknown track 7; known track ids: 0, 2, 3")
        #expect(ManualTrackOutput.unknownTrackMessage(-1, in: selection(ids: [1, 1, 0]))
                == "unknown track -1; known track ids: 0, 1")
    }

    @Test func unknownIDWithNoTracksSaysNone() {
        #expect(ManualTrackOutput.unknownTrackMessage(0, in: .empty) == "unknown track 0; known track ids: none")
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return String(decoding: try e.encode(value), as: UTF8.self)
    }

    @Test func jsonChoiceShapes() throws {
        #expect(try encoded(ManualTrackOutput.JSONChoice.track(3)) == #"{"track":3}"#)
        #expect(try encoded(ManualTrackOutput.JSONChoice.track(0)) == #"{"track":0}"#)
        #expect(try encoded(ManualTrackOutput.JSONChoice.automatic) == #""automatic""#)
        struct Wrapper: Encodable { var choice: ManualTrackOutput.JSONChoice }
        #expect(try encoded(Wrapper(choice: .track(2))) == #"{"choice":{"track":2}}"#)
    }
}

// MARK: - PosePipeline.debugReport(from:selection:choice:analyzer:)

@Suite("debugReport(from:selection:choice:analyzer:)", .serialized)
struct DebugReportFromSelectionTests {
    private let analyzer = SquatAnalyzer()

    private func scene() throws -> (set: CandidateSet, sel: SubjectSelection, lifter: TrackID, bystander: TrackID) {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(hipKneeConfidence: nil)], frameCount: 330,
                                   fps: 30, aspect: 320.0 / 180.0)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.status == .chosen && sel.tracks.count == 2, "scene: \(sel.status), \(sel.tracks.count) tracks")
        let lifter = try #require(sel.autoChoice)
        let bystander = try #require(sel.tracks.map(\.id).first { $0 != lifter })
        return (set, sel, lifter, bystander)
    }

    @Test func manualTrackAnalyzesThatTrackAndKeepsTheSelection() throws {
        let (set, sel, _, bystander) = try scene()
        let d = PosePipeline.debugReport(from: set, selection: sel, choice: .track(bystander), analyzer: analyzer)
        #expect(d.choice == .track(bystander))
        #expect(d.selection == sel, "the selection (and its autoChoice/status) is passed through unchanged")
        #expect(d.poseFrames == sel.poseFrames(for: .track(bystander), in: set))
        #expect(d.imageAspectRatio == set.imageAspectRatio)
        #expect(d.configuration == analyzer.configuration)
        let (analysis, trace) = analyzer.analyzeWithTrace(frames: d.poseFrames, imageAspectRatio: set.imageAspectRatio)
        #expect(d.trace == trace)
        #expect(d.report.analysis == analysis)
        #expect(stable(d.report) == stable(PosePipeline.report(from: set, selection: sel, choice: .track(bystander), analyzer: analyzer)),
                "same report as the non-debug path")
        #expect(d.report.diagnostics.frameCount == set.times.count)
    }

    @Test func automaticFollowsThePassedAutoChoice() throws {
        let (set, sel, lifter, _) = try scene()
        let d = PosePipeline.debugReport(from: set, selection: sel, choice: .automatic, analyzer: analyzer)
        #expect(d.choice == .automatic)
        #expect(d.poseFrames == sel.poseFrames(for: .track(lifter), in: set))
        #expect(d.report.analysis == PosePipeline.reportWithSelection(from: set, choice: .automatic, analyzer: analyzer).report.analysis)
        #expect(!d.report.analysis.reps.isEmpty, "the lifter squats")
    }

    @Test func neverRelinksOrRescores() throws {
        let (set, sel, _, bystander) = try scene()
        var edited = sel
        edited.autoChoice = bystander  // a selection select(from:) would never produce
        let d = PosePipeline.debugReport(from: set, selection: edited, choice: .automatic, analyzer: analyzer)
        #expect(d.selection == edited)
        #expect(d.poseFrames == sel.poseFrames(for: .track(bystander), in: set))
    }

    @Test func unknownTrackGivesEmptyFramesAndNoReps() throws {
        let (set, sel, _, _) = try scene()
        let d = PosePipeline.debugReport(from: set, selection: sel, choice: .track(99), analyzer: analyzer)
        #expect(d.choice == .track(99))
        #expect(d.poseFrames.count == set.times.count && d.poseFrames.allSatisfy { $0.keypoints.isEmpty })
        #expect(d.report.analysis.reps.isEmpty)
        #expect(d.report.analysis.warnings.contains(.insufficientData))
    }
}

// MARK: - DebugWriter: csv / summary (pure, no video)

@Suite("DebugWriter manual choice and picker frame")
struct DebugWriterManualChoiceTests {
    private let fps = 30.0
    private let aspect = 320.0 / 180.0

    private func crowd(_ people: [SyntheticCrowd.Person], frames: Int = 330) -> SyntheticCrowd {
        SyntheticCrowd(people: people, frameCount: frames, fps: fps, aspect: aspect)
    }

    private func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }

    private func summary(_ d: DebugReport) -> [String] {
        lines(DebugWriter.summary(d, clipName: "clip", keyFrames: d.trace.keyFrames()))
    }

    private func csvLastColumn(_ d: DebugReport) -> [String] {
        DebugWriter.csv(d).split(separator: "\n").dropFirst()
            .map { String($0.split(separator: ",", omittingEmptySubsequences: false).last ?? "") }
    }

    private func list(_ ids: [TrackID]) -> String { "[" + ids.map(String.init).joined(separator: ", ") + "]" }

    private func expectedPickerLines(_ sel: SubjectSelection, _ set: CandidateSet) throws -> (pickable: String, frame: String) {
        let pickable = sel.pickableTracks()
        let pf = try #require(sel.pickerFrame(for: pickable, in: set))
        let missing = pf.missing.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        return ("pickable: \(list(pickable))",
                "picker frame: \(pf.frameIndex) (t=\(String(format: "%.3f", set.times[pf.frameIndex]))s) "
                    + "present \(list(pf.present)) missing {\(missing)}")
    }

    /// Bystander all clip + lifter A (frames 0...150) + lifter B (200...329): 3 pickable, never all in one
    /// frame, so the picker frame has exactly one missing track.
    private func threePersonScene() throws -> (set: CandidateSet, sel: SubjectSelection) {
        var first = SyntheticCrowd.Person.squatter(cx: 0.3, depths: [0.4], hipKneeConfidence: nil)
        first.lastFrame = 150
        var second = SyntheticCrowd.Person.squatter(cx: 0.8, depths: [0.4, 0.4], holdBefore: 7.0, hipKneeConfidence: nil)
        second.firstFrame = 200
        let set = crowd([.bystander(), first, second]).candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.pickableTracks().count == 3, "scene: pickable \(sel.pickableTracks())")
        let pf = try #require(sel.pickerFrame(for: sel.pickableTracks(), in: set))
        try #require(pf.missing.count == 1 && pf.present.count == 2, "scene: \(pf)")
        return (set, sel)
    }

    @Test func summaryHasPickableAndPickerFrameLinesWithoutTrack() throws {
        let (set, sel) = try threePersonScene()
        let s = summary(handMadeDebug(set, sel, .automatic))
        let want = try expectedPickerLines(sel, set)
        #expect(s.filter { $0 == want.pickable }.count == 1, "missing `\(want.pickable)` in\n\(s.joined(separator: "\n"))")
        #expect(s.filter { $0 == want.frame }.count == 1, "missing `\(want.frame)` in\n\(s.joined(separator: "\n"))")
        #expect(s.filter { $0.hasPrefix("pickable:") }.count == 1)
        #expect(s.filter { $0.hasPrefix("picker frame:") }.count == 1)
        #expect(!s.contains { $0.hasPrefix("choice:") }, "no choice line without --track")
    }

    @Test func pickerLinesSitAfterTheTrackTableAndBeforeThighLength() throws {
        let (set, sel) = try threePersonScene()
        let s = summary(handMadeDebug(set, sel, .automatic))
        let table = try #require(s.firstIndex { $0.hasPrefix("tracks:") })
        let pickable = try #require(s.firstIndex { $0.hasPrefix("pickable:") })
        let frame = try #require(s.firstIndex { $0.hasPrefix("picker frame:") })
        let thigh = try #require(s.firstIndex { $0.hasPrefix("thighLength:") })
        #expect(table < pickable && pickable < frame && frame < thigh, "order: \(table) \(pickable) \(frame) \(thigh)")
        // every track row is still before the picker lines
        let rows = s.indices.filter { i in
            let t = s[i].split(separator: " ")
            return t.count == 7 && Int(t[0]) != nil && (t[6] == "*" || t[6] == "-")
        }
        #expect(rows.count == sel.tracks.count && rows.allSatisfy { $0 < pickable })
    }

    @Test func pickerFrameWithNothingMissingPrintsEmptyBraces() throws {
        let set = crowd([.squatter(cx: 0.3, hipKneeConfidence: nil), .squatter(cx: 0.7, hipKneeConfidence: nil)]).candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.pickableTracks().count == 2)
        let want = try expectedPickerLines(sel, set)
        #expect(want.frame.hasSuffix("missing {}"))
        let s = summary(handMadeDebug(set, sel, .automatic))
        #expect(s.contains(want.pickable) && s.contains(want.frame), "\(s.joined(separator: "\n"))")
    }

    @Test func noPickerLinesWithFewerThanTwoPickable() throws {
        // One lifter only.
        let one = crowd([.squatter(hipKneeConfidence: nil)]).candidateSet()
        let sel1 = SubjectSelection.select(from: one)
        try #require(sel1.pickableTracks().isEmpty)
        // Lifter + a brief passer-by (ineligible, no motion): still fewer than 2 pickable.
        var passer = SyntheticCrowd.Person.bystander(cx: 0.9)
        passer.firstFrame = 10
        passer.lastFrame = 14
        let two = crowd([.squatter(hipKneeConfidence: nil), passer]).candidateSet()
        let sel2 = SubjectSelection.select(from: two)
        try #require(sel2.tracks.count == 2 && sel2.pickableTracks().isEmpty, "scene: \(sel2.tracks.count) tracks")
        for (set, sel) in [(one, sel1), (two, sel2)] {
            let s = summary(handMadeDebug(set, sel, .automatic))
            #expect(!s.contains { $0.hasPrefix("pickable:") || $0.hasPrefix("picker frame:") })
        }
        let empty = DebugReport(
            report: PipelineReport(analysis: SquatAnalyzer().analyze(frames: [], imageAspectRatio: 1),
                                   diagnostics: PipelineDiagnostics(frameCount: 0, framesWithLegDetected: 0, detectionRate: 0,
                                                                    originalStartTime: 0, processingTime: 0)),
            trace: SquatAnalyzer().analyzeWithTrace(frames: [], imageAspectRatio: 1).1, poseFrames: [],
            imageAspectRatio: 1, configuration: SquatAnalyzer().configuration)
        #expect(!summary(empty).contains { $0.hasPrefix("pickable:") || $0.hasPrefix("picker frame:") })
    }

    @Test func summaryNamesTheManualChoiceAndKeepsTheAutomaticStatusLine() throws {
        let (set, sel) = try threePersonScene()
        let other = try #require(sel.tracks.map(\.id).sorted().first { $0 != sel.autoChoice })
        let s = summary(handMadeDebug(set, sel, .track(other)))
        #expect(s.filter { $0 == "choice: track \(other) (manual)" }.count == 1, "\(s.joined(separator: "\n"))")
        let status = try #require(s.first { $0.hasPrefix("selection:") })
        let autoStatus = try #require(summary(handMadeDebug(set, sel, .automatic)).first { $0.hasPrefix("selection:") })
        #expect(status == autoStatus, "the selection line still describes the automatic outcome")
        // Picker lines do not depend on the choice.
        let want = try expectedPickerLines(sel, set)
        #expect(s.contains(want.pickable) && s.contains(want.frame))
    }

    /// Reviewer fix (P3): under `.track`, the tracks-table column that marks `autoChoice` is headed `auto`, not
    /// `chosen` (the manual track is the one drawn "N *" in the PNGs). `.automatic` keeps `chosen` (unchanged).
    @Test func trackTableHeaderSaysAutoUnderAManualChoiceAndChosenOtherwise() throws {
        let tokens = ["id", "frames", "validCoverage", "squatMotion", "score", "eligible"]
        func header(_ s: [String]) -> [String]? {
            s.lazy.map { $0.split(separator: " ").map(String.init) }.first { $0.count == 7 && Array($0.prefix(6)) == tokens }
        }
        func rows(_ s: [String]) -> [[String]] {
            s.map { $0.split(separator: " ").map(String.init) }
                .filter { $0.count == 7 && Int($0[0]) != nil && ($0[6] == "*" || $0[6] == "-") }
        }
        let chosenSet = crowd([.bystander(), .squatter(hipKneeConfidence: nil)]).candidateSet()
        let chosenSel = SubjectSelection.select(from: chosenSet)
        try #require(chosenSel.autoChoice != nil)
        let (ambSet, ambSel) = try threePersonScene()
        for (set, sel) in [(chosenSet, chosenSel), (ambSet, ambSel)] {
            let auto = summary(handMadeDebug(set, sel, .automatic))
            #expect(header(auto)?.last == "chosen", "automatic: header unchanged\n\(auto.joined(separator: "\n"))")
            for track in sel.tracks where track.id != sel.autoChoice {
                let s = summary(handMadeDebug(set, sel, .track(track.id)))
                #expect(header(s)?.last == "auto", "--track \(track.id): header must say auto\n\(s.joined(separator: "\n"))")
                #expect(!s.contains { $0.split(separator: " ").map(String.init) == tokens + ["chosen"] })
                // The `*` still marks the automatic choice; rows are otherwise unchanged.
                #expect(rows(s) == rows(auto), "--track \(track.id): rows unchanged")
                #expect(s.first { $0.hasPrefix("selection:") } == auto.first { $0.hasPrefix("selection:") })
            }
        }
    }

    @Test func csvChosenTrackFollowsTheManualChoice() throws {
        let (set, sel) = try threePersonScene()
        for track in sel.tracks where track.id != sel.autoChoice {
            let col = csvLastColumn(handMadeDebug(set, sel, .track(track.id)))
            try #require(col.count == set.times.count)
            for (i, v) in col.enumerated() {
                #expect(v == (track.detections[i] != nil ? String(track.id) : ""), "track \(track.id) frame \(i): '\(v)'")
            }
        }
    }

    @Test func csvChosenTrackIsEmptyForAnUnknownManualID() throws {
        let (set, sel) = try threePersonScene()
        let col = csvLastColumn(handMadeDebug(set, sel, .track(99)))
        #expect(col.count == set.times.count && col.allSatisfy(\.isEmpty))
    }

    @Test func csvAndSummaryWithAutomaticChoiceAreUnchanged() throws {
        // Regression guard: the automatic path still highlights autoChoice.
        let set = crowd([.bystander(), .squatter(hipKneeConfidence: nil)]).candidateSet()
        let sel = SubjectSelection.select(from: set)
        let auto = try #require(sel.autoChoice.flatMap { id in sel.tracks.first { $0.id == id } })
        let col = csvLastColumn(handMadeDebug(set, sel, .automatic))
        for (i, v) in col.enumerated() { #expect(v == (auto.detections[i] != nil ? String(auto.id) : ""), "frame \(i)") }
    }
}

// MARK: - DebugWriter PNGs follow the manual choice (needs a generated video)

@Suite("DebugWriter PNGs follow --track", .avExclusive, .serialized)
struct DebugWriterManualChoicePNGTests {
    private let fps = 30.0
    private let n = 60
    private let aspect = 640.0 / 360.0

    private func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }

    private func person(x: Double, hipY: Double) -> PersonDetection {
        PersonDetection(joints: [
            .leftShoulder: k(x, hipY + 0.25), .leftHip: k(x, hipY), .leftKnee: k(x + 0.04, 0.30), .leftAnkle: k(x, 0.08),
        ])
    }

    private func squatterHipY(_ i: Int) -> Double {
        let phase = min(max((Double(i) / fps - 0.5) / 1.0, 0), 1)
        return 0.55 - 0.27 * sin(phase * .pi)
    }

    /// Track 0: static bystander at x 0.18. Track 1: squatter at x 0.62.
    private func scene(autoChoice: TrackID?, status: SubjectSelection.Status) -> (CandidateSet, SubjectSelection) {
        var by: [Int: PersonDetection] = [:], sq: [Int: PersonDetection] = [:]
        for i in 0..<n { by[i] = person(x: 0.18, hipY: 0.50); sq[i] = person(x: 0.62, hipY: squatterHipY(i)) }
        let sel = SubjectSelection(
            tracks: [SubjectTrack(id: 0, detections: by, boxes: [:]), SubjectTrack(id: 1, detections: sq, boxes: [:])],
            scores: [0: TrackScore(frames: n, validCoverage: 1, squatMotion: 0.02, score: 0.02, eligible: true),
                     1: TrackScore(frames: n, validCoverage: 1, squatMotion: 1.3, score: 1.3, eligible: true)],
            autoChoice: autoChoice, status: status, imageAspectRatio: aspect)
        let set = CandidateSet(times: (0..<n).map { Double($0) / fps }, candidates: (0..<n).map { [by[$0]!, sq[$0]!] },
                               imageAspectRatio: aspect, originalStartTime: 0)
        return (set, sel)
    }

    private struct Pixels {
        var width: Int, height: Int, data: [UInt8]
        init(_ url: URL) throws {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.fileReadCorruptFile) }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            width = img.width; height = img.height
            data = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: img.width * img.height * 4))
        }
        func rgb(x: Double, y: Double) -> DebugColor {
            let col = min(max(Int(x * Double(width)), 0), width - 1)
            let row = min(max(Int((1 - y) * Double(height)), 0), height - 1)
            let o = (row * width + col) * 4
            return DebugColor(r: Double(data[o]) / 255, g: Double(data[o + 1]) / 255, b: Double(data[o + 2]) / 255)
        }
    }

    private func close(_ a: DebugColor, _ b: DebugColor) -> Bool { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) < 0.05 }

    private func frameIndex(of url: URL) -> Int? {
        guard let r = url.lastPathComponent.range(of: "_f[0-9]{4,}", options: .regularExpression) else { return nil }
        return Int(url.lastPathComponent[r].dropFirst(2))
    }

    private func write(_ debug: DebugReport, samples: Int) async throws -> (DebugWriter.Output, URL) {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: n)
        defer { try? FileManager.default.removeItem(at: video) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("debugtrack-\(UUID().uuidString)", isDirectory: true)
        return (try await DebugWriter.write(debug, clipName: "clip", videoURL: video, outputDirectory: dir, sampleCount: samples), dir)
    }

    /// Every track's markers use `DebugPalette.color(forTrack:chosen:)` with chosen == (id == highlighted).
    private func expectHighlight(_ url: URL, sel: SubjectSelection, highlighted: TrackID) throws {
        let px = try Pixels(url)
        let f = try #require(frameIndex(of: url))
        for track in sel.tracks {
            let det = try #require(track.detections[f])
            let want = DebugPalette.color(forTrack: track.id, chosen: track.id == highlighted)
            for joint in [Joint.leftShoulder, .leftHip, .leftKnee, .leftAnkle] {
                let p = try #require(det.joints[joint])
                #expect(close(px.rgb(x: p.x, y: p.y), want),
                        "\(url.lastPathComponent): track \(track.id) \(joint) should be \(track.id == highlighted ? "chosen" : "non-chosen") colour")
            }
        }
    }

    @Test func manualTrackOverridesTheAutoChoiceInSamplePNGs() async throws {
        let (set, sel) = scene(autoChoice: 1, status: .chosen)
        let (out, dir) = try await write(handMadeDebug(set, sel, .track(0)), samples: 4)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #require(out.samplePNGs.count == 4)
        for url in out.samplePNGs { try expectHighlight(url, sel: sel, highlighted: 0) }
    }

    @Test func manualTrackOnAnAmbiguousSceneIsHighlightedInKeyFramesAndSamples() async throws {
        let (set, sel) = scene(autoChoice: nil, status: .ambiguous)
        let debug = handMadeDebug(set, sel, .track(1))
        try #require(!debug.trace.keyFrames().isEmpty, "the squatter must produce key frames")
        let (out, dir) = try await write(debug, samples: 3)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #require(!out.keyFramePNGs.isEmpty && out.samplePNGs.count == 3)
        for url in out.keyFramePNGs + out.samplePNGs { try expectHighlight(url, sel: sel, highlighted: 1) }
        let csv = try String(contentsOf: out.csv, encoding: .utf8).split(separator: "\n").dropFirst()
        #expect(csv.allSatisfy { $0.hasSuffix(",1") }, "chosen_track follows --track on every frame")
    }
}

// MARK: - squat-cli subprocess helpers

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
        // Drain both pipes concurrently so a large stdout cannot block the child.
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

private func tempDirectory(_ prefix: String) throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

// MARK: - squat-cli --track: argument parsing (no video work)

@Suite("squat-cli --track arguments", .avExclusive)
struct CLITrackArgumentTests {
    private func expectUsageError(_ args: [String], _ note: String) throws {
        let r = try CLIBinary.run(args)
        #expect(r.status == 2, "\(note): exit \(r.status), stderr: \(r.stderr)")
        #expect(r.stderr.contains("--track"), "\(note): message must mention --track: \(r.stderr)")
        #expect(!r.stderr.contains("unknown option"), "\(note): --track must be a known option: \(r.stderr)")
    }

    @Test func helpListsTrack() throws {
        let r = try CLIBinary.run(["--help"])
        #expect(r.status == 0)
        #expect(r.stdout.contains("--track"), "usage must document --track")
    }

    @Test func validTrackParsesWithAVideoAndEachCompatibleMode() throws {
        // Parsing succeeds, then the missing file fails with exit 1 (not usage error 2).
        for args in [
            ["--track", "3", "/nonexistent.mov"],
            ["--track", "0", "/nonexistent.mov"],
            ["/nonexistent.mov", "--track", "3"],
            ["--json", "--track", "3", "/nonexistent.mov"],
            ["--debug", "--track", "3", "/nonexistent.mov"],
            ["--debug", "--sample", "2", "--track", "3", "/nonexistent.mov"],
            ["--debug", "--track", "3", "--out", "/nonexistent-dir", "/nonexistent.mov"],
            ["--track", "3", "--", "/nonexistent.mov"],
        ] {
            let r = try CLIBinary.run(args)
            #expect(r.status == 1, "\(args): exit \(r.status), stderr: \(r.stderr)")
        }
    }

    @Test func missingValueIsUsageError() throws {
        try expectUsageError(["--track"], "--track at the end")
        try expectUsageError(["/nonexistent.mov", "--track"], "--track at the end after the path")
    }

    @Test func nonIntegerValueIsUsageError() throws {
        for bad in ["abc", "2.5", "", "1e3", "0x2", " 3", "3a", "--json"] {
            try expectUsageError(["--track", bad, "/nonexistent.mov"], "--track '\(bad)'")
        }
    }

    @Test func directoryOfClipsIsUsageError() throws {
        let dir = try tempDirectory("cli-track-dir")
        defer { try? FileManager.default.removeItem(at: dir) }
        try expectUsageError(["--track", "1", dir.path], "directory")
        try expectUsageError(["--json", "--track", "1", dir.path], "directory with --json")
        // Same directory without --track is NOT a usage error (no videos -> exit 1), so the rejection is --track's.
        #expect(try CLIBinary.run([dir.path]).status == 1)
    }

    @Test func fixturesIsUsageError() throws {
        let dir = try tempDirectory("cli-track-fixtures")
        defer { try? FileManager.default.removeItem(at: dir) }
        try expectUsageError(["--fixtures", "--track", "1"], "--fixtures")
        try expectUsageError(["--fixtures", "--track", "1", dir.path], "--fixtures with a directory")
        try expectUsageError(["--track", "1", "--fixtures", "--strict"], "--fixtures --strict")
    }

    @Test func debugWithJSONStaysRejected() throws {
        #expect(try CLIBinary.run(["--debug", "--json", "--track", "1", "/nonexistent.mov"]).status == 2)
    }
}

// MARK: - squat-cli --track on a generated clip (real Vision; nobody is detected in the test pattern)

@Suite("squat-cli --track unknown id (generated clip)", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct CLITrackUnknownIDGeneratedTests {
    @Test func unknownIDOnAClipWithNobodyExitsOneAndPrintsNoReps() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let text = try CLIBinary.run(["--track", "0", video.path])
        #expect(text.status == 1, "exit \(text.status), stderr: \(text.stderr)")
        #expect(text.stderr.contains("unknown track 0; known track ids: none"), "stderr: \(text.stderr)")
        #expect(!text.stdout.contains("Reps:"), "no reps on stdout: \(text.stdout)")
        #expect(!text.stdout.contains("choice:"))

        let json = try CLIBinary.run(["--json", "--track", "0", video.path])
        #expect(json.status == 1, "exit \(json.status), stderr: \(json.stderr)")
        #expect(json.stderr.contains("unknown track 0; known track ids: none"), "stderr: \(json.stderr)")
        #expect(!json.stdout.contains("\"reps\""), "no reps on stdout: \(json.stdout)")
    }

    @Test func outputWithoutTrackHasNoChoice() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let text = try CLIBinary.run([video.path])
        #expect(text.status == 0, "stderr: \(text.stderr)")
        #expect(text.stdout.contains("Reps: none detected"))
        #expect(!CLIBinary.lines(text.stdout).contains { $0.hasPrefix("choice:") })
        let json = try CLIBinary.run(["--json", video.path])
        #expect(json.status == 0)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any])
        #expect(obj["choice"] == nil, "no choice key without --track")
        #expect(Set(obj.keys) == ["file", "reps", "warnings", "diagnostics", "notice"], "keys: \(obj.keys.sorted())")
    }
}

// MARK: - squat-cli --track end to end on the local multi-person fixtures (skipped without them)

private enum MultiPersonClips {
    static let names = ["IMG_7330", "IMG_7510"]
    static func url(_ name: String) -> URL { FixturePaths.videos.appendingPathComponent("\(name).mov") }
    static var available: Bool { names.allSatisfy { FileManager.default.fileExists(atPath: url($0).path) } }
}

@Suite("squat-cli --track on multi-person fixtures", .avExclusive, .serialized, .timeLimit(.minutes(5)),
       .enabled(if: MultiPersonClips.available, "local-only clips IMG_7330 / IMG_7510 not present"))
struct CLITrackFixtureTests {
    /// Known ids parsed from the unknown-id message (sorted ascending).
    private func knownIDs(_ clip: URL) throws -> [TrackID] {
        let r = try CLIBinary.run(["--track", "999999", clip.path])
        #expect(r.status == 1, "unknown id must exit 1: \(r.stderr)")
        #expect(!r.stdout.contains("Reps:"), "no reps for an unknown id: \(r.stdout)")
        let line = try #require(CLIBinary.lines(r.stderr).first { $0.contains("unknown track 999999; known track ids: ") },
                                "stderr: \(r.stderr)")
        let tail = try #require(line.components(separatedBy: "known track ids: ").last)
        let ids = tail.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        #expect(ids == ids.sorted() && !ids.isEmpty)
        return ids
    }

    /// The automatic choice, from the --debug selection line (`Subject: chosen track N of M tracks`).
    private func autoChoice(_ clip: URL) throws -> TrackID {
        let out = try tempDirectory("cli-track-auto")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = try CLIBinary.run(["--debug", "--out", out.path, clip.path])
        try #require(r.status == 0, "\(r.stderr)")
        let line = try #require(CLIBinary.lines(r.stdout).first { $0.hasPrefix("Subject: chosen track ") }, "\(r.stdout)")
        return try #require(Int(line.dropFirst("Subject: chosen track ".count).prefix { $0.isNumber }))
    }

    private func maskTiming(_ s: String) -> [String] {
        CLIBinary.lines(s).map {
            $0.replacingOccurrences(of: "processed in [0-9.]+s", with: "processed in Xs", options: .regularExpression)
        }
    }

    private func jsonObject(_ s: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any], "\(s)")
    }

    private func withoutTiming(_ o: [String: Any]) -> [String: Any] {
        var c = o
        if var d = c["diagnostics"] as? [String: Any] { d.removeValue(forKey: "processingTime"); c["diagnostics"] = d }
        return c
    }

    @Test(arguments: MultiPersonClips.names)
    func unknownIDListsTheClipsTracks(_ name: String) throws {
        let ids = try knownIDs(MultiPersonClips.url(name))
        #expect(ids.count >= 2, "\(name) is a multi-person clip: \(ids)")
        let json = try CLIBinary.run(["--json", "--track", "999999", MultiPersonClips.url(name).path])
        #expect(json.status == 1)
        #expect(!json.stdout.contains("\"reps\""))
    }

    @Test(arguments: MultiPersonClips.names)
    func trackOfTheAutoChoiceIsTheAutomaticOutputPlusTheChoiceLine(_ name: String) throws {
        let clip = MultiPersonClips.url(name)
        let auto = try autoChoice(clip)
        let plain = try CLIBinary.run([clip.path])
        let manual = try CLIBinary.run(["--track", String(auto), clip.path])
        try #require(plain.status == 0 && manual.status == 0, "\(plain.stderr)\n\(manual.stderr)")
        #expect(!CLIBinary.lines(plain.stdout).contains { $0.hasPrefix("choice:") }, "no choice line without --track")
        let m = maskTiming(manual.stdout)
        let choice = "choice: track \(auto) (manual)"
        #expect(m.filter { $0 == choice }.count == 1, "\(manual.stdout)")
        let video = try #require(m.firstIndex { $0.hasPrefix("Video: ") })
        #expect(m.indices.contains(video + 1) && m[video + 1] == choice, "choice line directly after the Video line")
        #expect(m.filter { $0 != choice } == maskTiming(plain.stdout), "otherwise identical to automatic")

        let plainJSON = try CLIBinary.run(["--json", clip.path])
        let manualJSON = try CLIBinary.run(["--json", "--track", String(auto), clip.path])
        try #require(plainJSON.status == 0 && manualJSON.status == 0)
        let p = try jsonObject(plainJSON.stdout), q = try jsonObject(manualJSON.stdout)
        #expect(p["choice"] == nil, "no choice key without --track")
        #expect((q["choice"] as? [String: Any]).map { NSDictionary(dictionary: $0) } == NSDictionary(dictionary: ["track": auto]),
                "choice must be {\"track\": \(auto)}: \(manualJSON.stdout)")
        var rest = q
        rest.removeValue(forKey: "choice")
        #expect(NSDictionary(dictionary: withoutTiming(rest)) == NSDictionary(dictionary: withoutTiming(p)))
    }

    @Test(arguments: MultiPersonClips.names)
    func anotherTrackIsAnalyzedInstead(_ name: String) throws {
        let clip = MultiPersonClips.url(name)
        let auto = try autoChoice(clip)
        let other = try #require(try knownIDs(clip).first { $0 != auto })
        let p = try jsonObject(try CLIBinary.run(["--json", clip.path]).stdout)
        let r = try CLIBinary.run(["--json", "--track", String(other), clip.path])
        try #require(r.status == 0, "\(r.stderr)")
        let q = try jsonObject(r.stdout)
        #expect((q["choice"] as? [String: Any])?["track"] as? Int == other)
        var rest = q
        rest.removeValue(forKey: "choice")
        #expect(NSDictionary(dictionary: withoutTiming(rest)) != NSDictionary(dictionary: withoutTiming(p)),
                "track \(other) must not produce the automatic (track \(auto)) analysis")
    }

    @Test(arguments: MultiPersonClips.names)
    func debugWithTrackFollowsTheManualChoice(_ name: String) throws {
        let clip = MultiPersonClips.url(name)
        let auto = try autoChoice(clip)
        let other = try #require(try knownIDs(clip).first { $0 != auto })
        let out = try tempDirectory("cli-track-debug")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = try CLIBinary.run(["--debug", "--sample", "2", "--track", String(other), "--out", out.path, clip.path])
        try #require(r.status == 0, "\(r.stderr)")
        #expect(CLIBinary.lines(r.stdout).contains("choice: track \(other) (manual)"), "\(r.stdout)")
        #expect(r.stdout.contains("Wrote 2 sample PNGs."), "\(r.stdout)")
        // Reviewer fix: with --track the stdout subject line is labelled as the AUTOMATIC outcome; the rest of the
        // line is unchanged (`Subject (automatic): chosen track A of M tracks`).
        let out0 = CLIBinary.lines(r.stdout)
        #expect(out0.contains("Subject (automatic): chosen track \(auto) of \(try knownIDs(clip).count) tracks"), "\(r.stdout)")
        #expect(!out0.contains { $0.hasPrefix("Subject:") }, "no unlabelled Subject line with --track: \(r.stdout)")
        let header = CLIBinary.lines(try String(contentsOf: out.appendingPathComponent("summary.txt"), encoding: .utf8))
            .map { $0.split(separator: " ").map(String.init) }
            .first { $0.count == 7 && $0.first == "id" && $0[1] == "frames" }
        #expect(header?.last == "auto", "summary.txt tracks header under --track: \(header ?? [])")
        let csv = try String(contentsOf: out.appendingPathComponent("frames.csv"), encoding: .utf8)
        let col = csv.split(separator: "\n").dropFirst().map { String($0.split(separator: ",", omittingEmptySubsequences: false).last ?? "") }
        #expect(Set(col).isSubset(of: ["", String(other)]), "chosen_track must be \(other) or empty: \(Set(col))")
        #expect(col.contains(String(other)))
        let summary = CLIBinary.lines(try String(contentsOf: out.appendingPathComponent("summary.txt"), encoding: .utf8))
        #expect(summary.contains("choice: track \(other) (manual)"))
        #expect(summary.contains { $0.hasPrefix("pickable: [") })
        #expect(summary.contains { $0.hasPrefix("picker frame: ") })
    }

    @Test(arguments: MultiPersonClips.names)
    func debugWithoutTrackWritesThePickerFrame(_ name: String) throws {
        let clip = MultiPersonClips.url(name)
        let auto = try autoChoice(clip)
        let out = try tempDirectory("cli-track-debug-auto")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = try CLIBinary.run(["--debug", "--out", out.path, clip.path])
        try #require(r.status == 0, "\(r.stderr)")
        #expect(!CLIBinary.lines(r.stdout).contains { $0.hasPrefix("choice:") })
        let summary = CLIBinary.lines(try String(contentsOf: out.appendingPathComponent("summary.txt"), encoding: .utf8))
        #expect(!summary.contains { $0.hasPrefix("choice:") })
        // Without --track: unchanged wording (no "(automatic)" label, header `chosen`).
        #expect(CLIBinary.lines(r.stdout).contains("Subject: chosen track \(auto) of \(try knownIDs(clip).count) tracks"), "\(r.stdout)")
        #expect(!r.stdout.contains("Subject (automatic)"))
        let header = summary.map { $0.split(separator: " ").map(String.init) }
            .first { $0.count == 7 && $0.first == "id" && $0[1] == "frames" }
        #expect(header?.last == "chosen", "summary.txt tracks header without --track: \(header ?? [])")
        let pickable = try #require(summary.first { $0.hasPrefix("pickable: [") }, "\(summary.joined(separator: "\n"))")
        #expect(pickable.contains(String(auto)))
        let frame = try #require(summary.first { $0.hasPrefix("picker frame: ") })
        #expect(frame.range(of: #"^picker frame: [0-9]+ \(t=[0-9]+\.[0-9]{3}s\) present \[[0-9, ]*\] missing \{[0-9:, ]*\}$"#,
                            options: .regularExpression) != nil, "format: \(frame)")
        let csv = try String(contentsOf: out.appendingPathComponent("frames.csv"), encoding: .utf8)
        let col = csv.split(separator: "\n").dropFirst().map { String($0.split(separator: ",", omittingEmptySubsequences: false).last ?? "") }
        #expect(Set(col).isSubset(of: ["", String(auto)]))
    }
}

// MARK: - T4 (trim to squats): help documents the debug additions (here for the file-private CLIBinary)
@Suite("squat-cli --help: analysis windows", .avExclusive)
struct DebugAnalysisWindowsHelpTests {
    @Test func helpDocumentsTrimmedColumnAndAnalysisWindowsLine() throws {
        let r = try CLIBinary.run(["--help"])
        #expect(r.status == 0)
        #expect(r.stdout.contains("trimmed"), "usage must document the frames.csv trimmed column")
        #expect(r.stdout.contains("analysis windows"), "usage must document the summary.txt analysis windows line")
    }
}
