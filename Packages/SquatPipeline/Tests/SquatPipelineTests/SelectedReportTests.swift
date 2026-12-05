import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Task T2 (Milestone 3): `PosePipeline.reportWithSelection(from:choice:analyzer:)`.
///
/// CONTRACT
///  * Runs link/score/select once and returns `(report, selection)`.
///  * `report` equals `report(from:choice:analyzer:)` for the same inputs, ignoring only the wall-clock
///    `diagnostics.processingTime`; `report.analysis` equals `debugReport(...).report.analysis` (.automatic).
///  * `selection` equals `SubjectSelection.select(from: set)` (its status is the AUTOMATIC outcome, also
///    when a `.track`/`.point` override is given) and `selection.imageAspectRatio` matches the set.
///  * lone squatter => `.chosen`; two equal squatters => `.ambiguous` + `.insufficientData`; no candidates
///    => `.none`; bystander + briefly seen lifter (lone-eligible guard) => `.ambiguous`.
///  * `.track(id)` / `.point` reps equal the analysis of that track's frames, even when ambiguous.
///  * Pure and deterministic.
/// FAILING FIRST: the stub returns an empty report and `SubjectSelection.empty`.
@Suite("reportWithSelection", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct SelectedReportTests {
    private let frames = 330
    private let fps = 30.0
    private let aspect = 320.0 / 180.0

    private func crowd(_ people: [SyntheticCrowd.Person], frameCount: Int? = nil, order: SyntheticCrowd.Order = .natural) -> SyntheticCrowd {
        SyntheticCrowd(people: people, frameCount: frameCount ?? frames, fps: fps, aspect: aspect, order: order)
    }

    private func source(_ crowd: SyntheticCrowd) -> CandidateSource {
        let perFrame = crowd.frames
        return { frame in frame.index < perFrame.count ? perFrame[frame.index] : [] }
    }

    /// Diagnostics without the wall-clock field.
    private func stable(_ r: PipelineReport) -> PipelineReport {
        var c = r
        c.diagnostics.processingTime = 0
        return c
    }

    private func direct(_ crowd: SyntheticCrowd, person: Int) -> AnalysisResult {
        SquatAnalyzer().analyze(frames: crowd.expectedPoseFrames(person: person), imageAspectRatio: crowd.aspect)
    }

    private func expectSameAsExistingReport(
        _ set: CandidateSet, choice: SubjectChoice = .automatic, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let combined = PosePipeline.reportWithSelection(from: set, choice: choice)
        let plain = PosePipeline.report(from: set, choice: choice)
        #expect(stable(combined.report) == stable(plain), "must equal report(from:choice:)", sourceLocation: sourceLocation)
        #expect(combined.selection == SubjectSelection.select(from: set), "selection must be select(from:)", sourceLocation: sourceLocation)
        #expect(combined.selection.imageAspectRatio == set.imageAspectRatio, sourceLocation: sourceLocation)
    }

    // MARK: automatic scenarios

    @Test func loneSquatterIsChosenWithThreePassingReps() {
        let c = crowd([.squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .chosen)
        #expect(out.selection.autoChoice != nil)
        #expect(out.report.analysis.reps.count == 3)
        #expect(out.report.analysis.reps.allSatisfy { $0.verdict == .pass })
        #expect(out.report.analysis == direct(c, person: 0))
        #expect(out.report.diagnostics.frameCount == frames)
        expectSameAsExistingReport(set)
    }

    @Test func squatterWithBystanderChoosesTheSquatter() throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)], order: .shuffled(seed: 6))
        let set = c.candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .chosen)
        #expect(out.selection.tracks.count >= 2)
        #expect(out.report.analysis.reps.count == 3)
        #expect(out.report.analysis == direct(c, person: 1))
        expectSameAsExistingReport(set)
    }

    @Test func twoEquallyGoodSquattersAreAmbiguousWithInsufficientData() {
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, scale: 0.9, hipKneeConfidence: nil)
        let set = crowd([a, b]).candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .ambiguous)
        #expect(out.selection.autoChoice == nil)
        #expect(out.selection.tracks.count == 2)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        #expect(out.report.diagnostics.framesWithLegDetected == 0)
        expectSameAsExistingReport(set)
    }

    @Test func emptySceneIsNoneWithInsufficientData() {
        let set = crowd([], frameCount: 60).candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .none)
        #expect(out.selection.tracks.isEmpty)
        #expect(out.selection.autoChoice == nil)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        #expect(out.report.diagnostics.frameCount == 60)
        expectSameAsExistingReport(set)
    }

    @Test func zeroFrameSetIsNoneAndDoesNotCrash() {
        let set = CandidateSet(times: [], candidates: [], imageAspectRatio: aspect, originalStartTime: 0)
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .none)
        #expect(out.selection.imageAspectRatio == aspect)
        #expect(out.report.diagnostics.frameCount == 0)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        expectSameAsExistingReport(set)
    }

    @Test func bystanderPlusBrieflySeenLifterHitsTheGuardAndIsAmbiguous() {
        var lifter = SyntheticCrowd.Person.squatter(
            cx: 0.8, depths: [0.5], repDuration: 12.0 / 30, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        lifter.firstFrame = 90
        lifter.lastFrame = 101
        let set = crowd([.bystander(), lifter], frameCount: 200).candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .ambiguous, "lone-eligible guard")
        #expect(out.selection.autoChoice == nil)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        expectSameAsExistingReport(set)
    }

    @Test func singleNonSquattingPersonIsChosenWithNoReps() {
        let set = crowd([.bystander(cx: 0.5)]).candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .chosen)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.diagnostics.framesWithLegDetected == frames)
        expectSameAsExistingReport(set)
    }

    // MARK: overrides

    @Test func trackOverrideResolvesEvenWhenAutomaticIsAmbiguous() throws {
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, depths: [0.4, 0.4], scale: 0.9, hipKneeConfidence: nil)
        let c = crowd([a, b])
        let set = c.candidateSet()
        let auto = PosePipeline.reportWithSelection(from: set)
        try #require(auto.selection.status == .ambiguous, "precondition")
        let idB = try #require(CrowdCheck.trackID(for: 1, in: auto.selection.tracks, crowd: c))
        let idA = try #require(CrowdCheck.trackID(for: 0, in: auto.selection.tracks, crowd: c))

        let pickedB = PosePipeline.reportWithSelection(from: set, choice: .track(idB))
        #expect(pickedB.selection.status == .ambiguous, "status describes the automatic outcome")
        #expect(pickedB.selection == auto.selection)
        #expect(pickedB.report.analysis.reps.count == direct(c, person: 1).reps.count)
        #expect(pickedB.report.analysis == direct(c, person: 1))
        expectSameAsExistingReport(set, choice: .track(idB))

        let pickedA = PosePipeline.reportWithSelection(from: set, choice: .track(idA))
        #expect(pickedA.report.analysis == direct(c, person: 0))
        #expect(pickedA.report.analysis.reps.count == 3)
        expectSameAsExistingReport(set, choice: .track(idA))
    }

    @Test func trackOverrideOnTheBystanderAnalyzesTheBystander() throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let idBystander = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: c))
        let out = PosePipeline.reportWithSelection(from: set, choice: .track(idBystander))
        #expect(out.selection.status == .chosen, "automatic outcome is unchanged by the override")
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis == direct(c, person: 0))
        expectSameAsExistingReport(set, choice: .track(idBystander))
    }

    @Test func unknownTrackIdYieldsInsufficientDataButKeepsSelection() {
        let c = crowd([.squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let out = PosePipeline.reportWithSelection(from: set, choice: .track(9_999))
        #expect(out.selection.status == .chosen)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        expectSameAsExistingReport(set, choice: .track(9_999))
    }

    @Test func pointOverrideResolvesEvenWhenAutomaticIsAmbiguous() throws {
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, depths: [0.4, 0.4], scale: 0.9, hipKneeConfidence: nil)
        let c = crowd([a, b])
        let set = c.candidateSet()
        let auto = PosePipeline.reportWithSelection(from: set)
        try #require(auto.selection.status == .ambiguous, "precondition")
        let frame = 120
        let truth = try #require(c.truth(person: 1, frame: frame))
        let anchor = try #require(SubjectTracking.anchor(of: truth))
        let choice = SubjectChoice.point(x: anchor.x, y: anchor.y, frameIndex: frame)
        let out = PosePipeline.reportWithSelection(from: set, choice: choice)
        #expect(out.selection.status == .ambiguous)
        #expect(out.report.analysis == direct(c, person: 1))
        #expect(out.report.analysis.reps.count == direct(c, person: 1).reps.count)
        expectSameAsExistingReport(set, choice: choice)
    }

    @Test func pointNearNobodyYieldsInsufficientData() {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let choice = SubjectChoice.point(x: 0.36, y: 0.99, frameIndex: 120)
        let out = PosePipeline.reportWithSelection(from: set, choice: choice)
        #expect(out.report.analysis.reps.isEmpty)
        #expect(out.report.analysis.warnings.contains(.insufficientData))
        expectSameAsExistingReport(set, choice: choice)
    }

    // MARK: properties

    @Test func isDeterministicAndIndependentOfCandidateOrder() {
        let people = [SyntheticCrowd.Person.bystander(), .squatter(hipKneeConfidence: nil)]
        let setA = crowd(people).candidateSet()
        let first = PosePipeline.reportWithSelection(from: setA)
        let second = PosePipeline.reportWithSelection(from: setA)
        #expect(first.report.analysis.reps.count == 3, "precondition")
        #expect(stable(first.report) == stable(second.report))
        #expect(first.selection == second.selection)
        let shuffled = PosePipeline.reportWithSelection(from: crowd(people, order: .shuffled(seed: 3)).candidateSet())
        #expect(shuffled.report.analysis == first.report.analysis)
        #expect(shuffled.selection.status == first.selection.status)
    }

    @Test func selectionAspectRatioMatchesThePortraitSet() {
        let c = SyntheticCrowd(people: [.squatter(hipKneeConfidence: nil)], frameCount: 200, fps: fps, aspect: 9.0 / 16.0)
        let set = c.candidateSet()
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(abs(out.selection.imageAspectRatio - 9.0 / 16.0) < 1e-9)
        expectSameAsExistingReport(set)
    }

    @Test func customAnalyzerIsHonoured() {
        let c = crowd([.squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let analyzer = SquatAnalyzer()
        let out = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        let plain = PosePipeline.report(from: set, choice: .automatic, analyzer: analyzer)
        #expect(out.report.analysis.reps.count == 3)
        #expect(stable(out.report) == stable(plain))
    }

    @Test func carriesOriginalStartTimeIntoDiagnostics() {
        var set = crowd([.squatter(hipKneeConfidence: nil)], frameCount: 120).candidateSet()
        set.originalStartTime = 4.5
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.report.diagnostics.originalStartTime == 4.5)
        #expect(out.report.diagnostics.frameCount == 120)
    }

    // MARK: equals debugReport for the same candidates

    @Test func analysisAndSelectionEqualDebugReportForTheSameSource() async throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)], order: .shuffled(seed: 4))
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frames, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        let debug = try await PosePipeline.debugReport(videoAt: url, candidateSource: source(c))
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.report.analysis.reps.count == 3, "precondition")
        #expect(out.report.analysis == debug.report.analysis)
        #expect(out.selection == debug.selection)
        #expect(stable(out.report).diagnostics.framesWithLegDetected == debug.report.diagnostics.framesWithLegDetected)
        #expect(out.report.diagnostics.frameCount == debug.report.diagnostics.frameCount)
    }

    @Test func ambiguousSceneAnalysisEqualsDebugReport() async throws {
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, scale: 0.9, hipKneeConfidence: nil)
        let c = crowd([a, b], frameCount: 200)
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: 200, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        let debug = try await PosePipeline.debugReport(videoAt: url, candidateSource: source(c))
        let out = PosePipeline.reportWithSelection(from: set)
        #expect(out.selection.status == .ambiguous, "precondition")
        #expect(out.report.analysis == debug.report.analysis)
        #expect(out.selection == debug.selection)
    }
}
