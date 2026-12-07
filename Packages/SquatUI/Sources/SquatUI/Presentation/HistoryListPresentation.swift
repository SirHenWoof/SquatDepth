import Foundation

/// Pure presentation of the history list: one row per store listing (store order kept), a storage line and
/// whether Delete all is offered. No I/O; the date and size formats take an explicit time zone and locale.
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
        guard !listings.isEmpty || totalBytes > 0 else { return .empty }
        let rows = listings.map { row(for: $0, timeZone: timeZone, locale: locale) }
        return HistoryListPresentation(
            rows: rows, isEmpty: rows.isEmpty,
            storageText: Copy.historyStorageUsed(sizeText(totalBytes, locale: locale)),
            canDeleteAll: true)
    }

    static func row(for listing: HistoryListing, timeZone: TimeZone, locale: Locale) -> Row {
        switch listing {
        case let .entry(entry):
            let title = dateText(entry.createdAt, timeZone: timeZone, locale: locale)
            let summary = entry.summary
            let detail = summary.total == 0
                ? Copy.noSquatsSummary
                : Copy.historyRepSummary(
                    total: summary.total, passed: summary.passed, failed: summary.failed, uncertain: summary.uncertain)
            let note: String? = entry.hasVideo ? nil : Copy.videoNotKept
            return Row(
                id: entry.id.uuidString, entryID: entry.id, isUnreadable: false, title: title, detail: detail,
                videoNote: note, accessibilityLabel: spoken([title, detail, note]), opensDetail: true, canDelete: true)
        case let .unreadable(bad):
            let detail: String
            switch bad.reason {
            case .corrupt: detail = Copy.historyUnreadableCorrupt
            case .unsupportedVersion: detail = Copy.historyUnreadableNewer
            }
            return Row(
                id: bad.directoryName, entryID: nil, isUnreadable: true, title: Copy.historyUnreadableTitle,
                detail: detail, videoNote: nil, accessibilityLabel: spoken([Copy.historyUnreadableTitle, detail]),
                opensDetail: false, canDelete: false)
        }
    }

    /// "Jan 15, 2027 at 8:00 AM" (locale-dependent).
    static func dateText(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
        return date.formatted(style)
    }

    /// "12.3 MB" (file-size style).
    static func sizeText(_ bytes: Int64, locale: Locale) -> String {
        bytes.formatted(ByteCountFormatStyle(style: .file, allowedUnits: .all, spellsOutZero: false, locale: locale))
    }

    private static func spoken(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
