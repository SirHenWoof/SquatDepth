/// One table row: a rep of A beside a rep of B; nil where that side has none.
struct CompareRepPair: Sendable, Equatable {
    var a: Int?
    var b: Int?
}

enum CompareRepPairing {
    /// Rep numbers are 1...count; the offset `a - b` comes from `.reps` (0 for `.starts`).
    /// Chronological, every rep exactly once.
    static func pairs(countA: Int, countB: Int, alignment: CompareAlignment) -> [CompareRepPair] {
        let offset = switch alignment {
        case .starts: 0
        case let .reps(a, b): a - b
        }
        var rows: [CompareRepPair] = []
        var a = 1
        var b = 1
        // Merge the two lists on A's numbering, where rep b sits at `b + offset`.
        while a <= countA || b <= countB {
            let takesA = a <= countA && (b > countB || a <= b + offset)
            let takesB = b <= countB && (a > countA || b + offset <= a)
            rows.append(CompareRepPair(a: takesA ? a : nil, b: takesB ? b : nil))
            if takesA { a += 1 }
            if takesB { b += 1 }
        }
        return rows
    }
}
