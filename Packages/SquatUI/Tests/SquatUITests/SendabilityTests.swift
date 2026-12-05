import Testing
@testable import SquatUI

/// Compile-time guards: these fail to BUILD (Swift 6 strict concurrency) if a type stops being Sendable.
private func requireSendable<T: Sendable>(_: T.Type) {}

@Suite("Sendability", .timeLimit(.minutes(1)))
struct SendabilityTests {
    @Test func publicValueTypesAreSendable() {
        requireSendable(AnalysisSession.self)
        requireSendable(AnalysisFailure.self)
        requireSendable(Phase.self)
        requireSendable(PhaseEvent.self)
        requireSendable(ResultsPresentation.self)
        requireSendable(ResultsPresentation.RepRow.self)
        requireSendable((any VideoAnalyzing).self)
        requireSendable((any VideoImporting).self)
    }

    @Test func overlayTypesAreSendable() {
        // Milestone 4 (D1/D2): the internal overlay model and the builder cross from a background task.
        requireSendable(NormalizedPoint.self)
        requireSendable(OverlaySegment.self)
        requireSendable(OverlayJoint.self)
        requireSendable(OverlayFrame.self)
        requireSendable(RepMarker.self)
        requireSendable(RepMarker.Kind.self)
        requireSendable(OverlayTimeline.self)
        requireSendable(OverlayBuildResult.self)
        requireSendable(OverlayTimelineBuilder.self)
        requireSendable(OverlayPresentation.self)
        requireSendable(OverlayPresentation.Marker.self)
    }

    @Test func overlayBuilderRunsDetached() async {
        // Compiles only if build(session:) is nonisolated and its result Sendable.
        let session = Fixtures.session()
        let result = await Task.detached { OverlayTimelineBuilder.build(session: session) }.value
        #expect(result == OverlayTimelineBuilder.build(session: session))
    }

    @Test func sessionAndPhaseCrossTaskBoundaries() async {
        let session = Fixtures.session()
        let phase = Phase.results(session)
        let echoed = await Task.detached { phase }.value
        #expect(echoed == phase)
        let failure = await Task.detached { AnalysisFailure.unreadable }.value
        #expect(failure == .unreadable)
    }
}
