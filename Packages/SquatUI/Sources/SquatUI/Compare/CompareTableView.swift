import SwiftUI

/// Summary, notes and one button per rep pair (C19).
/// Contract: Tests/SquatUITests/CompareViewTests.swift.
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
    func cells(for row: CompareRowPresentation) -> [Cell] {
        [Self.cell(Copy.compareVideoA, row.a), Self.cell(Copy.compareVideoB, row.b)]
    }

    private static func cell(_ name: String, _ rep: ResultsPresentation.RepRow?) -> Cell {
        guard let rep else { return Cell(name: name, verdictLabel: Copy.compareNotAvailable, symbol: nil, lines: []) }
        return Cell(
            name: name, verdictLabel: rep.verdictLabel, symbol: rep.verdictSymbol,
            lines: [
                rep.viewCaveat, rep.uncertainReason, rep.angleText, rep.bottomTimeText, rep.durationText,
                rep.confidenceText,
            ].compactMap { $0 })
    }

    /// `Copy.compareDifferenceLabel`, then "Knee angle: ..." and "Duration: ..." for the differences that exist;
    /// empty when neither does.
    func differenceLines(for row: CompareRowPresentation) -> [String] {
        let lines = [
            row.angleDifference.map { Copy.compareLabelled(Copy.compareKneeAngle, $0) },
            row.durationDifference.map { Copy.compareLabelled(Copy.compareDuration, $0) },
        ].compactMap { $0 }
        return lines.isEmpty ? [] : [Copy.compareDifferenceLabel] + lines
    }

    func select(_ row: CompareRowPresentation) { onSelect(row) }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            columns {
                header(summary.a)
                header(summary.b)
            }
            ForEach(summary.notes, id: \.self) { note in
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(note == Copy.hipCreaseNote ? .secondary : .primary)
            }
            ForEach(rows) { row in
                Button { select(row) } label: { label(for: row) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityHint(Copy.compareRowHint)
                    .accessibilityInputLabels([row.title])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Two equal columns, or one under the other when `stacked`.
    private func columns(@ViewBuilder _ content: () -> some View) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: CompareLayout.spacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: CompareLayout.spacing))
        return layout { content() }
    }

    private func header(_ header: CompareSummaryPresentation.Header) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(header.name).font(.headline)
            Text(header.repsText)
            Text(header.depthMetText)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func label(for row: CompareRowPresentation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title).font(.headline)
                Spacer(minLength: 8)
                Image(systemName: "play.rectangle").foregroundStyle(.tint)
            }
            columns {
                ForEach(cells(for: row), id: \.name) { cellView($0) }
            }
            let differences = differenceLines(for: row)
            if !differences.isEmpty {
                lines(differences).font(.subheadline)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: CompareLayout.minimumTarget, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private func cellView(_ cell: Cell) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(cell.name).font(.caption.weight(.semibold))
            if let symbol = cell.symbol {
                Label(cell.verdictLabel, systemImage: symbol)
                    .font(.subheadline.bold())
                    .foregroundStyle(RepTimelineStrip.tint(forSymbol: symbol))
            } else {
                Text(cell.verdictLabel).font(.subheadline)
            }
            lines(cell.lines)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lines(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { line in
                if line == Copy.viewCaveat {
                    Label(line, systemImage: Copy.symbolViewCaveat)
                } else {
                    Text(line)
                }
            }
        }
    }
}
