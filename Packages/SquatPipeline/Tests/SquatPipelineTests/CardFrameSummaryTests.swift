import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T2 (docs/picker-cards-plan.md): `squat-cli --debug` `card frame:` lines. FAILING FIRST.
///
/// CONTRACT (`DebugWriter.pickerSummary`, pure)
///  After the `picker basis:` line, only when >= 2 tracks are pickable, one line per pickable track in
///  `pickable` order (no trailing blank line, same "\n" termination as the other lines):
///    `card frame: track 1 frame 57 (t=1.900s) basis deepest rep (frames 40-80)`   (CardFrameBasis.deepestRep)
///    `card frame: track 2 frame 12 (t=0.400s) basis clearest`                       (CardFrameBasis.clearest)
///  The time uses the `picker frame:` lookup (poseFrames[i].time, else trace.frames[i].time) and `%.3f`;
///  `?` when unavailable: `(t=?s)`. With < 2 pickable tracks the summary is byte-identical to today.
///  The `--json` output gains no key.
@Suite("DebugWriter card frame lines")
struct CardFrameSummaryTests {
    private static let aspect = 16.0 / 9.0
    private static let dt = 0.05  // frame i is at t = 0.05 * i

    private static func track(_ id: TrackID, x: Double, hipY: @escaping (Int) -> Double) -> SubjectTrack {
        var dets: [Int: PersonDetection] = [:]
        var boxes: [Int: TrackBox] = [:]
        for f in 0..<200 {
            let hy = hipY(f)
            let d = PersonDetection(joints: [
                .leftHip: Keypoint(x: x, y: hy, confidence: 0.9),
                .rightHip: Keypoint(x: x, y: hy, confidence: 0.9),
                .leftKnee: Keypoint(x: x, y: 0.35, confidence: 0.9),
                .leftAnkle: Keypoint(x: x - 0.01, y: 0.1, confidence: 0.9),
                .nose: Keypoint(x: x + 0.01, y: 0.9, confidence: 0.9),
            ])
            dets[f] = d
            boxes[f] = TrackBox(
                person: SubjectTracking.bounds(Array(d.joints.values))!,
                lowerBody: SubjectTracking.bounds(SubjectTracking.lowerJoints.compactMap { d.joints[$0] }))
        }
        return SubjectTrack(id: id, detections: dets, boxes: boxes)
    }

    /// Standing hip y 0.6 with one triangular dip over 40...80 (lowest at frame 60).
    private static func squatter(_ id: TrackID, x: Double) -> SubjectTrack {
        track(id, x: x) { f in
            guard (40...80).contains(f) else { return 0.6 }
            return 0.6 - 0.25 * (1 - abs(Double(f) - 60) / 20)
        }
    }

    private static func flat(_ id: TrackID, x: Double) -> SubjectTrack { track(id, x: x) { _ in 0.6 } }

    private static func score(eligible: Bool = true, motion: Double) -> TrackScore {
        TrackScore(frames: 200, validCoverage: 0.9, squatMotion: motion, score: motion, eligible: eligible)
    }

    private static func selection(_ tracks: [SubjectTrack], _ motion: [TrackID: Double]) -> SubjectSelection {
        SubjectSelection(tracks: tracks, scores: motion.mapValues { score(motion: $0) }, autoChoice: nil,
                         status: .ambiguous, imageAspectRatio: aspect)
    }

