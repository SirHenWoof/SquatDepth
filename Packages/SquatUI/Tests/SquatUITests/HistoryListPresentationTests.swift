import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// Contract for T3.4: pure `HistoryListPresentation`.
@Suite("HistoryListPresentation")
struct HistoryListPresentationTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let en = Locale(identifier: "en_US")

    static func entry(
        _ n: Int = 1, at t: TimeInterval = 1_800_000_000, hasVideo: Bool = false,
        summary: HistoryRepSummary = HistoryRepSummary(total: 5, passed: 3, failed: 1, uncertain: 1)
    ) -> HistoryEntry {
        HistoryEntry(
            id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!,
            createdAt: Date(timeIntervalSince1970: t), updatedAt: Date(timeIntervalSince1970: t),
            pipelineVersion: PipelineVersion.current, hasVideo: hasVideo, choice: .automatic, anchor: nil,
            analyzerConfiguration: StoredAnalyzerConfiguration(SquatAnalyzer.Configuration()), summary: summary)
    }

    static func present(_ listings: [HistoryListing], bytes: Int64 = 0) -> HistoryListPresentation {
        HistoryListPresentation.present(listings: listings, totalBytes: bytes, timeZone: utc, locale: en)
    }

    // MARK: empty state

    @Test func noListingsIsTheEmptyState() {
        let p = Self.present([])
        #expect(p.isEmpty)
        #expect(p.rows.isEmpty)
        #expect(!p.canDeleteAll)
        #expect(p.storageText == nil)
    }

    @Test func emptyConstantMatchesPresentingNothing() {
        #expect(Self.present([]) == HistoryListPresentation.empty)
    }

    @Test func aListIsNotEmptyAndCanDeleteAll() {
        let p = Self.present([.entry(Self.entry())])
        #expect(!p.isEmpty)
        #expect(p.canDeleteAll)
        #expect(p.rows.count == 1)
    }

    // MARK: rows

    @Test func rowsKeepTheStoreOrderAndIds() {
        let a = Self.entry(1, at: 1_800_000_200), b = Self.entry(2, at: 1_800_000_100)
        let p = Self.present([.entry(a), .entry(b)])
        #expect(p.rows.map(\.entryID) == [a.id, b.id])
        #expect(p.rows.map(\.id) == [a.id.uuidString, b.id.uuidString])
        #expect(p.rows.allSatisfy { !$0.isUnreadable && $0.opensDetail && $0.canDelete })
    }

    @Test func titleIsTheCreationDate() {
        let p = Self.present([.entry(Self.entry(at: 1_800_000_000))]) // 2027-01-15 UTC
        #expect(p.row(0).title.contains("2027"))
        #expect(!p.row(0).title.isEmpty)
    }

    @Test func differentDatesGiveDifferentTitles() {
        let p = Self.present([.entry(Self.entry(1, at: 1_800_000_000)), .entry(Self.entry(2, at: 1_810_000_000))])
        #expect(p.row(0).title != p.row(1).title)
    }

    @Test func detailStatesCountsForSeveralReps() {
        let d = Self.present([.entry(Self.entry(summary: HistoryRepSummary(total: 7, passed: 4, failed: 2, uncertain: 1)))]).row(0).detail
        for n in ["7", "4", "2", "1"] { #expect(d.contains(n), "\(d)") }
        #expect(d.contains("reps"))
    }

    @Test func detailIsSingularForOneRep() {
        let d = Self.present([.entry(Self.entry(summary: HistoryRepSummary(total: 1, passed: 1, failed: 0, uncertain: 0)))]).row(0).detail
        #expect(d.contains("1 rep"))
        #expect(!d.contains("1 reps"))
    }

    @Test func zeroRepsSaysNoSquatsWithoutACount() {
        let d = Self.present([.entry(Self.entry(summary: HistoryRepSummary(total: 0, passed: 0, failed: 0, uncertain: 0)))]).row(0).detail
        #expect(d == Copy.noSquatsSummary)
    }

    @Test func videoNoteOnlyWhenNotKept() {
        let p = Self.present([.entry(Self.entry(1, hasVideo: false)), .entry(Self.entry(2, hasVideo: true))])
        #expect(p.row(0).videoNote == Copy.videoNotKept)
        #expect(p.row(1).videoNote == nil)
    }

    // MARK: unreadable

    @Test func unreadableRowsAreListedButNotOpenableOrSwipeable() {
        let bad = UnreadableHistoryEntry(directoryName: "junk", reason: .corrupt, bytes: 10)
        let p = Self.present([.entry(Self.entry()), .unreadable(bad)])
        #expect(p.rows.count == 2)
        let row = p.row(1)
        #expect(row.isUnreadable)
        #expect(row.entryID == nil)
        #expect(row.id == "junk")
        #expect(!row.opensDetail)
        #expect(!row.canDelete)
        #expect(row.title == Copy.historyUnreadableTitle)
        #expect(row.videoNote == nil)
    }

    @Test func corruptAndNewerVersionHaveDifferentExplanations() {
        let corrupt = UnreadableHistoryEntry(directoryName: "a", reason: .corrupt, bytes: 1)
        let newer = UnreadableHistoryEntry(directoryName: "b", reason: .unsupportedVersion(9), bytes: 1)
        let p = Self.present([.unreadable(corrupt), .unreadable(newer)])
        #expect(p.row(0).detail == Copy.historyUnreadableCorrupt)
        #expect(p.row(1).detail == Copy.historyUnreadableNewer)
    }

    @Test func onlyUnreadableRowsIsNotEmptyAndCanDeleteAll() {
        let p = Self.present([.unreadable(UnreadableHistoryEntry(directoryName: "x", reason: .corrupt, bytes: 5))], bytes: 5)
        #expect(!p.isEmpty)
        #expect(p.canDeleteAll)
    }

    // MARK: accessibility (one element per row)

    @Test func accessibilityLabelSpeaksDateCountsAndVideoNote() {
        let row = Self.present([.entry(Self.entry(hasVideo: false))]).row(0)
        #expect(row.accessibilityLabel.contains(row.title))
        #expect(row.accessibilityLabel.contains(row.detail))
        #expect(row.accessibilityLabel.contains(Copy.videoNotKept))
    }

    @Test func accessibilityLabelOfAKeptVideoHasNoNote() {
        let row = Self.present([.entry(Self.entry(hasVideo: true))]).row(0)
        #expect(!row.accessibilityLabel.contains(Copy.videoNotKept))
    }

    @Test func unreadableAccessibilityLabelSaysItIsUnreadable() {
        let row = Self.present([.unreadable(UnreadableHistoryEntry(directoryName: "x", reason: .corrupt, bytes: 1))]).row(0)
        #expect(row.accessibilityLabel.contains(Copy.historyUnreadableTitle))
        #expect(row.accessibilityLabel.contains(Copy.historyUnreadableCorrupt))
    }

    @Test func everyRowHasADistinctNonEmptyId() {
        let p = Self.present([.entry(Self.entry(1)), .entry(Self.entry(2)),
                              .unreadable(UnreadableHistoryEntry(directoryName: "z", reason: .corrupt, bytes: 1))])
        #expect(Set(p.rows.map(\.id)).count == 3)
        #expect(p.rows.allSatisfy { !$0.accessibilityLabel.isEmpty })
    }

    // MARK: storage

    @Test func storageTextShowsTheTotalSize() throws {
        let text = try #require(Self.present([.entry(Self.entry())], bytes: 5_000_000).storageText)
        #expect(text.contains("MB"), "\(text)")
    }

    @Test func storageTextIsPresentForZeroBytesWithRowsAndNilWhenNothingAtAll() {
        #expect(Self.present([.entry(Self.entry())], bytes: 0).storageText != nil)
        #expect(Self.present([], bytes: 0).storageText == nil)
    }

    @Test func storageGrowsWithBytes() throws {
        let small = try #require(Self.present([.entry(Self.entry())], bytes: 2_000).storageText)
        let big = try #require(Self.present([.entry(Self.entry())], bytes: 2_000_000_000).storageText)
        #expect(small != big)
        #expect(big.contains("GB"), "\(big)")
    }
}

extension HistoryListPresentation {
    /// Row `i`, or a recorded issue plus a blank row (so a stub fails the test instead of trapping the process).
    func row(_ i: Int, sourceLocation: SourceLocation = #_sourceLocation) -> Row {
        guard rows.indices.contains(i) else {
            Issue.record("no row \(i) (have \(rows.count))", sourceLocation: sourceLocation)
            return Row(id: "", entryID: nil, isUnreadable: false, title: "", detail: "", videoNote: nil,
                       accessibilityLabel: "", opensDetail: false, canDelete: false)
        }
        return rows[i]
    }
}
