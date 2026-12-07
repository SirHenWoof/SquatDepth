import SwiftUI

/// `onAnalyzeAgain` is nil when there is no kept working copy (cancelled while copying): the button is not shown and
/// "Choose another video" becomes the primary action, so there is never a dead button.
struct CancelledView: View {
    var onAnalyzeAgain: (() -> Void)?
    var onChooseAnother: () -> Void

    /// The actions shown; read by tests.
    var actions: RetryActions { RetryActions(onAnalyzeAgain: onAnalyzeAgain, onChooseAnother: onChooseAnother) }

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
            actions
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown after a run was interrupted by a background episode (D1): the working copy is kept, so "Analyze again"
/// re-runs it; "Choose another video" resets (and discards the copy).
struct InterruptedView: View {
    var onAnalyzeAgain: (() -> Void)?
    var onChooseAnother: () -> Void

    /// The actions shown; read by tests.
    var actions: RetryActions { RetryActions(onAnalyzeAgain: onAnalyzeAgain, onChooseAnother: onChooseAnother) }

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
            actions
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Analyze again" (only when a re-run is possible) above "Choose another video", which is the prominent action
/// when there is nothing to re-run.
struct RetryActions: View {
    var onAnalyzeAgain: (() -> Void)?
    var onChooseAnother: () -> Void

    /// Title of the prominent action; read by tests.
    var primaryTitle: String { onAnalyzeAgain == nil ? Copy.chooseAnotherVideo : Copy.analyzeAgain }
    /// Title of the second action, nil when only one is shown; read by tests.
    var secondaryTitle: String? { onAnalyzeAgain == nil ? nil : Copy.chooseAnotherVideo }

    var body: some View {
        if let onAnalyzeAgain {
            Button(primaryTitle, action: onAnalyzeAgain)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
        } else {
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
        }
    }
}
