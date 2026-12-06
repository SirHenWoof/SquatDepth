import SwiftUI

// M5 C12: camera permission denied (Settings button + import instead) or restricted (import instead only).
// Contract: RecorderViewTests.
struct PermissionDeniedView: View {
    let title: String
    let message: String
    /// False when restricted (Settings cannot lift a restriction).
    let showsSettingsButton: Bool
    let onOpenSettings: @MainActor () -> Void
    let onImportInstead: @MainActor () -> Void

    var settingsLabel: String { Copy.openSettings }
    var importInsteadLabel: String { Copy.importInstead }

    var body: some View {
        // Scrolls so the buttons stay reachable at the largest Dynamic Type sizes; at normal sizes the content fills
        // the height (minHeight) so the Spacers still centre it.
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "video.slash.fill")
                .font(.system(size: 56))
                .accessibilityHidden(true)
            Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if showsSettingsButton {
                Button(action: onOpenSettings) {
                    Text(settingsLabel).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            Button(action: onImportInstead) {
                Text(importInsteadLabel).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding()
    }
}
