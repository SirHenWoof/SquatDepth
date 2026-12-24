/// One table row: a rep of A beside a rep of B; nil where that side has none.
struct CompareRepPair: Sendable, Equatable {
    var a: Int?
    var b: Int?
}

enum CompareRepPairing {
    /// Stub (tests first). Rep numbers are 1...count; the offset `a - b` comes from `.reps` (0 for `.starts`).
    /// Chronological, every rep exactly once.
    static func pairs(countA: Int, countB: Int, alignment: CompareAlignment) -> [CompareRepPair] {
        []
    }
}
