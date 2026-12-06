import Foundation
import SquatPipeline

// C11: system implementations of the recorder seams that need no UIKit/AVFoundation, so they compile and are tested
// on macOS too. Pinned by SystemRecordingServicesTests.
//
// VolumeStorageChecker: StorageReader.freeBytes(forVolumeContaining: url); an unreadable volume reports 0 (fail
//   safe: RecordingModel then refuses to start / stops for space instead of filling the disk).
// SystemRecordingClock: `now` is monotonic seconds (ContinuousClock, any origin); `ticks()` yields every
//   `tickInterval` (default 0.25 s) until the consumer stops iterating (the timer task is cancelled on termination).
// BackgroundTaskLedger: the BackgroundTaskRunning logic around UIApplication's begin/endBackgroundTask, with the
//   system calls injected (UIKit wiring lives in the iOS-only LiveCamera.swift):
//   - begin(expiration:) calls the system begin once and returns a fresh token (distinct ids).
//   - end(token) calls the system end exactly once for that task; a second end, or an unknown token, is a no-op.
//   - The system returned `invalidIdentifier` (no background time): the token is still returned, the system end is
//     never called for it, and the expiration never runs.
//   - The system's expiration handler (called on the main thread; MainActor.assumeIsolated) runs the caller's
//     expiration FIRST, then ends the system task itself (UIKit kills apps that do not end an expired task); the
//     caller's later end(token) is then a no-op. An expiration arriving after end(token) does nothing.
//   - activeCount = tasks begun and not yet ended (invalid ones included until ended).

public struct VolumeStorageChecker: StorageChecking {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func freeBytes() -> Int64 {
        StorageReader.freeBytes(forVolumeContaining: url) ?? 0
    }
}

public struct SystemRecordingClock: RecordingClock {
    public static let defaultTickInterval: TimeInterval = 0.25
    public let tickInterval: TimeInterval

    public init(tickInterval: TimeInterval = SystemRecordingClock.defaultTickInterval) {
        self.tickInterval = tickInterval
    }

    /// Shared origin, so every clock instance reads the same timeline.
    private static let origin = ContinuousClock.now

    public var now: TimeInterval {
        let elapsed = ContinuousClock.now - Self.origin
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    public func ticks() -> AsyncStream<Void> {
        let interval = tickInterval.isFinite && tickInterval > 0 ? tickInterval : Self.defaultTickInterval
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(interval)) } catch { break }
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
public final class BackgroundTaskLedger: BackgroundTaskRunning {
    /// `UIApplication.beginBackgroundTask(expirationHandler:)`, returning the identifier's raw value. The handler is
    /// called by the system on the main thread.
    public typealias SystemBegin = @MainActor (_ expiration: @escaping @Sendable () -> Void) -> Int
    /// `UIApplication.endBackgroundTask(_:)` with the identifier's raw value.
    public typealias SystemEnd = @MainActor (Int) -> Void

    private struct Entry {
        /// nil when the system returned `invalidIdentifier` (nothing to end, never expires).
        let systemID: Int?
        let expiration: @MainActor @Sendable () -> Void
    }

    private let invalidIdentifier: Int
    private let systemBegin: SystemBegin
    private let systemEnd: SystemEnd
    private var tasks: [Int: Entry] = [:]
    private var nextTokenID = 1

    public init(invalidIdentifier: Int, begin: @escaping SystemBegin, end: @escaping SystemEnd) {
        self.invalidIdentifier = invalidIdentifier
        systemBegin = begin
        systemEnd = end
    }

    public var activeCount: Int {
        tasks.count
    }

    public func begin(expiration: @escaping @MainActor @Sendable () -> Void) -> BackgroundTaskToken {
        let tokenID = nextTokenID
        nextTokenID += 1
        let systemID = systemBegin { [weak self] in
            // UIKit calls the expiration handler on the main thread.
            MainActor.assumeIsolated { self?.systemExpired(tokenID) }
        }
        tasks[tokenID] = Entry(systemID: systemID == invalidIdentifier ? nil : systemID, expiration: expiration)
        return BackgroundTaskToken(id: tokenID)
    }

    public func end(_ token: BackgroundTaskToken) {
        guard let task = tasks.removeValue(forKey: token.id) else { return }
        if let systemID = task.systemID { systemEnd(systemID) }
    }

    /// The caller's expiration first, then the system task is ended here (UIKit kills an app that leaves an expired
    /// task running). The entry is removed first, so the caller's own `end(token)` (even from inside its
    /// expiration) is a no-op and the system end happens exactly once.
    private func systemExpired(_ tokenID: Int) {
        guard let task = tasks[tokenID], let systemID = task.systemID else { return }
        tasks.removeValue(forKey: tokenID)
        task.expiration()
        systemEnd(systemID)
    }
}
