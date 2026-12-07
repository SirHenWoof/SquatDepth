import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// Contract for T3.6: the UserDefaults-backed "Keep videos in history" setting (D3) and storage accounting.
@Suite("HistorySettings and keep-video storage")
struct HistorySettingsTests {
    private func defaults() -> UserDefaults {
        let suite = "HistorySettingsTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func defaultIsOff() {
        #expect(UserDefaultsHistorySettings(defaults: defaults()).keepVideos == false)
    }

    @Test func settingPersistsAcrossInstances() {
        let d = defaults()
        let a = UserDefaultsHistorySettings(defaults: d)
        a.keepVideos = true
        #expect(a.keepVideos)
        #expect(UserDefaultsHistorySettings(defaults: d).keepVideos)
        a.keepVideos = false
        #expect(!UserDefaultsHistorySettings(defaults: d).keepVideos)
    }

    @Test func storedUnderTheDocumentedKey() {
        let d = defaults()
        UserDefaultsHistorySettings(defaults: d).keepVideos = true
        #expect(d.bool(forKey: UserDefaultsHistorySettings.key))
    }

    @Test func separateSuitesDoNotShareTheValue() {
        let a = UserDefaultsHistorySettings(defaults: defaults()), b = UserDefaultsHistorySettings(defaults: defaults())
        a.keepVideos = true
        #expect(!b.keepVideos)
    }

    /// The toggle decides `videoSource`; `totalBytes` must reflect exactly whether video.mov was written.
    @Test func totalBytesIncludesTheVideoOnlyWhenKept() async throws {
        let session = SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter(depths: [0.4, 0.4])]))
        let video = try Fixtures.tempDirectory().appendingPathComponent("w.mov")
        try Data(repeating: 7, count: 12_345).write(to: video)
        let thumb = Data([0xFF, 0xD8, 0xFF, 0xD9])

        func total(keep: Bool) async throws -> (Int64, URL) {
            let root = try Fixtures.tempDirectory().appendingPathComponent("History")
            // Fixed clock: real-clock createdAt/updatedAt doubles encode with varying digit counts, which made the
            // two entry.json sizes differ by a few bytes (flaky delta).
            let store = HistoryStore(root: root, now: { Date(timeIntervalSince1970: 1_800_000_000) })
            try await store.prepare()
            let settings = FakeSettings(keepVideos: keep)
            let entry = try await store.save(session, thumbnail: thumb, videoSource: settings.keepVideos ? video : nil)
            #expect(entry.hasVideo == keep)
            return (try await store.totalBytes(), root)
        }
        let (without, _) = try await total(keep: false)
        let (with, root) = try await total(keep: true)
        // entry.json differs by the one-character `hasVideo` literal (false/true), hence the 1-byte slack.
        #expect(abs((with - without) - 12_345) <= 1, "delta \(with - without)")
        // And the number matches the files on disk.
        var disk: Int64 = 0
        for sub in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(sub).path)
            if attrs[.type] as? FileAttributeType == .typeRegular { disk += (attrs[.size] as? NSNumber)?.int64Value ?? 0 }
        }
        #expect(with == disk)
    }
}
