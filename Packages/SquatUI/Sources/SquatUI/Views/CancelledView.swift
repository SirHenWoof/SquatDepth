import SwiftUI

struct CancelledView: View {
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
            Button(Copy.chooseAnotherVideo, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(Copy.chooseAnotherVideo)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
