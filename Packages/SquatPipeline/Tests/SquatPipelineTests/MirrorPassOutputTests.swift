import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T5: pure output formats for the mirror pass (CLI pass line / JSON key / fixtures column, and the --debug
/// summary's per-pass score lines and reconciled-rep marker).
@Suite("Mirror pass output")
struct MirrorPassOutputTests {
    @Test func passLineAndJSONAppearOnlyForMirrored() {
        #expect(PassOutput.line(for: .mirrored) == "pass: mirrored")
        #expect(PassOutput.line(for: .plain) == nil)
        #expect(PassOutput.jsonValue(for: .mirrored) == "mirrored")
        #expect(PassOutput.jsonValue(for: .plain) == nil)
    }

    @Test func tableColumnAlwaysNamesThePass() {
        #expect(PassOutput.column(for: .plain) == "plain")
        #expect(PassOutput.column(for: .mirrored) == "mirrored")
    }

    private func decision(_ reason: PassDecision.Reason) -> PassDecision {
        PassDecision(
            plain: PassScore(pass: .plain, coverage: 0.12, status: .chosen, lifter: 0),
            mirrored: PassScore(pass: .mirrored, coverage: 0.95, status: .ambiguous, lifter: nil),
            margin: 0.10, reason: reason)
    }

    @Test func passSummaryHasOneLinePerPassAndTheDecision() {
        let s = DebugWriter.passSummary(decision(.mirroredLeads))
        let lines = s.split(separator: "\n").map(String.init)
        #expect(lines.count == 4, "\(s)")
        #expect(lines.first == "pass: mirrored")
        #expect(lines.contains("pass plain: coverage 0.12, status chosen, lifter track 0"), "\(s)")
        #expect(lines.contains("pass mirrored: coverage 0.95, status ambiguous, lifter none"), "\(s)")
        #expect(lines.contains("pass decision: mirroredLeads (lead +0.83, margin 0.10)"), "\(s)")
        #expect(s.hasSuffix("\n"))
    }

    @Test func passSummaryShowsTheMatchedPersonAfterThePassLines() {
        let d = PassDecision(
            plain: PassScore(pass: .plain, coverage: 0.12, status: .chosen, lifter: 3),
            mirrored: PassScore(pass: .mirrored, coverage: 0.92, status: .chosen, lifter: 0),
            margin: 0.10, reason: .mirroredLeads, matchedFrames: 120)
        let lines = DebugWriter.passSummary(d).split(separator: "\n").map(String.init)
        let match = "pass match: plain track 3 <-> mirrored track 0 (120 co-located frames)"
        let i = lines.firstIndex(of: match)
        #expect(i != nil, "\(lines)")
        #expect(i == (lines.firstIndex { $0.hasPrefix("pass mirrored:") } ?? -2) + 1, "right after the two pass lines: \(lines)")
    }

    @Test func passSummaryHasNoMatchLineWithoutACounterpart() {
        #expect(!DebugWriter.passSummary(decision(.withinMargin)).contains("pass match:"))
        var d = decision(.withinMargin)
        d.mirrored.lifter = 0
        #expect(d.matchedFrames == 0)
        #expect(!DebugWriter.passSummary(d).contains("pass match:"))
    }

    @Test func passSummaryNamesPlainWhenPlainWinsAndEveryReason() {
        for (reason, name) in [(PassDecision.Reason.withinMargin, "withinMargin"), (.statusGuard, "statusGuard"),
                               (.mismatchedFrames, "mismatchedFrames")] {
            let s = DebugWriter.passSummary(decision(reason))
            #expect(s.hasPrefix("pass: plain\n"), "\(s)")
            #expect(s.contains("pass decision: \(name) ("), "\(s)")
        }
    }

    @Test func passSummaryIsEmptyWithoutADecision() {
        #expect(DebugWriter.passSummary(nil) == "")
    }

    @Test func reconciledRepsAreMarkedOthersAreNot() {
        var rep = RepResult(verdict: .uncertain, minHipKneeAnkleAngleDegrees: 70, bottomTime: 2, duration: 3, confidence: 0.8)
        #expect(DebugWriter.reconciledMarker(rep) == "")
        rep.uncertaintyReason = .hipMayBeHidden
        let m = DebugWriter.reconciledMarker(rep)
        #expect(m.hasPrefix("  [reconciled"), "\(m)")
        #expect(m.contains("hipMayBeHidden"))
    }

    @Test func summaryIncludesPassLinesAndTheMarkerOnTheRepLine() throws {
        let poses: [PoseFrame] = (0..<60).map { i in
            let t = Double(i) / 30
            let bump = sin(min(max((t - 0.5) / 1.0, 0), 1) * .pi)
            func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }
            return PoseFrame(time: t, keypoints: [
                .leftShoulder: k(0.5, 0.80), .leftHip: k(0.5, 0.55 - 0.27 * bump),
                .leftKnee: k(0.55, 0.40), .leftAnkle: k(0.5, 0.10)])
        }
        let analyzer = SquatAnalyzer()
        var (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: 0.75)
        try #require(!result.reps.isEmpty)
        result.reps[0].uncertaintyReason = .hipMayBeHidden
        let debug = DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: 60, framesWithLegDetected: 60, detectionRate: 1, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: 0.75, configuration: analyzer.configuration,
            passDecision: decision(.mirroredLeads))
        let summary = DebugWriter.summary(debug, clipName: "x", keyFrames: [])
        #expect(summary.contains("pass plain: coverage 0.12"), "\(summary)")
        let repLine = try #require(summary.split(separator: "\n").first { $0.hasPrefix("  #1 ") })
        #expect(repLine.contains("[reconciled"), "\(repLine)")
        // Without a decision the summary has no pass lines at all (plain-only runs unchanged).
        var plainOnly = debug
        plainOnly.passDecision = nil
        #expect(!DebugWriter.summary(plainOnly, clipName: "x", keyFrames: []).contains("pass plain:"))
    }
}
