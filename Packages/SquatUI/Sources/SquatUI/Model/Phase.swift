/// Where the import-and-analyze flow currently is. Drives the root view.
///
/// Transitions happen only through `PhaseReducer.reduce(_:event:)`.
public enum Phase: Sendable, Equatable {
    /// Nothing selected yet (or reset).
    case idle
    /// The chosen video is being copied into the app workspace ("Preparing video...").
    case importing
    /// Stage 1 (Vision) is running. `progress` is in 0...1 and never decreases within one run.
    /// At 1.0 the UI shows an indeterminate "Analyzing..." (stages 2-3 report no progress).
    case processing(progress: Double)
    /// Finished; the session is retained for results (and later playback / re-selection).
    case results(AnalysisSession)
    /// Ended with an error; see `AnalysisFailure`.
    case failed(AnalysisFailure)
    /// The user cancelled (importing or processing).
    case cancelled
}

/// Inputs to the pure phase state machine.
public enum PhaseEvent: Sendable, Equatable {
    /// A new import began. Valid from EVERY phase (a second import supersedes the first) -> `.importing`.
    case startedImporting
    /// The copy finished. Valid only from `.importing` -> `.processing(progress: 0)`.
    case imported
    /// Stage-1 progress. Valid only from `.processing`; clamped to 0...1 (NaN ignored); never lowers
    /// the current progress.
    case progress(Double)
    /// Analysis finished. Valid only from `.processing` -> `.results`.
    case finished(AnalysisSession)
    /// An error ended the run. Valid from `.importing` and `.processing` -> `.failed`.
    case failed(AnalysisFailure)
    /// Cancellation. Valid from `.importing` and `.processing` -> `.cancelled`.
    case cancelled
    /// Back to `.idle`. Valid from `.idle`, `.results`, `.failed`, `.cancelled`; IGNORED while
    /// `.importing`/`.processing` (cancel first).
    case reset
}

/// Pure, total phase transition function. Invalid (phase, event) pairs return the phase unchanged.
public enum PhaseReducer {
    /// - Returns: the next phase.
    public static func reduce(_ phase: Phase, event: PhaseEvent) -> Phase {
        switch (phase, event) {
        case (_, .startedImporting):
            return .importing
        case (.importing, .imported):
            return .processing(progress: 0)
        case let (.processing(current), .progress(value)):
            guard !value.isNaN else { return phase }
            return .processing(progress: max(current, min(max(value, 0), 1)))
        case (.processing, .finished(let session)):
            return .results(session)
        case (.importing, .failed(let failure)), (.processing, .failed(let failure)):
            return .failed(failure)
        case (.importing, .cancelled), (.processing, .cancelled):
            return .cancelled
        case (.idle, .reset), (.results, .reset), (.failed, .reset), (.cancelled, .reset):
            return .idle
        default:
            return phase
        }
    }
}
