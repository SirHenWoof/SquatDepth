import Testing
@testable import SquatUI

/// Compile-time guards: these fail to BUILD (Swift 6 strict concurrency) if a type stops being Sendable.
private func requireSendable<T: Sendable>(_: T.Type) {}

@Suite("Sendability")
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

    @Test func sessionAndPhaseCrossTaskBoundaries() async {
        let session = Fixtures.session()
        let phase = Phase.results(session)
        let echoed = await Task.detached { phase }.value
        #expect(echoed == phase)
        let failure = await Task.detached { AnalysisFailure.unreadable }.value
        #expect(failure == .unreadable)
    }
}
