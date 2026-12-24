import SwiftUI

/// Summary, notes and one button per rep pair (C19).
/// Contract: Tests/SquatUITests/CompareViewTests.swift. COMPILE-ONLY STUB.
///
/// - Verdicts are symbol plus text. Video A's cell comes first; `stacked` puts B under A instead of beside it.
/// - Each row is one button and one VoiceOver element: the presentation's `accessibilityLabel`, hint
///   `Copy.compareRowHint`.
struct CompareTableView: View {
    struct Cell: Sendable, Equatable {
        /// "Video A" / "Video B".
        var name: String
        /// The verdict text; "n/a" when this video has no rep in the row.
        var verdictLabel: String
        var symbol: String?
        /// In order: view caveat?, uncertain reason?, knee angle, bottom time, duration, confidence. Empty when
        /// there is no rep.
        var lines: [String]
    }

    let summary: CompareSummaryPresentation
    let rows: [CompareRowPresentation]
    let stacked: Bool
    var onSelect: (CompareRowPresentation) -> Void

    init(
        summary: CompareSummaryPresentation, rows: [CompareRowPresentation], stacked: Bool,
        onSelect: @escaping (CompareRowPresentation) -> Void
    ) {
        self.summary = summary
        self.rows = rows
        self.stacked = stacked
        self.onSelect = onSelect
    }

    /// Video A's cell, then Video B's.
    func cells(for row: CompareRowPresentation) -> [Cell] { [] }
    /// `Copy.compareDifferenceLabel`, then "Knee angle: ..." and "Duration: ..." for the differences that exist;
    /// empty when neither does.
    func differenceLines(for row: CompareRowPresentation) -> [String] { [] }
    func select(_ row: CompareRowPresentation) {}

    var body: some View { EmptyView() }
}
