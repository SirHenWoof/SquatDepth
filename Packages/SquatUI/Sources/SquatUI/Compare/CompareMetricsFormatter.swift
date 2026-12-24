import Foundation
import SquatCore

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
    /// One row per pair of 1-based rep numbers, in the order given. Cells are the single-video rows
    /// (`ResultsFormatter`), so labels, reasons, caveats and confidence are the same. A number with no such rep is a
    /// missing cell, and the row does not name it. `id` is made of the numbers given, so distinct pairs have distinct ids.
    public static func rows(
        a: AnalysisSession, b: AnalysisSession, pairs: [(a: Int?, b: Int?)]
    ) -> [CompareRowPresentation] {
        let left = Side(a), right = Side(b)
        return pairs.map { pair in
            let cellA = left.cell(pair.a), cellB = right.cell(pair.b)
            let title = Copy.compareRepPair(cellA?.row.repNumber, cellB?.row.repNumber)
            let angle = difference(degrees(cellA?.rep), degrees(cellB?.rep)).map(Copy.compareAngleDifference)
            let duration = difference(tenths(cellA?.rep), tenths(cellB?.rep)).map(Copy.compareDurationDifference(tenths:))
            return CompareRowPresentation(
                repA: cellA?.row.repNumber, repB: cellB?.row.repNumber,
                id: [pair.a, pair.b].map { $0.map(String.init) ?? "none" }.joined(separator: "/"),
                title: title, a: cellA?.row, b: cellB?.row, angleDifference: angle, durationDifference: duration,
                accessibilityLabel: CompareAccessibilityFormatter.row(
                    title: title, a: cellA?.row, b: cellB?.row, angleDifference: angle, durationDifference: duration))
        }
    }

    private struct Side {
        let rows: [ResultsPresentation.RepRow]
        let reps: [RepResult]

        init(_ session: AnalysisSession) {
            rows = ResultsFormatter.present(session).rows
            reps = session.report.analysis.reps
        }

        func cell(_ number: Int?) -> (row: ResultsPresentation.RepRow, rep: RepResult)? {
            guard let number, let index = rows.firstIndex(where: { $0.repNumber == number }), reps.indices.contains(index)
            else { return nil }
            return (rows[index], reps[index])
        }
    }

    // Each value is rounded the way its cell shows it before subtracting, so the difference always agrees with the
    // two numbers on screen (92.4 and 92.6 read 92 and 93, so the difference is +1, not 0).

    private static func degrees(_ rep: RepResult?) -> Int? {
        rep?.minHipKneeAnkleAngleDegrees.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
    }

    private static func tenths(_ rep: RepResult?) -> Int? {
        guard let duration = rep?.duration, duration.isFinite, let shown = Double(String(format: "%.1f", duration))
        else { return nil }
        return Int((shown * 10).rounded())
    }

    /// B minus A.
    private static func difference(_ a: Int?, _ b: Int?) -> Int? {
        guard let a, let b else { return nil }
        return b - a
    }
}
