import SwiftUI

/// A diagnostics file waiting in the share sheet (identifiable for `.sheet(item:)`).
struct DiagnosticsShareItem: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
}

#if os(iOS)
import UIKit

/// The system share sheet for one exported `.squatdiag` (T4.2). `onFinish` runs once when the sheet completes or is
/// cancelled; the sheet's `onDismiss` calls it too, so the file is deleted however the sheet goes away. Device-only:
/// AirDrop, Mail, Save to Files.
struct DiagnosticsShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

/// Results-screen flow for "Share diagnostics" (D9): confirmation (keypoints only, no video, no paths), then the
/// file is written and the share sheet opens; the file is deleted when sharing ends. A write failure shows an alert.
struct DiagnosticsShareFlow: ViewModifier {
    let model: AnalysisViewModel
    @Binding var isConfirming: Bool
    @State private var shareItem: DiagnosticsShareItem?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .alert(Copy.diagnosticsConfirmTitle, isPresented: $isConfirming) {
                Button(Copy.diagnosticsConfirmShare) { share() }
                Button(Copy.diagnosticsCancel, role: .cancel) {}
            } message: {
                Text(Copy.diagnosticsConfirmMessage)
            }
            .alert(Copy.diagnosticsFailed, isPresented: $failed) {
                Button(Copy.diagnosticsOK, role: .cancel) {}
            }
            #if os(iOS)
            .sheet(item: $shareItem, onDismiss: { model.finishSharing() }) { item in
                DiagnosticsShareSheet(url: item.url, onFinish: {
                    shareItem = nil
                    model.finishSharing()
                })
                .presentationDetents([.medium, .large])
            }
            #endif
    }

    private func share() {
        Task { @MainActor in
            guard let url = await model.prepareDiagnostics() else {
                // Left results meanwhile (no alert needed) or the write failed.
                if model.canShareDiagnostics { failed = true }
                return
            }
            #if os(iOS)
            shareItem = DiagnosticsShareItem(url: url)
            #else
            model.finishSharing()  // no share sheet on macOS (tests/previews only)
            #endif
        }
    }
}