    private static func debug(_ sel: SubjectSelection, poseFrameCount: Int = 200) -> DebugReport {
        let poses = (0..<poseFrameCount).map { PoseFrame(time: Double($0) * dt, keypoints: [:]) }
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: aspect)
        return DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: poseFrameCount, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: aspect, configuration: analyzer.configuration, selection: sel)
    }

    private func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }

    /// Track 0 (x 0.2, flat) and track 1 (x 0.7, squats 40...80, T1 bottom 59 window 50-70): two pickable people.
    private static var twoPerson: SubjectSelection {
        selection([flat(0, x: 0.2), squatter(1, x: 0.7)], [0: 0.1, 1: 1.0])
    }

    @Test func twoPersonClipGetsExactCardLinesAfterThePickerBasisLine() throws {
        let sel = Self.twoPerson
        let d = Self.debug(sel)
        // Preconditions (T1 behaviour), so a failure below is about the text, not the selection.
        try #require(sel.pickableTracks() == [0, 1])
        let cards = sel.cardFrames(for: [0, 1], clipFrameCount: 200)
        try #require(cards[1] == CardFrame(frameIndex: 59, basis: .deepestRep(window: 50...70)))
        try #require(cards[0] == CardFrame(frameIndex: 99, basis: .clearest))

        let out = lines(DebugWriter.pickerSummary(d))
        let basis = try #require(out.firstIndex { $0.hasPrefix("picker basis:") })
        #expect(Array(out[(basis + 1)...]) == [
            "card frame: track 0 frame 99 (t=4.950s) basis clearest",
            "card frame: track 1 frame 59 (t=2.950s) basis deepest rep (frames 50-70)",
            "",
        ], "got \(out)")
    }

    @Test func cardLinesFollowPickableOrderNotIdOrder() throws {
        // Ids 5 (left, flat) and 2 (right, squatter): pickable is left to right = [5, 2].
        let sel = Self.selection([Self.flat(5, x: 0.1), Self.squatter(2, x: 0.8)], [5: 0.1, 2: 1.0])
        try #require(sel.pickableTracks() == [5, 2])
        let out = lines(DebugWriter.pickerSummary(Self.debug(sel)))
        let cardLines = out.filter { $0.hasPrefix("card frame:") }
        #expect(cardLines == [
            "card frame: track 5 frame 99 (t=4.950s) basis clearest",
            "card frame: track 2 frame 59 (t=2.950s) basis deepest rep (frames 50-70)",
        ], "got \(out)")
    }

    @Test func nonPickableTracksGetNoCardLine() throws {
        let sel = SubjectSelection(
            tracks: [Self.flat(0, x: 0.2), Self.squatter(1, x: 0.5), Self.flat(2, x: 0.9)],
            scores: [0: Self.score(motion: 0.1), 1: Self.score(motion: 1.0), 2: Self.score(eligible: false, motion: 0.05)],
            autoChoice: nil, status: .ambiguous, imageAspectRatio: Self.aspect)
        try #require(sel.pickableTracks() == [0, 1])
        let out = lines(DebugWriter.pickerSummary(Self.debug(sel)))
        #expect(out.filter { $0.hasPrefix("card frame:") }.count == 2)
        #expect(!out.contains { $0.hasPrefix("card frame: track 2") })
    }

    @Test func outOfRangeFrameTimeIsAQuestionMark() throws {
        // 50 pose/trace frames but the squatter's bottom is frame 60: no time for it.
        let sel = Self.twoPerson
        let d = Self.debug(sel, poseFrameCount: 50)
        let out = lines(DebugWriter.pickerSummary(d))
        let card1 = try #require(out.first { $0.hasPrefix("card frame: track 1 ") }, "got \(out)")
        #expect(card1 == "card frame: track 1 frame 59 (t=?s) basis deepest rep (frames 50-70)")
    }

    @Test func pickerFrameAndBasisLinesAreUnchanged() throws {
        let sel = Self.twoPerson
        let d = Self.debug(sel)
        let pickable = sel.pickableTracks()
        let pf = try #require(sel.pickerFrame(for: pickable, clipFrameCount: 200))
        let out = lines(DebugWriter.pickerSummary(d))
        #expect(out.count >= 4, "got \(out)")
        #expect(out[0] == "pickable: [0, 1]")
        let time = String(format: "%.3f", d.poseFrames[pf.frameIndex].time)
        #expect(out[1] == "picker frame: \(pf.frameIndex) (t=\(time)s) present [0, 1] missing {}")
        #expect(out[2] == DebugWriter.pickerBasisLine(pf))
        #expect(out[2] == "picker basis: strongest rep of track 1 (frames 50-70)")
        // Nothing but card lines (and the final empty split element) follows.
        #expect(out.dropFirst(3).dropLast().allSatisfy { $0.hasPrefix("card frame: ") }, "got \(out)")
    }

    @Test func fullSummaryContainsTheCardLinesInPlace() throws {
        let d = Self.debug(Self.twoPerson)
        let all = lines(DebugWriter.summary(d, clipName: "clip", keyFrames: d.trace.keyFrames()))
        let basis = try #require(all.firstIndex { $0.hasPrefix("picker basis:") })
        #expect(all[basis + 1].hasPrefix("card frame: track 0 "), "got \(all[basis + 1])")
        #expect(all[basis + 2].hasPrefix("card frame: track 1 "))
        #expect(all[basis + 3].hasPrefix("thighLength:"), "card lines sit between picker basis and thighLength")
    }

    // MARK: fewer than 2 pickable

    @Test func fewerThanTwoPickableAddsNothing() {
        for sel in [
            Self.selection([Self.squatter(1, x: 0.7)], [1: 1.0]),
            Self.selection([], [:]),
            SubjectSelection.empty,
        ] {
            let d = Self.debug(sel)
            #expect(DebugWriter.pickerSummary(d) == "")
            let summary = DebugWriter.summary(d, clipName: "clip", keyFrames: d.trace.keyFrames())
            #expect(!summary.contains("card frame"))
            #expect(!summary.contains("pickable:"))
        }
    }

    @Test func oneEligibleOneNotStaysByteIdentical() throws {
        let sel = SubjectSelection(
            tracks: [Self.squatter(1, x: 0.7), Self.flat(2, x: 0.2)],
            scores: [1: Self.score(motion: 1.0), 2: Self.score(eligible: false, motion: 0.0)],
            autoChoice: 1, status: .chosen, imageAspectRatio: Self.aspect)
        try #require(sel.pickableTracks().count < 2)
        #expect(DebugWriter.pickerSummary(Self.debug(sel)) == "")
    }

    // MARK: --json key set

    private func run(_ args: [String]) throws -> (status: Int32, stdout: Data) {
        var dir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        var bin: URL?
        for _ in 0..<3 {
            let c = dir.appendingPathComponent("squat-cli")
            if FileManager.default.isExecutableFile(atPath: c.path) { bin = c; break }
            dir.deleteLastPathComponent()
        }
        let exe = try #require(bin, "squat-cli binary not found next to the test bundle (run `swift build` first)")
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }

    private final class BundleToken {}

    @Test(.avExclusive, .timeLimit(.minutes(2)))
    func jsonKeySetIsUnchanged() async throws {
        let video = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: video) }
        let r = try run(["--json", video.path])
        #expect(r.status == 0)
        let obj = try #require(JSONSerialization.jsonObject(with: r.stdout) as? [String: Any])
        let allowed: Set<String> = ["file", "reps", "warnings", "sideUsed", "diagnostics", "error", "notice", "choice", "timing"]
        let keys = Set(obj.keys)
        #expect(keys.isSubset(of: allowed), "unexpected keys: \(keys.subtracting(allowed))")
        #expect(["file", "reps", "warnings", "diagnostics", "notice"].allSatisfy(keys.contains), "keys: \(keys)")
        #expect(!keys.contains { $0.lowercased().contains("card") })
    }
}
