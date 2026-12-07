import Foundation
import Testing
@testable import SquatUI

@Suite("PhaseReducer")
struct PhaseReducerTests {
    let session = Fixtures.session()
    /// A distinct session (different URL and an ambiguous selection) so `returnTo` is observable.
    let other = Fixtures.session(url: URL(fileURLWithPath: "/fake/imports/other.mov"), status: .ambiguous)

    /// `.choosingPerson` reached from an ambiguous run, and from results ("Change person").
    var choosingFromAmbiguous: Phase { .choosingPerson(other, returnTo: nil) }
    var choosingFromResults: Phase { .choosingPerson(other, returnTo: session) }

    // MARK: Valid transitions

    @Test func startedImportingFromEveryPhaseGoesToImporting() {
        let all: [Phase] = [
            .idle, .importing, .processing(progress: 0.5), .results(session), .failed(.unreadable), .cancelled,
            choosingFromAmbiguous, choosingFromResults,
        ]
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
        let phases: [Phase] = [
            .idle, .importing, .results(session), .failed(.unexpected), .cancelled, choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .progress(0.5)) == phase, "from \(phase)")
        }
    }

    @Test func importedOutsideImportingIsIgnored() {
        let phases: [Phase] = [
            .idle, .processing(progress: 0.2), .results(session), .failed(.unexpected), .cancelled,
            choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .imported) == phase, "from \(phase)")
        }
    }

    /// `.choosingPerson` is deliberately absent: `finished` is valid there too (P4).
    @Test func finishedOutsideProcessingOrChoosingIsIgnored() {
        let phases: [Phase] = [.idle, .importing, .results(session), .failed(.unexpected), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .finished(session)) == phase, "from \(phase)")
        }
    }

    @Test func lateFailureOrCancelAfterTerminalPhaseIsIgnored() {
        let terminal: [Phase] = [
            .idle, .results(session), .failed(.unexpected), .cancelled, choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in terminal {
            #expect(PhaseReducer.reduce(phase, event: .failed(.unreadable)) == phase, "failed from \(phase)")
            #expect(PhaseReducer.reduce(phase, event: .cancelled) == phase, "cancelled from \(phase)")
        }
    }

    // MARK: Reset

    @Test func resetFromTerminalStatesGoesIdle() {
        let phases: [Phase] = [
            .idle, .results(session), .failed(.noVideoTrack), .cancelled, choosingFromAmbiguous, choosingFromResults,
        ]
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

    // MARK: Choosing a person (M5 P4)

    @Test func needsPersonChoiceFromProcessingGoesToChoosingWithNoReturn() {
        #expect(PhaseReducer.reduce(.processing(progress: 1), event: .needsPersonChoice(other)) == .choosingPerson(other, returnTo: nil))
        #expect(PhaseReducer.reduce(.processing(progress: 0.2), event: .needsPersonChoice(other)) == .choosingPerson(other, returnTo: nil))
    }

    @Test func changePersonFromResultsReturnsToThatSession() {
        #expect(PhaseReducer.reduce(.results(session), event: .changePerson) == .choosingPerson(session, returnTo: session))
    }

    @Test func finishedFromChoosingPersonGoesToResultsWithTheNewSession() {
        #expect(PhaseReducer.reduce(choosingFromAmbiguous, event: .finished(session)) == .results(session))
        let chosen = Fixtures.session(url: URL(fileURLWithPath: "/fake/imports/chosen.mov"), choice: .track(1))
        #expect(PhaseReducer.reduce(choosingFromResults, event: .finished(chosen)) == .results(chosen))
    }

    @Test func dismissChoiceFromAmbiguousShowsTheAmbiguousSession() {
        #expect(PhaseReducer.reduce(choosingFromAmbiguous, event: .dismissChoice) == .results(other))
    }

    @Test func dismissChoiceFromResultsRestoresThePreviousResults() {
        #expect(PhaseReducer.reduce(choosingFromResults, event: .dismissChoice) == .results(session))
    }

    @Test func resetFromChoosingPersonGoesIdle() {
        #expect(PhaseReducer.reduce(choosingFromAmbiguous, event: .reset) == .idle)
        #expect(PhaseReducer.reduce(choosingFromResults, event: .reset) == .idle)
    }

    @Test func progressCancelledAndFailedAreIgnoredWhileChoosing() {
        for phase in [choosingFromAmbiguous, choosingFromResults] {
            #expect(PhaseReducer.reduce(phase, event: .progress(0.5)) == phase, "progress from \(phase)")
            #expect(PhaseReducer.reduce(phase, event: .cancelled) == phase, "cancelled from \(phase)")
            #expect(PhaseReducer.reduce(phase, event: .failed(.unreadable)) == phase, "failed from \(phase)")
            #expect(PhaseReducer.reduce(phase, event: .imported) == phase, "imported from \(phase)")
        }
    }

    @Test func startedImportingFromChoosingPersonBehavesAsFromResults() {
        #expect(PhaseReducer.reduce(choosingFromAmbiguous, event: .startedImporting)
            == PhaseReducer.reduce(.results(session), event: .startedImporting))
        #expect(PhaseReducer.reduce(choosingFromResults, event: .startedImporting) == .importing)
    }

    @Test func needsPersonChoiceOutsideProcessingIsIgnored() {
        let phases: [Phase] = [
            .idle, .importing, .results(session), .failed(.unexpected), .cancelled, choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .needsPersonChoice(session)) == phase, "from \(phase)")
        }
    }

    @Test func changePersonOutsideResultsIsIgnored() {
        let phases: [Phase] = [
            .idle, .importing, .processing(progress: 0.4), .failed(.unexpected), .cancelled,
            choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .changePerson) == phase, "from \(phase)")
        }
    }

    @Test func dismissChoiceOutsideChoosingPersonIsIgnored() {
        let phases: [Phase] = [.idle, .importing, .processing(progress: 0.4), .results(session), .failed(.unexpected), .cancelled]
        for phase in phases {
            #expect(PhaseReducer.reduce(phase, event: .dismissChoice) == phase, "from \(phase)")
        }
    }

    @Test func changeThenDismissIsARoundTrip() {
        var phase = Phase.results(session)
        phase = PhaseReducer.reduce(phase, event: .changePerson)
        #expect(phase == .choosingPerson(session, returnTo: session))
        phase = PhaseReducer.reduce(phase, event: .dismissChoice)
        #expect(phase == .results(session))
    }

    @Test func ambiguousPathThroughTheReducer() {
        var phase = Phase.idle
        for event: PhaseEvent in [.startedImporting, .imported, .progress(1), .needsPersonChoice(other)] {
            phase = PhaseReducer.reduce(phase, event: event)
        }
        #expect(phase == .choosingPerson(other, returnTo: nil))
        phase = PhaseReducer.reduce(phase, event: .finished(session))
        #expect(phase == .results(session))
    }

    /// Totality: every (phase, event) pair not in the valid-transition table leaves the phase unchanged.
    @Test func everyPairOutsideTheTableIsUnchanged() {
        let phases: [Phase] = [
            .idle, .importing, .processing(progress: 0.5), .results(session), .failed(.unreadable), .cancelled,
            choosingFromAmbiguous, choosingFromResults,
        ]
        let events: [PhaseEvent] = [
            .startedImporting, .imported, .progress(0.7), .finished(session), .failed(.unexpected), .cancelled, .reset,
            .needsPersonChoice(other), .changePerson, .dismissChoice,
        ]
        func expected(_ phase: Phase, _ event: PhaseEvent) -> Phase {
            switch (phase, event) {
            case (_, .startedImporting): return .importing
            case (.importing, .imported): return .processing(progress: 0)
            case (.processing, .progress(let v)): return .processing(progress: v)  // 0.5 -> 0.7
            case (.processing, .finished(let s)), (.choosingPerson, .finished(let s)): return .results(s)
            case (.importing, .failed(let f)), (.processing, .failed(let f)): return .failed(f)
            case (.importing, .cancelled), (.processing, .cancelled): return .cancelled
            case (.idle, .reset), (.results, .reset), (.failed, .reset), (.cancelled, .reset), (.choosingPerson, .reset):
                return .idle
            case (.processing, .needsPersonChoice(let s)): return .choosingPerson(s, returnTo: nil)
            case (.results(let s), .changePerson): return .choosingPerson(s, returnTo: s)
            case (.choosingPerson(let s, let r), .dismissChoice): return .results(r ?? s)
            default: return phase
            }
        }
        for phase in phases {
            for event in events {
                #expect(PhaseReducer.reduce(phase, event: event) == expected(phase, event), "\(event) from \(phase)")
            }
        }
    }

    // MARK: isBusy

    @Test func choosingPersonIsNotBusy() {
        #expect(!choosingFromAmbiguous.isBusy)
        #expect(!choosingFromResults.isBusy)
    }

    @Test func busyOnlyWhileImportingOrProcessing() {
        let busy: [Phase] = [.importing, .processing(progress: 0.3)]
        let idle: [Phase] = [.idle, .results(session), .failed(.unexpected), .cancelled, choosingFromAmbiguous, choosingFromResults]
        for phase in busy { #expect(phase.isBusy, "\(phase)") }
        for phase in idle { #expect(!phase.isBusy, "\(phase)") }
    }

    // MARK: Interrupted / retried (T1.5, T1.6)

    @Test func interruptedFromImportingAndProcessing() {
        #expect(PhaseReducer.reduce(.importing, event: .interrupted) == .interrupted)
        #expect(PhaseReducer.reduce(.processing(progress: 0.3), event: .interrupted) == .interrupted)
    }

    @Test func interruptedIsIgnoredElsewhere() {
        let others: [Phase] = [
            .idle, .results(session), .failed(.unreadable), .cancelled, .interrupted, choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in others {
            #expect(PhaseReducer.reduce(phase, event: .interrupted) == phase, "from \(phase)")
        }
    }

    @Test func retriedFromCancelledAndInterruptedGoesToProcessingAtZero() {
        #expect(PhaseReducer.reduce(.cancelled, event: .retried) == .processing(progress: 0))
        #expect(PhaseReducer.reduce(.interrupted, event: .retried) == .processing(progress: 0))
    }

    @Test func retriedIsIgnoredElsewhere() {
        let others: [Phase] = [
            .idle, .importing, .processing(progress: 0.4), .results(session), .failed(.unreadable),
            choosingFromAmbiguous, choosingFromResults,
        ]
        for phase in others {
            #expect(PhaseReducer.reduce(phase, event: .retried) == phase, "from \(phase)")
        }
    }

    @Test func interruptedAcceptsResetAndNewImport() {
        #expect(PhaseReducer.reduce(.interrupted, event: .reset) == .idle)
        #expect(PhaseReducer.reduce(.interrupted, event: .startedImporting) == .importing)
    }

    @Test func interruptedIgnoresEveryOtherEvent() {
        let events: [PhaseEvent] = [
            .imported, .progress(0.5), .finished(session), .failed(.unreadable), .cancelled, .needsPersonChoice(session),
            .changePerson, .dismissChoice,
        ]
        for event in events {
            #expect(PhaseReducer.reduce(.interrupted, event: event) == .interrupted, "event \(event)")
        }
    }

    @Test func interruptedIsNotBusy() {
        #expect(!Phase.interrupted.isBusy)
    }
}
