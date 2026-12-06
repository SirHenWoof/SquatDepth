import Foundation
import Testing
@testable import SquatPipeline

// C11: StorageReader.
// - freeBytes(from:) prefers .volumeAvailableCapacityForImportantUsageKey, falls back to .volumeAvailableCapacityKey,
//   nil when neither is present. Int64 / Int / NSNumber count as present; any other type is treated as missing
//   (fallback applies). A present 0 is returned (no fallback). Negative -> 0.
// - freeBytes(forVolumeContaining:) reads the real volume; nil when the read fails (e.g. a missing path).

private let important = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
private let plain = URLResourceKey.volumeAvailableCapacityKey

@Suite("StorageReader")
struct StorageReaderTests {

    @Test("reads both keys")
    func keys() {
        #expect(StorageReader.keys == [important, plain])
    }

    @Test("important usage only")
    func importantOnly() {
        #expect(StorageReader.freeBytes(from: [important: Int64(5_000_000_000)]) == 5_000_000_000)
    }

    @Test("plain capacity only")
    func plainOnly() {
        #expect(StorageReader.freeBytes(from: [plain: 700_000_000]) == 700_000_000)
    }

    @Test("both present: important usage wins, whether larger or smaller")
    func bothPresent() {
        #expect(StorageReader.freeBytes(from: [important: Int64(9_000), plain: 1_000]) == 9_000)
        #expect(StorageReader.freeBytes(from: [important: Int64(1_000), plain: 9_000]) == 1_000)
    }

    @Test("neither present -> nil")
    func neither() {
        #expect(StorageReader.freeBytes(from: [:]) == nil)
        #expect(StorageReader.freeBytes(from: [.volumeTotalCapacityKey: 1_000_000, .nameKey: "Disk"]) == nil)
    }

    @Test("Int64, Int and NSNumber are all accepted, for either key")
    func valueTypes() {
        #expect(StorageReader.freeBytes(from: [important: Int64(42)]) == 42)
        #expect(StorageReader.freeBytes(from: [important: 42]) == 42)
        #expect(StorageReader.freeBytes(from: [important: NSNumber(value: Int64(42))]) == 42)
        #expect(StorageReader.freeBytes(from: [plain: Int64(43)]) == 43)
        #expect(StorageReader.freeBytes(from: [plain: 43]) == 43)
        #expect(StorageReader.freeBytes(from: [plain: NSNumber(value: 43)]) == 43)
    }

    @Test("values beyond 32 bits survive")
    func largeValues() {
        let big: Int64 = 512 * 1_000_000_000_000  // 512 TB
        #expect(StorageReader.freeBytes(from: [important: big]) == big)
        #expect(StorageReader.freeBytes(from: [plain: NSNumber(value: big)]) == big)
    }

    @Test("a present 0 is returned, not replaced by the fallback")
    func presentZero() {
        #expect(StorageReader.freeBytes(from: [important: Int64(0), plain: 9_000_000_000]) == 0)
        #expect(StorageReader.freeBytes(from: [plain: 0]) == 0)
    }

    @Test("a wrongly typed important value is treated as missing (fallback applies)")
    func wrongType() {
        #expect(StorageReader.freeBytes(from: [important: "lots", plain: 5]) == 5)
        #expect(StorageReader.freeBytes(from: [important: "lots"]) == nil)
        #expect(StorageReader.freeBytes(from: [plain: Date()]) == nil)
    }

    @Test("negative values clamp to 0")
    func negative() {
        #expect(StorageReader.freeBytes(from: [important: Int64(-1)]) == 0)
        #expect(StorageReader.freeBytes(from: [plain: -500]) == 0)
    }

    @Test("the real temporary directory's volume reports free space")
    func realVolume() {
        let free = StorageReader.freeBytes(forVolumeContaining: FileManager.default.temporaryDirectory)
        #expect(free != nil)
        #expect((free ?? 0) > 0)
    }

    @Test("a missing path -> nil")
    func missingPath() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("StorageReaderTests-missing-\(UUID().uuidString)/nested", isDirectory: true)
        #expect(StorageReader.freeBytes(forVolumeContaining: url) == nil)
    }

    @Test("the real resource values feed freeBytes(from:) to the same answer (within 1 GB of drift)")
    func realValuesRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
        let values = try url.resourceValues(forKeys: StorageReader.keys).allValues
        let fromValues = try #require(StorageReader.freeBytes(from: values))
        let direct = try #require(StorageReader.freeBytes(forVolumeContaining: url))
        #expect(abs(fromValues - direct) < 1_000_000_000)
    }
}
