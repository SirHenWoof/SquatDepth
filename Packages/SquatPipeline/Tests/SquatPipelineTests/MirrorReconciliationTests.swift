import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: reconciliation through the shared `PosePipeline.analyze(frames:set:analyzer:)` on hand-built
/// mirrored sets (no video). FAILING FIRST: the stub `analyze` does not reconcile and `PipelineVersion` is 2.
@Suite("Mirror pass: reconciliation")
struct MirrorReconciliationTests {
    private let analyzer = SquatAnalyzer()

    private func failers() -> [SyntheticCrowd.Person] { [MirrorScene.lifter(depth: MirrorScene.failDepth)] }

    private func stable(_ r: PipelineReport) -> PipelineReport {
        var c = r
        c.diagnostics.processingTime = 0
        return c
    }

    private func expectHidden(_ a: AnalysisResult, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(a.reps.count == 3, sourceLocation: sourceLocation)
        #expect(a.reps.allSatisfy { $0.verdict == .uncertain }, sourceLocation: sourceLocation)
        #expect(a.reps.allSatisfy { $0.uncertaintyReason == .hipMayBeHidden }, sourceLocation: sourceLocation)
    }

    // MARK: setup sanity

    @Test func theScriptedLiftersAreDefiniteFailsAndPasses() {
        let fail = SquatAnalyzer().analyze(frames: MirrorScene.crowd(failers()).expectedPoseFrames(person: 0), imageAspectRatio: MirrorScene.aspect)
        #expect(MirrorScene.verdicts(fail) == [.fail, .fail, .fail])
        let pass = SquatAnalyzer().analyze(
            frames: MirrorScene.crowd([MirrorScene.lifter(depth: MirrorScene.passDepth)]).expectedPoseFrames(person: 0),
            imageAspectRatio: MirrorScene.aspect)
        #expect(MirrorScene.verdicts(pass) == [.pass, .pass, .pass])
    }

    // MARK: fails need the plain pass

    @Test func aMirroredOnlyFailBecomesUncertainHipMayBeHidden() {
        let set = MirrorScene.mirrored(MirrorScene.set(failers()), plain: MirrorScene.nobody())
        let r = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        expectHidden(r.report.analysis)
    }

    @Test func aMirroredFailThatPlainConfirmsStaysAFail() {
        let plain = MirrorScene.set(failers())
        let set = MirrorScene.mirrored(plain, plain: plain.candidates)
        let r = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        #expect(MirrorScene.verdicts(r.report.analysis) == [.fail, .fail, .fail])
        #expect(r.report.analysis.reps.allSatisfy { $0.uncertaintyReason == nil })
    }

