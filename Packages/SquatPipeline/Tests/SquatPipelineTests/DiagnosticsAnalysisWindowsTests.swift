import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T0 (trimmed playback): `PipelineDiagnostics.analysisWindows` equals `AnalysisTrace.analysisWindows` of the
/// analysed subject, on every report path (`report(from:)`, `reportWithSelection`, `report(from:selection:choice:analyzer:)`,
/// `debugReport`). `[]` means the whole clip. Defaults to `[]` in `PipelineDiagnostics.init`.
@Suite("PipelineDiagnostics analysisWindows")
struct DiagnosticsAnalysisWindowsTests {
    private let fps = 30.0

    private func k(_ x: Double, _ y: Double) -> Keypoint { Keypoint(x: x, y: y, confidence: 0.9) }

    /// One person at ankle x `cx`: standing, 1 s squats (hip below knee) starting at each of `repStarts`.
    private func person(at t: Double, cx: Double, repStarts: [Double]) -> PersonDetection {
        var bump = 0.0
        for s in repStarts { let p = t - s; if p > 0, p < 1 { bump = sin(p * .pi) } }
        let sway = 0.002 * sin(t * 1.3)
        return PersonDetection(joints: [
            .leftShoulder: k(cx, 0.80 + sway), .leftHip: k(cx, 0.55 - 0.27 * bump + sway),
            .leftKnee: k(cx + 0.05, 0.40), .leftAnkle: k(cx, 0.10),
        ])
    }

    private func set(duration: Double, people: [(cx: Double, reps: [Double])]) -> CandidateSet {
        let n = Int(duration * fps)
        let times = (0..<n).map { Double($0) / fps }
        return CandidateSet(
            times: times,
            candidates: times.map { t in people.map { person(at: t, cx: $0.cx, repStarts: $0.reps) } },
            imageAspectRatio: 9.0 / 16.0)
    }

    private var analyzer: SquatAnalyzer {
        var c = SquatAnalyzer.Configuration()
        c.trimToSquats = true
        return SquatAnalyzer(configuration: c)
    }

    private func traceWindows(_ frames: [PoseFrame], _ s: CandidateSet) -> [ClosedRange<TimeInterval>] {
        analyzer.analyzeWithTrace(frames: frames, imageAspectRatio: s.imageAspectRatio).trace.analysisWindows
    }

    @Test func twoSetsGiveTwoWindowsEqualToTheTrace() throws {
        let s = set(duration: 80, people: [(0.5, [15, 17.5, 60, 62.5])])
        let sel = SubjectSelection.select(from: s)
        let expected = traceWindows(sel.poseFrames(for: .automatic, in: s), s)
        try #require(expected.count == 2, "scenario must trim to two windows, got \(expected)")
        let report = PosePipeline.report(from: s, selection: sel, choice: .automatic, analyzer: analyzer)
        #expect(report.diagnostics.analysisWindows == expected)
        #expect(PosePipeline.report(from: s, choice: .automatic, analyzer: analyzer).diagnostics.analysisWindows == expected)
        #expect(PosePipeline.reportWithSelection(from: s, choice: .automatic, analyzer: analyzer)
            .report.diagnostics.analysisWindows == expected)
        #expect(PosePipeline.debugReport(from: s, selection: sel, choice: .automatic, analyzer: analyzer)
            .report.diagnostics.analysisWindows == expected)
    }

    @Test func wholeClipSquatterGivesNoWindows() throws {
        let s = set(duration: 3, people: [(0.5, [1])])
        let report = PosePipeline.report(from: s, choice: .automatic, analyzer: analyzer)
        try #require(!report.analysis.reps.isEmpty)
        #expect(report.diagnostics.analysisWindows == [])
    }

    @Test func choiceChangeReportsTheNewPersonsWindows() throws {
        // Left person: two sets (two windows). Right person: one set (one window).
        let s = set(duration: 80, people: [(0.25, [15, 17.5, 60, 62.5]), (0.75, [38])])
        let sel = SubjectSelection.select(from: s)
        try #require(sel.tracks.count == 2, "scene: \(sel.tracks.count) tracks")
        func track(left: Bool) -> TrackID {
            let ids = sel.tracks.map(\.id)
            let xs = ids.map { id -> Double in
                sel.poseFrames(for: .track(id), in: s).compactMap { $0.keypoints[.leftAnkle]?.x }.first ?? .nan
            }
            return ids[left ? xs.firstIndex(of: xs.min()!)! : xs.firstIndex(of: xs.max()!)!]
        }
        let a = track(left: true), b = track(left: false)
        let wantA = traceWindows(sel.poseFrames(for: .track(a), in: s), s)
        let wantB = traceWindows(sel.poseFrames(for: .track(b), in: s), s)
        try #require(wantA.count == 2 && wantB.count == 1, "scenario: \(wantA) vs \(wantB)")

        let onA = PosePipeline.report(from: s, selection: sel, choice: .track(a), analyzer: analyzer)
        let onB = PosePipeline.report(from: s, selection: sel, choice: .track(b), analyzer: analyzer)
        #expect(onA.diagnostics.analysisWindows == wantA)
        #expect(onB.diagnostics.analysisWindows == wantB, "re-pick must report the new person's windows")
        #expect(PosePipeline.report(from: s, selection: sel, choice: .track(a), analyzer: analyzer)
            .diagnostics.analysisWindows == wantA, "and back again")
    }

    @Test func diagnosticsEqualityStillHolds() {
        let a = PipelineDiagnostics(frameCount: 10, framesWithLegDetected: 9, detectionRate: 0.9,
                                    originalStartTime: 1, processingTime: 2)
        #expect(a.analysisWindows == [])
        #expect(a == PipelineDiagnostics(frameCount: 10, framesWithLegDetected: 9, detectionRate: 0.9,
                                         originalStartTime: 1, processingTime: 2))
        var b = a
        b.analysisWindows = [1...2]
        #expect(a != b, "windows take part in equality")
        #expect(b == PipelineDiagnostics(frameCount: 10, framesWithLegDetected: 9, detectionRate: 0.9,
                                         originalStartTime: 1, processingTime: 2, analysisWindows: [1...2]))
    }
}
