import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T4 (trim to squats): the debug bundle shows what was analysed.
///
///  frames.csv   a `trimmed` column (true/false, `FrameTrace.isTrimmed`) is inserted right before
///               `chosen_track`, so the header still ends with chosen_track (20 columns).
///  summary.txt  directly after the `frames:` line, either
///                 `analysis windows: A-Bs, C-Ds (trimmed, whole clip X-Ys)` (every window, %.2f), or
///                 `analysis windows: whole clip` (no window, nothing trimmed).
@Suite("DebugWriter analysis windows")
struct DebugAnalysisWindowsTests {
    private let fps = 30.0

    private func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }

    /// Standing for `duration` s with one clean squat (hip below the knee) starting at `repStart`, 1 s long.
    private func frames(duration: Double, repStarts: [Double]) -> [PoseFrame] {
        (0..<Int(duration * fps)).map { i in
            let t = Double(i) / fps
            var bump = 0.0
            for s in repStarts { let p = (t - s) / 1.0; if p > 0, p < 1 { bump = sin(p * .pi) } }
            let sway = 0.002 * sin(t * 1.3)
            return PoseFrame(time: t, keypoints: [
                .leftShoulder: k(0.5, 0.80 + sway), .leftHip: k(0.5, 0.55 - 0.27 * bump + sway),
                .leftKnee: k(0.55, 0.40), .leftAnkle: k(0.5, 0.10),
            ])
        }
    }

    private func debugReport(_ poses: [PoseFrame], trimToSquats: Bool = true) -> DebugReport {
        var config = SquatAnalyzer.Configuration()
        config.trimToSquats = trimToSquats
        let analyzer = SquatAnalyzer(configuration: config)
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: 9.0 / 16.0)
        return DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: poses.count, framesWithLegDetected: poses.count, detectionRate: 1,
                originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: 9.0 / 16.0, configuration: analyzer.configuration)
    }

    private func rows(_ csv: String) -> [[Substring]] {
        csv.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.split(separator: ",", omittingEmptySubsequences: false) }
    }

    private func summaryLines(_ d: DebugReport) -> [String] {
        DebugWriter.summary(d, clipName: "clip", keyFrames: d.trace.keyFrames())
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    // MARK: frames.csv

    @Test func csvHeaderInsertsTrimmedBeforeChosenTrack() {
        let header = rows(DebugWriter.csv(debugReport(frames(duration: 3, repStarts: [1])))).first ?? []
        #expect(header.count == 20)
        #expect(header.suffix(2) == ["trimmed", "chosen_track"])
        #expect(header.prefix(18).joined(separator: ",") == "index,time,hip_x,hip_y,hip_conf,knee_x,knee_y,knee_conf,"
            + "ankle_x,ankle_y,ankle_conf,smooth_hip_y,smooth_knee_y,smooth_ankle_y,depthD,isHole,phase,repIndex")
    }

    @Test func csvTrimmedColumnFollowsTheTrace() throws {
        let d = debugReport(frames(duration: 40, repStarts: [20]))
        try #require(d.trace.analysisWindows.count == 1, "a lone rep in a 40 s clip must be trimmed")
        try #require(d.trace.frames.contains(where: \.isTrimmed) && d.trace.frames.contains { !$0.isTrimmed })
        let r = rows(DebugWriter.csv(d))
        #expect(r.count == d.trace.frames.count + 1, "one row per frame")
        for (i, row) in r.dropFirst().enumerated() {
            #expect(row.count == 20, "row \(i)")
            guard row.count == 20 else { continue }  // no index trap on the pre-T4 19-column csv
            #expect(row[18] == (d.trace.frames[i].isTrimmed ? "true" : "false"), "row \(i) trimmed")
            #expect(row[19].isEmpty, "no selection: chosen_track empty")
        }
    }

    @Test func csvWholeClipHasNoTrimmedFrame() {
        let d = debugReport(frames(duration: 3, repStarts: [1]))
        #expect(d.trace.analysisWindows.isEmpty)
        #expect(rows(DebugWriter.csv(d)).dropFirst().allSatisfy { $0.count == 20 && $0[18] == "false" })
    }

    // MARK: summary.txt

    @Test func summaryWholeClipLineDirectlyAfterFrames() throws {
        let lines = summaryLines(debugReport(frames(duration: 3, repStarts: [1])))
        let i = try #require(lines.firstIndex { $0.hasPrefix("frames: ") })
        #expect(lines[i + 1] == "analysis windows: whole clip")
        #expect(lines.filter { $0.hasPrefix("analysis windows:") }.count == 1)
    }

    @Test func summaryWholeClipWhenTrimmingIsOff() throws {
        let lines = summaryLines(debugReport(frames(duration: 40, repStarts: [20]), trimToSquats: false))
        let i = try #require(lines.firstIndex { $0.hasPrefix("frames: ") })
        #expect(lines[i + 1] == "analysis windows: whole clip")
    }

    @Test func summarySingleTrimmedWindow() throws {
        let d = debugReport(frames(duration: 40, repStarts: [20]))
        let w = try #require(d.trace.analysisWindows.first)
        try #require(d.trace.analysisWindows.count == 1)
        let lines = summaryLines(d)
        let i = try #require(lines.firstIndex { $0.hasPrefix("frames: ") })
        let last = d.trace.frames.last!.time
        #expect(lines[i + 1] == String(format: "analysis windows: %.2f-%.2fs (trimmed, whole clip 0.00-%.2fs)",
                                        w.lowerBound, w.upperBound, last))
    }

    @Test func summaryListsEveryWindowOfSeveralSets() throws {
        let d = debugReport(frames(duration: 80, repStarts: [15, 17.5, 60, 62.5]))
        let ws = d.trace.analysisWindows
        try #require(ws.count == 2, "two sets far apart give two windows, got \(ws)")
        #expect(d.report.analysis.reps.count == 4)
        let lines = summaryLines(d)
        let i = try #require(lines.firstIndex { $0.hasPrefix("frames: ") })
        let expected = String(format: "analysis windows: %.2f-%.2fs, %.2f-%.2fs (trimmed, whole clip 0.00-%.2fs)",
                              ws[0].lowerBound, ws[0].upperBound, ws[1].lowerBound, ws[1].upperBound,
                              d.trace.frames.last!.time)
        #expect(lines[i + 1] == expected)
    }

    /// Formatting alone, on a hand-set trace: three windows, %.2f, comma-separated, in trace order.
    @Test func summaryFormatsHandSetWindows() throws {
        var d = debugReport(frames(duration: 3, repStarts: [1]))
        d.trace.analysisWindows = [0.5...1.25, 1.5...2.004, 2.5...2.9]
        let lines = summaryLines(d)
        let i = try #require(lines.firstIndex { $0.hasPrefix("frames: ") })
        let last = String(format: "%.2f", d.trace.frames.last!.time)
        #expect(lines[i + 1] == "analysis windows: 0.50-1.25s, 1.50-2.00s, 2.50-2.90s (trimmed, whole clip 0.00-\(last)s)")
    }
}