    @Test func aMirroredFailThatPlainSeesAsAPassBecomesUncertain() {
        let deep = MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth)])
        let set = MirrorScene.mirrored(MirrorScene.set(failers()), plain: deep.candidates)
        expectHidden(PosePipeline.reportWithSelection(from: set, analyzer: analyzer).report.analysis)
    }

    @Test func aMirroredPassStaysAPassEvenWithNoPlainEvidence() {
        let set = MirrorScene.mirrored(MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth)]), plain: MirrorScene.nobody())
        let r = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        #expect(MirrorScene.verdicts(r.report.analysis) == [.pass, .pass, .pass])
        #expect(r.report.analysis.reps.allSatisfy { $0.uncertaintyReason == nil })
    }

    @Test func aPlainSetIsNeverReconciled() {
        // pass == .plain and no companion: identical to the analyzer run directly.
        let set = MirrorScene.set(failers())
        let r = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        #expect(MirrorScene.verdicts(r.report.analysis) == [.fail, .fail, .fail])
        let frames = r.selection.poseFrames(for: .automatic, in: set)
        #expect(r.report.analysis == analyzer.analyze(frames: frames, imageAspectRatio: set.imageAspectRatio))
    }

    // MARK: one shared function

    @Test func analyzeReconcilesAndReturnsTheTraceOfTheChosenFrames() {
        let set = MirrorScene.mirrored(MirrorScene.set(failers()), plain: MirrorScene.nobody())
        let frames = SubjectSelection.select(from: set).poseFrames(for: .automatic, in: set)
        let (result, trace) = PosePipeline.analyze(frames: frames, set: set, analyzer: analyzer)
        expectHidden(result)
        let raw = analyzer.analyzeWithTrace(frames: frames, imageAspectRatio: set.imageAspectRatio)
        #expect(trace == raw.trace, "reconciliation changes verdicts, not the trace the overlay draws from")
        #expect(result.reps.map(\.bottomTime) == raw.result.reps.map(\.bottomTime))
    }

    @Test func everyReportPathAgreesOnAMirroredSet() {
        let set = MirrorScene.mirrored(MirrorScene.set(failers()), plain: MirrorScene.nobody())
        let selection = SubjectSelection.select(from: set)
        let a = PosePipeline.report(from: set, analyzer: analyzer).analysis
        let b = PosePipeline.reportWithSelection(from: set, analyzer: analyzer).report.analysis
        let c = PosePipeline.report(from: set, selection: selection, choice: .automatic, analyzer: analyzer).analysis
        let d = PosePipeline.debugReport(from: set, selection: selection, choice: .automatic, analyzer: analyzer).report.analysis
        expectHidden(a)
        #expect(a == b && b == c && c == d)
    }

    // MARK: picked non-auto track

    @Test func pickingANonAutoTrackReconcilesItWithTheCompanion() throws {
        // Two failing lifters (so automatic is ambiguous). The plain pass saw only the one on the right.
        let left = MirrorScene.lifter(depth: MirrorScene.failDepth, cx: 0.2)
        let right = MirrorScene.lifter(depth: MirrorScene.failDepth, cx: 0.7)
        let chosen = MirrorScene.set([left, right])
        let plainRightOnly = MirrorScene.set([right]).candidates
        let set = MirrorScene.mirrored(chosen, plain: plainRightOnly)
        let selection = SubjectSelection.select(from: set)
        try #require(selection.status == .ambiguous)
        func track(nearX x: Double) throws -> TrackID {
            let id = selection.tracks.min { a, b in
                abs((a.detections[a.frameIndices[0]]?.anchor?.x ?? 9) - x) < abs((b.detections[b.frameIndices[0]]?.anchor?.x ?? 9) - x)
            }?.id
            return try #require(id)
        }
        let leftID = try track(nearX: 0.2), rightID = try track(nearX: 0.7)
        try #require(leftID != rightID)

        let rightReport = PosePipeline.report(from: set, selection: selection, choice: .track(rightID), analyzer: analyzer)
        #expect(MirrorScene.verdicts(rightReport.analysis) == [.fail, .fail, .fail], "plain saw this person fail too")
        let leftReport = PosePipeline.report(from: set, selection: selection, choice: .track(leftID), analyzer: analyzer)
        expectHidden(leftReport.analysis)  // no plain detection within tolerance of this track's anchor

        let leftTrack = try #require(selection.tracks.first { $0.id == leftID })
        let anchor = try #require(leftTrack.detections[0]?.anchor)
        let viaPoint = PosePipeline.report(
            from: set, selection: selection, choice: .point(x: anchor.x, y: anchor.y, frameIndex: 0), analyzer: analyzer)
        #expect(viaPoint.analysis == leftReport.analysis, "a point pick reconciles the same way")
    }

    @Test func reportWithSelectionOnAPickedTrackReconcilesToo() throws {
        let only = MirrorScene.set(failers())
        let set = MirrorScene.mirrored(only, plain: MirrorScene.nobody())
        let selection = SubjectSelection.select(from: set)
        let id = try #require(selection.autoChoice)
        let r = PosePipeline.reportWithSelection(from: set, choice: .track(id), analyzer: analyzer)
        expectHidden(r.report.analysis)
    }

    // MARK: picker uses the chosen pass only

    @Test func theCompanionNeverAddsPickableTracksOrPickerFrames() throws {
        let chosen = MirrorScene.set([
            MirrorScene.lifter(depth: MirrorScene.passDepth, cx: 0.3), MirrorScene.lifter(depth: MirrorScene.passDepth, cx: 0.7),
        ])
        // The plain pass also saw a third squatter that the mirrored pass did not.
        let phantom = MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth, cx: 0.5)]).candidates
        let set = MirrorScene.mirrored(chosen, plain: phantom)
        let selection = SubjectSelection.select(from: set)
        #expect(selection.tracks.count == 2)
        let pickable = selection.pickableTracks()
        #expect(pickable.count == 2)
        let frame = try #require(selection.pickerFrame(for: pickable, in: set))
        #expect(Set(frame.present).isSubset(of: Set(selection.tracks.map(\.id))))
        #expect(frame.present.count == 2)
        for t in selection.tracks {
            for (i, d) in t.detections { #expect(chosen.candidates[i].contains(d), "track detections come from the chosen pass") }
        }
    }

    // MARK: PipelineVersion

    @Test func pipelineVersionIs3() {
        #expect(PipelineVersion.current == 3)
    }
}
