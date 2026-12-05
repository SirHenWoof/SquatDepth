import SwiftUI

/// One rep. The verdict is always symbol + text (colour only reinforces it), the whole row is a single
/// VoiceOver element using the formatter's string, and the header stacks vertically when the text is too
/// large to sit beside the badge.
struct RepRowView: View {
    let row: ResultsPresentation.RepRow

    private var verdictColor: Color {
        switch row.verdictSymbol {
        case Copy.symbolPass: .green
        case Copy.symbolFail: .red
        default: .orange
        }
    }

    private var title: some View {
        Text(Copy.repLabel(row.repNumber)).font(.headline)
    }

    @ViewBuilder private var badge: some View {
        if row.showsVerdictBadge, let symbol = row.verdictSymbol {
            Label(row.verdictLabel, systemImage: symbol)
                .font(.subheadline.bold())
                .foregroundStyle(verdictColor)
        } else {
            Text(row.verdictLabel)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 12)
                    badge
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    badge
                }
            }
            if let reason = row.uncertainReason {
                Text(reason).font(.subheadline)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.angleText)
                Text(row.bottomTimeText)
                Text(row.durationText)
                Text(row.confidenceText)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .opacity(row.isDimmed ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }
}
