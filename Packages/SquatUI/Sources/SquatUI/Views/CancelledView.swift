import SwiftUI

struct CancelledView: View {
    var onAnalyzeAgain: () -> Void
    var onChooseAnother: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "xmark.circle") // copy-ok
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(Copy.cancelledTitle)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(Copy.cancelledMessage)
                .font(.body)
                .multilineTextAlignment(.center)
            Spacer()
            Button(Copy.analyzeAgain, action: onAnalyzeAgain)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown after a run was interrupted by a background episode (D1): the working copy is kept, so "Analyze again"
/// re-runs it; "Choose another video" resets (and discards the copy).
struct InterruptedView: View {
    var onAnalyzeAgain: () -> Void
    var onChooseAnother: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "pause.circle") // copy-ok
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(Copy.interruptedTitle)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(Copy.interruptedMessage)
                .font(.body)
                .multilineTextAlignment(.center)
            Spacer()
            Button(Copy.analyzeAgain, action: onAnalyzeAgain)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
