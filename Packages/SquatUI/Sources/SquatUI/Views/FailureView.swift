import SquatPipeline
import SwiftUI

struct FailureView: View {
    var failure: AnalysisFailure
    var onChooseAnother: () -> Void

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
            Button(failure.actionTitle, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(failure.actionTitle)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { AccessibilityNotification.Announcement(failure.userMessage).post() }
    }
}
