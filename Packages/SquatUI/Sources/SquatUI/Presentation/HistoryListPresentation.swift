import Foundation

/// Pure presentation of the history list.
// TODO(engineer): implement `present`; this is a compile-only stub.
public struct HistoryListPresentation: Equatable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        /// Entry uuid string, or the directory name for unreadable rows.
        public var id: String
        /// nil for unreadable rows.
        public var entryID: UUID?
        public var isUnreadable: Bool
        /// Date for entries; `Copy.historyUnreadableTitle` for unreadable rows.
        public var title: String
        /// Rep counts ("5 reps: ...", "No squats detected." for 0) for entries; the reason text for unreadable rows.
        public var detail: String
        /// `Copy.videoNotKept` when the entry has no video; nil when it has one and for unreadable rows.
        public var videoNote: String?
        /// One spoken string: title, detail, video note.
        public var accessibilityLabel: String
        /// Entries open the detail; unreadable rows do not.
        public var opensDetail: Bool
        /// Entries can be swiped away; unreadable rows are removed only by Delete all.
        public var canDelete: Bool
    }

    public var rows: [Row]
    public var isEmpty: Bool
    /// "Storage used" line (non-nil whenever the list is not empty or bytes > 0).
    public var storageText: String?
    public var canDeleteAll: Bool

    public static let empty = HistoryListPresentation(rows: [], isEmpty: true, storageText: nil, canDeleteAll: false)

    public static func present(
        listings: [HistoryListing], totalBytes: Int64, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> HistoryListPresentation {
        .empty // TODO(engineer)
    }
}
