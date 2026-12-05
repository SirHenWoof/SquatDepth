import SwiftUI

struct ResultsView: View {
    let presentation: ResultsPresentation
    var onChooseAnother: () -> Void

    private func symbol(for kind: ResultsPresentation.Banner.Kind) -> String {
        switch kind {
        case .frontView: "camera.viewfinder"
        case .lowConfidence: "exclamationmark.triangle.fill"
        case .ambiguousSubject: "person.2.fill"
        case .noSubject: "person.fill.questionmark"
        case .untrackable: "eye.slash.fill"
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(presentation.summary)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)

                ForEach(Array(presentation.banners.enumerated()), id: \.offset) { _, banner in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: symbol(for: banner.kind))
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(banner.message).font(.callout)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }

                ForEach(presentation.rows) { row in
                    Divider()
                    RepRowView(row: row)
                }

                Divider()
                ForEach(Array(presentation.footnotes.enumerated()), id: \.offset) { _, note in
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .onAppear {
            // Banners carry caveats the user must not miss; read them out when the results appear.
            let messages = presentation.banners.map(\.message)
            if !messages.isEmpty {
                AccessibilityNotification.Announcement(messages.joined(separator: " ")).post()
            }
        }
    }
}
