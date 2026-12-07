import SquatPipeline
import SwiftUI

/// The failure screen: title, the failure's message and ONE action that fits it (T1.7, `AnalysisFailure.recovery`).
/// - `onTryAgain` is non-nil only when a kept working copy can be re-run; its presence is the "retained copy" input,
///   so "Try again" is never shown without a handler that can deliver it.
/// - "Free up space" and "Choose another video" both return to the start screen (`onChooseAnother`): iOS has no
///   public link to Storage settings, so the message names the path instead.
struct FailureView: View {
    var failure: AnalysisFailure
    var onChooseAnother: () -> Void
    var onTryAgain: (() -> Void)?

    init(failure: AnalysisFailure, onChooseAnother: @escaping () -> Void, onTryAgain: (() -> Void)? = nil) {
        self.failure = failure
        self.onChooseAnother = onChooseAnother
        self.onTryAgain = onTryAgain
    }

    var recovery: FailureRecovery { failure.recovery(hasRetainedCopy: onTryAgain != nil) }

    private func performRecovery() {
        if recovery == .tryAgain, let onTryAgain { onTryAgain() } else { onChooseAnother() }
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill") // copy-ok
                .font(.largeTitle)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(Copy.failureTitle)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(failure.userMessage)
                .font(.body)
                .multilineTextAlignment(.center)
            Spacer()
            Button(recovery.title, action: performRecovery)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(recovery.title)
            if recovery == .tryAgain {
                Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                    .controlSize(.large)
                    .accessibilityLabel(Copy.chooseAnotherVideo)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { AccessibilityNotification.Announcement(failure.userMessage).post() }
    }
}
