/// One rep pair of the comparison table (C08).
public struct CompareRowPresentation: Sendable, Equatable, Identifiable {
    public var repA: Int?
    public var repB: Int?
    public var id: String
    public var title: String
    public var a: ResultsPresentation.RepRow?
    public var b: ResultsPresentation.RepRow?
    /// B minus A, signed; nil when a side or a value is missing.
    public var angleDifference: String?
    /// B minus A, signed; nil when a side or a value is missing.
    public var durationDifference: String?
    public var accessibilityLabel: String

    public init(
        repA: Int?, repB: Int?, id: String, title: String, a: ResultsPresentation.RepRow?,
        b: ResultsPresentation.RepRow?, angleDifference: String?, durationDifference: String?,
        accessibilityLabel: String
    ) {
        self.repA = repA
        self.repB = repB
        self.id = id
        self.title = title
        self.a = a
        self.b = b
        self.angleDifference = angleDifference
        self.durationDifference = durationDifference
        self.accessibilityLabel = accessibilityLabel
    }
}

public enum CompareMetricsFormatter {
    /// One row per pair of 1-based rep numbers, in the order given.
    public static func rows(
        a: AnalysisSession, b: AnalysisSession, pairs: [(a: Int?, b: Int?)]
    ) -> [CompareRowPresentation] {
        []  // TEST STUB
    }
}
