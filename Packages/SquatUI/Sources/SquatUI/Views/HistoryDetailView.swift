import SwiftUI

/// Saved result: `ResultsView` with a "Done" bottom action, the re-measured note, "Video not kept", the trimmed-video
/// note ("Only the analysed part of this video was saved."), never "Show full video", no Change person
/// (D13). A toolbar "Delete result" (with confirmation) deletes the entry; on success `onDeleted` returns to the list.
/// The player is released when the view goes away.
struct HistoryDetailView: View {
    let model: HistoryDetailModel
    /// "Done" tapped: back to the list.
    var onDone: () -> Void
    /// The entry was deleted from here: back to the list.
    var onDeleted: () -> Void

    @State private var confirmingDelete = false

    var body: some View {
        content
            .toolbar {
                if model.state == .loaded || model.state == .failed {
                    ToolbarItem(placement: .primaryAction) {
                        Button(Copy.historyDeleteResult, systemImage: "trash", role: .destructive) {
                            confirmingDelete = true
                        }
                        .accessibilityLabel(Copy.historyDeleteResult)
                    }
                }
            }
            .confirmationDialog(
                Copy.historyDeleteConfirmTitle, isPresented: $confirmingDelete, titleVisibility: .visible
            ) {
                Button(Copy.historyDeleteResult, role: .destructive) {
                    Task { await model.delete() }
                }
                Button(Copy.historyCancel, role: .cancel) {}
            } message: {
                Text(Copy.historyDeleteConfirmMessage)
            }
            .alert(Copy.historyDeleteFailed, isPresented: deleteFailedBinding) {
                Button(Copy.historyOK, role: .cancel) { model.acknowledgeDeleteFailure() }
            }
            .task { await model.load() }
            .onChange(of: model.state) { _, state in
                if state == .deleted { onDeleted() }
            }
            .onDisappear { model.tearDown() }
    }

    private var deleteFailedBinding: Binding<Bool> {
        Binding(get: { model.deleteFailed }, set: { if !$0 { model.acknowledgeDeleteFailure() } })
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle, .loading, .deleted:
            ProgressView(Copy.historyOpening)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 16) {
                Label(Copy.historyOpenFailed, systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Button(Copy.historyDone, action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            if let presentation = model.presentation, let session = model.session {
                ResultsView(
                    presentation: presentation, playback: model.playback,
                    topOfKneeOffset: session.analyzerConfiguration.topOfKneeOffset,
                    contentAspect: session.candidates.imageAspectRatio, onChooseAnother: onDone,
                    onChangePerson: nil, bottomActionTitle: Copy.historyDone,
                    remeasuredNote: model.remeasuredNote, videoNotKeptNote: model.videoNotKeptNote,
                    trimmedVideoNote: model.trimmedVideoNote, allowsScopeSwitch: false)
            }
        }
    }
}
