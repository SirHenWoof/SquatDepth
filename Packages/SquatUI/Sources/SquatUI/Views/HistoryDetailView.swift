import SwiftUI

/// Saved result: `ResultsView` with a "Done" bottom action, the re-measured note, "Video not kept", no Change person.
struct HistoryDetailView: View {
    let model: HistoryDetailModel
    /// "Done" tapped: back to the list.
    var onDone: () -> Void
    /// The entry was deleted from here: back to the list.
    var onDeleted: () -> Void

    var body: some View {
        EmptyView()  // TODO(engineer)
    }
}
