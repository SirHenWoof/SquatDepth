import Foundation

/// T2.1: rate-limits the recorder's free-space reads (at most one per `interval` of clock time) for per-tick use;
/// `freshFreeBytes()` always reads (Start, writer request, right after the writer starts).
/// A throttled call reads when there is no cached value or `clock.now - lastRead >= interval`, so a drop in free
/// space is seen at most `interval` plus one tick late.
public final class ThrottledStorageChecker: @unchecked Sendable {
    public static let defaultInterval: TimeInterval = 2

    private let storage: any StorageChecking
    private let clock: any RecordingClock
    public let interval: TimeInterval

    private let lock = NSLock()
    /// The last real read and the clock time it was taken (guarded by `lock`).
    private var cached: (bytes: Int64, at: TimeInterval)?

    public init(storage: any StorageChecking, clock: any RecordingClock, interval: TimeInterval = ThrottledStorageChecker.defaultInterval) {
        self.storage = storage
        self.clock = clock
        self.interval = interval
    }

    /// Cached value unless `interval` has elapsed since the last read.
    public func throttledFreeBytes() -> Int64 {
        let now = clock.now
        return lock.withLock {
            if let cached, now - cached.at < interval { return cached.bytes }
            return readLocked(at: now)
        }
    }

    /// Always a real read (also refreshes the cache).
    public func freshFreeBytes() -> Int64 {
        let now = clock.now
        return lock.withLock { readLocked(at: now) }
    }

    /// Drops the cached value so the next throttled call reads (a new throttle window starts there).
    public func invalidate() {
        lock.withLock { cached = nil }
    }

    private func readLocked(at now: TimeInterval) -> Int64 {
        let bytes = storage.freeBytes()
        cached = (bytes, now)
        return bytes
    }
}
