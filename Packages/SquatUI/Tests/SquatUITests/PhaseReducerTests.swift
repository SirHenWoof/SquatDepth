import Testing
@testable import SquatUI

@Suite("PhaseReducer")
struct PhaseReducerTests {
    let session = Fixtures.session()

    // MARK: Valid transitions

    @Test func startedImportingFromEveryPhaseGoesToImporting() {
        let all: [Phase] = [.idle, .importing, .processing(progress: 0.5), .results(session), .failed(.unreadable), .cancelled]
        for phase in all {
            #expect(PhaseReducer.reduce(phase, event: .startedImporting) == .importing, "from \(phase)")
        }
    }

    @Test func importedMovesToProcessingAtZero() {
        #expect(PhaseReducer.reduce(.importing, event: .imported) == .processing(progress: 0))
    }

    @Test func progressUpdatesProcessing() {
        #expect(PhaseReducer.reduce(.processing(progress: 0), event: .progress(0.4)) == .processing(progress: 0.4))
    }

    @Test func finishedMovesToResultsRetainingTheSession() {
        let next = PhaseReducer.reduce(.processing(progress: 1), event: .finished(session))
        #expect(next == .results(session))
    }

    @Test func failedFromImportingAndProcessing() {
        #expect(PhaseReducer.reduce(.importing, event: .failed(.couldNotImport)) == .failed(.couldNotImport))
        #expect(PhaseReducer.reduce(.processing(progress: 0.3), event: .failed(.unreadable)) == .failed(.unreadable))
    }

    @Test func cancelledFromImportingAndProcessing() {
        #expect(PhaseReducer.reduce(.importing, event: .cancelled) == .cancelled)
        #expect(PhaseReducer.reduce(.processing(progress: 0.3), event: .cancelled) == .cancelled)
    }

    // MARK: Progress rules

    @Test(arguments: [(-0.5, 0.0), (0.0, 0.0), (0.25, 0.25), (1.0, 1.0), (1.7, 1.0), (Double.infinity, 1.0)])
    func progressIsClampedToUnitRange(input: Double, expected: Double) {
        #expect(PhaseReducer.reduce(.processing(progress: 0), event: .progress(input)) == .processing(progress: expected))
    }

    @Test func progressNeverDecreases() {
        #expect(PhaseReducer.reduce(.processing(progress: 0.6), event: .progress(0.4)) == .processing(progress: 0.6))
        #expect(PhaseReducer.reduce(.processing(progress: 0.6), event: .progress(0.6)) == .processing(progress: 0.6))
    }

    @Test func nanProgressIsIgnored() {
        #expect(PhaseReducer.reduce(.processing(progress: 0.6), event: .progress(.nan)) == .processing(progress: 0.6))
    }

    @Test func progressSequenceIsMonotonicAndBounded() {
        var phase = Phase.processing(progress: 0)
        var last = 0.0
        for value in [0.1, 0.05, 0.5, -1, 0.5, 2, 0.9] {
            phase = PhaseReducer.reduce(phase, event: .progress(value))
            let p = phase.progressValue ?? -1
            #expect(p >= last && p <= 1)
            last = p
        }
    }

    // MARK: Invalid transitions are ignored

    @Test func progressOutsideProcessingIsIgnored() {
        let phases: [Phase] = [.idle, .importing, .results(session), .failed(.unexpected), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .progress(0.5)) == phase, "from \(phase)")
        }
    }

    @Test func importedOutsideImportingIsIgnored() {
        let phases: [Phase] = [.idle, .processing(progress: 0.2), .results(session), .failed(.unexpected), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .imported) == phase, "from \(phase)")
        }
    }

    @Test func finishedOutsideProcessingIsIgnored() {
        let phases: [Phase] = [.idle, .importing, .results(session), .failed(.unexpected), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .finished(session)) == phase, "from \(phase)")
        }
    }

    @Test func lateFailureOrCancelAfterTerminalPhaseIsIgnored() {
        let terminal: [Phase] = [.idle, .results(session), .failed(.unexpected), .cancelled]
        for phase in terminal {
            #expect(PhaseReducer.reduce(phase, event: .failed(.unreadable)) == phase, "failed from \(phase)")
            #expect(PhaseReducer.reduce(phase, event: .cancelled) == phase, "cancelled from \(phase)")
        }
    }

    // MARK: Reset

    @Test func resetFromTerminalStatesGoesIdle() {
        let phases: [Phase] = [.idle, .results(session), .failed(.noVideoTrack), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .reset) == .idle, "from \(phase)")
        }
    }

    @Test func resetWhileInFlightIsIgnored() {
        #expect(PhaseReducer.reduce(.importing, event: .reset) == .importing)
        #expect(PhaseReducer.reduce(.processing(progress: 0.3), event: .reset) == .processing(progress: 0.3))
    }

    @Test func fullHappyPathThroughTheReducer() {
        var phase = Phase.idle
        for event: PhaseEvent in [.startedImporting, .imported, .progress(0.5), .progress(1), .finished(session)] {
            phase = PhaseReducer.reduce(phase, event: event)
        }
        #expect(phase == .results(session))
    }
}
