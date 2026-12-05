import Foundation
import SquatCore
import Testing
@testable import SquatUI

// NEW (review FAIL): `OverlayTimelineBuilder.build(session:)` checks `Task.isCancelled` periodically (e.g.
// every 256 frames) and returns `.cancelled` promptly, so a superseded build stops doing work.

@Suite("Overlay builder: cancellation", .timeLimit(.minutes(1)))
struct OverlayBuildCancellationTests {
    /// 20 reps (~74 s at 30 fps, ~2,200 frames): well past several 256-frame checkpoints.
    static let longSession: AnalysisSession = {
        var l = SyntheticLifter()
        l.depths = Array(repeating: 0.4, count: 20)
        return SyntheticScene.session(SyntheticScene.candidates([l]))
    }()

    @Test func theLongSessionBuildsWhenNotCancelled() async {
        let session = Self.longSession
        #expect(session.candidates.times.count > 2_000, "fixture: \(session.candidates.times.count) frames")
        let result = await Task.detached { OverlayTimelineBuilder.build(session: session) }.value
        guard case .ready(let t) = result else { Issue.record("expected .ready, got \(result)"); return }
        #expect(t.frames.count == session.candidates.times.count)
    }

    @Test func aBuildInACancelledTaskReturnsCancelled() async {
        let session = Self.longSession
        let result = await Task.detached { () -> OverlayBuildResult in
            withUnsafeCurrentTask { $0?.cancel() }
            precondition(Task.isCancelled)
            return OverlayTimelineBuilder.build(session: session)
        }.value
        #expect(result == .cancelled, "a cancelled build must return .cancelled, got \(result == .mismatch ? "mismatch" : "ready")")
    }

    @Test func aCancelledResultIsDistinctFromTheOthers() {
        #expect(OverlayBuildResult.cancelled != .mismatch)
        #expect(OverlayBuildResult.cancelled != .ready(OverlayTimeline(frames: [], markers: [], timeOffset: 0)))
    }
}
