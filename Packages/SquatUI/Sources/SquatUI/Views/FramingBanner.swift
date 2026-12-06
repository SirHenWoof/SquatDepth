import SwiftUI

// M5 C12: the framing guide banner. Large icon + short title (readable at about 3 m), the detail below. ONE
// accessibility element whose label is `presentation.accessibilityLabel`. Colour is never the only signal: every
// status has its own symbol and title. Contract: RecorderViewTests.
struct FramingBanner: View {
    let presentation: FramingPresentation

    var title: String { presentation.title }
    var detail: String { presentation.detail }
    var symbolName: String { presentation.symbolName }
    var accessibilityLabel: String { presentation.accessibilityLabel }

    /// Tint per tone. A secondary cue only: the symbol and the title already differ per status.
    private var tint: Color {
        switch presentation.tone {
        case .ready: .green
        case .advisory: .yellow
        case .waiting: .white
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbolName)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(tint)
                .frame(minWidth: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.largeTitle.bold())
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                Text(detail)
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint, lineWidth: 3))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}
