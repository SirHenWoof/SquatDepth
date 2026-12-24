/// The comparison's header and notes (C09).
public struct CompareSummaryPresentation: Sendable, Equatable {
    public struct Header: Sendable, Equatable {
        public var name: String
        public var repsText: String
        public var depthMetText: String

        public init(name: String, repsText: String, depthMetText: String) {
            self.name = name
            self.repsText = repsText
            self.depthMetText = depthMetText
        }
    }

    public var a: Header
    public var b: Header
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
        let empty = CompareSummaryPresentation.Header(name: "", repsText: "", depthMetText: "")  // TEST STUB
        return CompareSummaryPresentation(a: empty, b: empty, notes: [])
    }
}
