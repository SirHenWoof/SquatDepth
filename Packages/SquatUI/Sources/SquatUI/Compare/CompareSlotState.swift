/// One of the two compared videos.
enum CompareSide: Sendable, CaseIterable {
    case a, b
}

/// What one side of the comparison is doing.
enum CompareSlotState: Sendable, Equatable {
    case empty
    case preparing
    /// Queued behind the other side's analysis.
    case waiting
    case analyzing(Double)
    case choosingPerson
    case ready
    case failed(AnalysisFailure)
    case cancelled(canRetry: Bool)
    case interrupted(canRetry: Bool)

    /// `isWaiting` is ignored outside `.processing`, `canRetry` outside `.cancelled` and `.interrupted`.
    static func make(phase: Phase, isWaiting: Bool, canRetry: Bool) -> CompareSlotState {
        switch phase {
        case .idle: .empty
        case .importing: .preparing
        case .processing(let progress): isWaiting ? .waiting : .analyzing(progress)
        case .choosingPerson: .choosingPerson
        case .results: .ready
        case .failed(let failure): .failed(failure)
        case .cancelled: .cancelled(canRetry: canRetry)
        case .interrupted: .interrupted(canRetry: canRetry)
        }
    }
}
