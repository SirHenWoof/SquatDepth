import SwiftUI

/// The history list (T3.4). Hosted in a NavigationStack opened from ImportView, outside the Phase machine.
// TODO(engineer): implement (rows, swipe delete, Delete all + confirmation, empty state, keep-videos toggle).
struct HistoryListView: View {
    let model: HistoryListModel
    let settings: UserDefaultsHistorySettings

    var body: some View { Color.clear }
}
