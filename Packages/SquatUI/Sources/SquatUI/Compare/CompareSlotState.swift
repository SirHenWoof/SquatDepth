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

    /// Stub (tests first). `isWaiting` is ignored outside `.processing`.
    static func make(phase: Phase, isWaiting: Bool, canRetry: Bool) -> CompareSlotState {
        .empty
    }
}
