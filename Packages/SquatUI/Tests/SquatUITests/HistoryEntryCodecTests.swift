import Foundation
import SquatCore
import Testing
@testable import SquatUI

/// T4a: the additive optional `trimmedVideo` field of `entry.json` (format version stays 1).
@Suite("HistoryEntry codec (trimmed video)")
struct HistoryEntryCodecTests {
    private func entry(trimmed: StoredTrimmedVideo?) -> HistoryEntry {
        HistoryEntry(
            id: UUID(), createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000), pipelineVersion: 3, hasVideo: true,
            choice: StoredChoice(.automatic), anchor: nil,
            analyzerConfiguration: StoredAnalyzerConfiguration(SquatAnalyzer.Configuration()),
            summary: HistoryRepSummary(total: 2, passed: 1, failed: 1, uncertain: 0), trimmedVideo: trimmed)
    }

    @Test func aTrimmedEntryRoundTrips() throws {
        let original = entry(trimmed: StoredTrimmedVideo(ranges: [0.5..<2.25, 7.0..<9.5]))
        let back = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(original))
        #expect(back == original)
        #expect(back.trimmedVideo?.segments == [[0.5, 2.25], [7.0, 9.5]])
        #expect(back.trimmedVideo?.ranges == [0.5..<2.25, 7.0..<9.5])
        #expect(back.formatVersion == 1 && HistoryEntry.currentFormatVersion == 1)
    }

    @Test func theSegmentsAreStoredUnderTrimmedVideoSegmentsAsPairs() throws {
        let data = try JSONEncoder().encode(entry(trimmed: StoredTrimmedVideo(ranges: [1..<2])))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let trimmed = try #require(json["trimmedVideo"] as? [String: Any])
        #expect(trimmed["segments"] as? [[Double]] == [[1, 2]])
    }

    /// A pre-T4a entry.json: the same document with the `trimmedVideo` key removed.
    @Test func anOldEntryWithoutTheKeyDecodesWithNilTrimmedVideo() throws {
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(entry(trimmed: StoredTrimmedVideo(ranges: [1..<2]))))
                as? [String: Any])
        json["trimmedVideo"] = nil
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(!String(decoding: old, as: UTF8.self).contains("trimmedVideo"))
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: old)
        #expect(decoded.trimmedVideo == nil)
        #expect(decoded.hasVideo)
        #expect(decoded.summary.total == 2)
    }

    @Test func anEntryWithoutATrimmedVideoRoundTripsAsNil() throws {
        let original = entry(trimmed: nil)
        let back = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(original))
        #expect(back == original)
        #expect(back.trimmedVideo == nil)
    }

    @Test func malformedStoredPairsAreDroppedFromTheRanges() {
        let stored = StoredTrimmedVideo(segments: [[1, 2], [3], [5, 4], [6, .nan], [7, 8, 9], [10, 11]])
        #expect(stored.ranges == [1..<2, 10..<11])
    }
}
