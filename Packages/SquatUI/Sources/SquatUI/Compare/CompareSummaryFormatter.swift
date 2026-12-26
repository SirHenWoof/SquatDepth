import SquatCore

/// The comparison's header and notes (C09).
public struct CompareSummaryPresentation: Sendable, Equatable {
    public struct Header: Sendable, Equatable {
        /// "Video A" / "Video B".
        public var name: String
        /// "3 reps".
        public var repsText: String
        /// "Depth met: 2", with the uncertain reps named when there are any.
        public var depthMetText: String

        public init(name: String, repsText: String, depthMetText: String) {
            self.name = name
            self.repsText = repsText
            self.depthMetText = depthMetText
        }
    }

    public var a: Header
    public var b: Header
    /// Always ends with `Copy.hipCreaseNote`.
    public var notes: [String]

    public init(a: Header, b: Header, notes: [String]) {
        self.a = a
        self.b = b
        self.notes = notes
    }
}

public enum CompareSummaryFormatter {
    /// Notes in order: front/rear view, low confidence, no reps, rep counts differ, hip-crease note (always).
    public static func present(a: AnalysisSession, b: AnalysisSession) -> CompareSummaryPresentation {
        let (left, right) = (a.report.analysis, b.report.analysis)
        var notes: [String] = []
        func note(_ text: (Bool, Bool) -> String, when applies: (AnalysisResult) -> Bool) {
            let sides = (applies(left), applies(right))
            if sides.0 || sides.1 { notes.append(text(sides.0, sides.1)) }
        }
        note(Copy.compareViewNote) { $0.warnings.contains(.frontViewSuspected) }
        note(Copy.compareLowConfidenceNote) { $0.warnings.contains(.lowOverallConfidence) }
        note(Copy.compareNoRepsNote) { $0.reps.isEmpty }
        if left.reps.count != right.reps.count { notes.append(Copy.compareRepCountsDiffer) }
        notes.append(Copy.hipCreaseNote)
        return CompareSummaryPresentation(
            a: header(Copy.compareVideoA, left), b: header(Copy.compareVideoB, right), notes: notes)
    }

    private static func header(_ name: String, _ analysis: AnalysisResult) -> CompareSummaryPresentation.Header {
        func count(_ verdict: DepthVerdict) -> Int { analysis.reps.filter { $0.verdict == verdict }.count }
        return CompareSummaryPresentation.Header(
            name: name, repsText: Copy.compareReps(analysis.reps.count),
            depthMetText: Copy.compareDepthMet(count(.pass), uncertain: count(.uncertain)))
    }
}
