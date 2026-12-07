import SquatPipeline
import SwiftUI

/// The failure screen: title, the failure's message and ONE action that fits it (T1.7, `AnalysisFailure.recovery`).
/// - "Free up space" (`notEnoughSpace`) and "Choose another video" both return to the start screen
///   (`onChooseAnother`): iOS has no public link to Storage settings, so the message names the path instead.
/// - No "Try again": a failure discards the working copy, so there is nothing to re-run (the kept-copy action,
///   "Analyze again", is on the cancelled and interrupted screens).
struct FailureView: View {
    var failure: AnalysisFailure
    var onChooseAnother: () -> Void

    /// The one action shown; read by tests.
    var recovery: FailureRecovery { failure.recovery }
    var actionTitle: String { recovery.title }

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
            Button(actionTitle, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(actionTitle)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { AccessibilityNotification.Announcement(failure.userMessage).post() }
    }
}
