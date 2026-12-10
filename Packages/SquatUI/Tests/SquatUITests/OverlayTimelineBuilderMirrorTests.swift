import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Mirror-pass T3: the overlay builder must go through the one shared `PosePipeline.analyze(frames:set:analyzer:)`.
// When a mirrored fail was reconciled to `.uncertain/.hipMayBeHidden` in the session's report, a builder that
// re-ran the raw analyzer would see `.fail`, disagree, and return `.mismatch` (no overlay).
// FAILING FIRST: the builder still calls `analyzeWithTrace` directly and the stub `analyze` does not reconcile.

private func mirroredSession(depth: Double, plain: ((CandidateSet) -> [[PersonDetection]])? = nil) -> AnalysisSession {
    var lifter = SyntheticLifter()
    lifter.depths = [depth, depth]
    var set = SyntheticScene.candidates([lifter])
    set.pass = .mirrored
    set.plainCandidates = plain?(set) ?? Array(repeating: [], count: set.times.count)
    return SyntheticScene.session(set)
}

@Suite("Overlay builder: mirrored sets")
struct OverlayBuilderMirrorTests {
    @Test func aReconciledRepBuildsReadyNotMismatch() {
        let session = mirroredSession(depth: -0.25)
        let reps = session.report.analysis.reps
        #expect(!reps.isEmpty)
        #expect(reps.allSatisfy { $0.verdict == .uncertain && $0.uncertaintyReason == .hipMayBeHidden },
                "setup: the report is reconciled (mirrored fail, no plain evidence)")
        let result = OverlayTimelineBuilder.build(session: session)
        guard case .ready(let timeline) = result else {
            Issue.record("expected .ready, got \(result)")
            return
        }
        #expect(timeline.frames.count == session.candidates.times.count)
        #expect(!timeline.markers.isEmpty, "the reconciled reps still get markers")
    }

    @Test func aMirroredPassBuildsReady() {
        let session = mirroredSession(depth: 0.4)
        #expect(session.report.analysis.reps.allSatisfy { $0.verdict == .pass })
        guard case .ready = OverlayTimelineBuilder.build(session: session) else {
            Issue.record("expected .ready")
            return
        }
    }

    @Test func aConfirmedMirroredFailBuildsReadyAndStaysAFail() {
        let session = mirroredSession(depth: -0.25) { $0.candidates }  // plain saw exactly the same people
        #expect(session.report.analysis.reps.allSatisfy { $0.verdict == .fail })
        guard case .ready = OverlayTimelineBuilder.build(session: session) else {
            Issue.record("expected .ready")
            return
        }
    }
}
