import Foundation

/// T2.1: rate-limits the recorder's free-space reads (at most one per `interval` of clock time) for per-tick use;
/// `freshFreeBytes()` always reads (Start, writer request).
// TODO(engineer): implement; this stub reads on every call so the throttling tests fail.
public final class ThrottledStorageChecker: @unchecked Sendable {
    public static let defaultInterval: TimeInterval = 2

    private let storage: any StorageChecking
    private let clock: any RecordingClock
    public let interval: TimeInterval

    public init(storage: any StorageChecking, clock: any RecordingClock, interval: TimeInterval = ThrottledStorageChecker.defaultInterval) {
        self.storage = storage
        self.clock = clock
        self.interval = interval
    }

    /// Cached value unless `interval` has elapsed since the last read.
    public func throttledFreeBytes() -> Int64 { storage.freeBytes() }

    /// Always a real read (also refreshes the cache).
    public func freshFreeBytes() -> Int64 { storage.freeBytes() }
}
