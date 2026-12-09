import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: `.squatdiag` keeps the pass and the companion, and replay equals the live report.
/// FAILING FIRST: codec drops them (and the stub `analyze` does not reconcile).
@Suite("Mirror pass: .squatdiag")
struct MirrorDiagnosticsTests {
    private func mirroredFailSet() -> CandidateSet {
        MirrorScene.mirrored(MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.failDepth)]), plain: MirrorScene.nobody())
    }

    private func file(_ set: CandidateSet, choice: SubjectChoice = .automatic) -> (DiagnosticsFile, SubjectSelection) {
        let selection = SubjectSelection.select(from: set)
        return (DiagnosticsFile(
            appVersion: "1.0 (7)", choice: choice, analyzerConfiguration: SquatAnalyzer.Configuration(),
            selection: selection, candidates: set), selection)
    }

    @Test func roundTripKeepsThePassAndTheCompanion() throws {
        let (f, _) = file(mirroredFailSet())
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(f))
        #expect(back == f)
        #expect(back.candidates.pass == .mirrored)
        #expect(back.candidates.plainCandidates == f.candidates.plainCandidates)
    }

    @Test func roundTripOfAPlainFileIsUnchanged() throws {
        let (f, _) = file(MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth)]))
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(f))
        #expect(back == f)
        #expect(back.candidates.pass == .plain)
        #expect(back.candidates.plainCandidates == nil)
        #expect(DiagnosticsFile.currentFormatVersion == 1, "the container version stays 1")
    }

    @Test func replayOfADecodedMirroredFileEqualsTheLiveReport() throws {
        let set = mirroredFailSet()
        let live = PosePipeline.reportWithSelection(from: set, analyzer: SquatAnalyzer())
        try #require(live.report.analysis.reps.count == 3)
        #expect(live.report.analysis.reps.allSatisfy { $0.uncertaintyReason == .hipMayBeHidden }, "setup: live is reconciled")

        let (f, _) = file(set)
        let back = try DiagnosticsFileCodec.decode(try DiagnosticsFileCodec.encode(f))
        let replay = back.debugReport()
        #expect(replay.report.analysis == live.report.analysis)
        let rep = SquatAnalyzer(configuration: back.analyzerConfiguration)
        #expect(PosePipeline.reportWithSelection(from: back.candidates, analyzer: rep).report.analysis == live.report.analysis)
    }

    @Test func replayWithATrackOverrideReconcilesThatTrack() throws {
        let set = mirroredFailSet()
        let (f, selection) = file(set)
        let id = try #require(selection.autoChoice)
        let replay = f.debugReport(trackOverride: id)
        #expect(replay.report.analysis.reps.allSatisfy { $0.uncertaintyReason == .hipMayBeHidden })
    }
}
