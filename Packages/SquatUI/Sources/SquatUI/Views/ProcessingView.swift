import SwiftUI

/// Progress screen. `progress == nil` means the video is still being copied ("Preparing video...").
/// At 1.0 stage 1 is done but later stages report no progress, so the bar becomes indeterminate.
struct ProcessingView: View {
    var progress: Double?
    var onCancel: () -> Void

    private var percentText: String? {
        guard let progress, progress < 1 else { return nil }
        return progress.formatted(.percent.precision(.fractionLength(0)))
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            if let progress, progress < 1, let percentText {
                VStack(spacing: 12) {
                    ProgressView(value: progress)
                        .accessibilityLabel(Copy.progressLabel)
                        .accessibilityValue(percentText)
                    Text(percentText)
                        .font(.title2.monospacedDigit())
                        .accessibilityHidden(true)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .accessibilityHidden(true)
                    Text(progress == nil ? Copy.preparingVideo : Copy.analyzing)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            Button(Copy.cancel, action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(Copy.cancel)
                .accessibilityHint(Copy.cancelHint)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
