import Foundation

// C11: free space for the recording workspace, pure (macOS and iOS). Pinned by StorageReaderTests.
// freeBytes(from:) prefers `.volumeAvailableCapacityForImportantUsageKey`, falls back to
// `.volumeAvailableCapacityKey`, nil when neither is present. A value counts as present when it is an Int64, Int or
// NSNumber (anything else is treated as missing, so the fallback applies). A present 0 is returned as 0 (no
// fallback). Negative values clamp to 0.
// freeBytes(forVolumeContaining:) reads both keys from the URL (nil when the read throws or neither is present).

public enum StorageReader {
    public static let keys: Set<URLResourceKey> = [
        .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ]

    public static func freeBytes(from values: [URLResourceKey: Any]) -> Int64? {
        let value = bytes(values[.volumeAvailableCapacityForImportantUsageKey])
            ?? bytes(values[.volumeAvailableCapacityKey])
        return value.map { max(0, $0) }
    }

    /// Int64 / Int / NSNumber -> Int64; anything else (or nil) counts as missing.
    private static func bytes(_ value: Any?) -> Int64? {
        switch value {
        case let v as Int64: v
        case let v as Int: Int64(v)
        case let v as NSNumber: v.int64Value
        default: nil
        }
    }

    public static func freeBytes(forVolumeContaining url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: keys).allValues else { return nil }
        return freeBytes(from: values)
    }
}
