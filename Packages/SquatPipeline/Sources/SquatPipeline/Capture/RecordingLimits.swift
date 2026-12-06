import Foundation

// C6 / D6: recording caps. Pure value type, no AVFoundation; pinned by RecordingLimitsTests.
//
// - shouldStop(elapsed:)            elapsed >= maxDuration
// - shouldWarn(elapsed:)            warnAt <= elapsed < maxDuration (never true together with shouldStop)
// - isTooShort(duration:)           !(duration.isFinite && duration >= minClipDuration): exactly 2 s
//                                   is kept; NaN/infinite (an unknown duration) is never kept
// - canStart(freeBytes:)            freeBytes >= freeSpaceReserveBytes
// - shouldStop(elapsed:freeBytes:)  shouldStop(elapsed:) || freeBytes < freeSpaceReserveBytes
// The reserve is decimal megabytes (600 MB = 600_000_000 bytes), matching how iOS reports storage.
// canStart and the free-space stop use the same boundary, so a recording that may start is never
// stopped for space at the same free-byte count.

/// Recording caps (D6). `standard` is the app's policy; other values exist for tests/fakes.
public struct RecordingLimits: Sendable, Equatable {
    public static let defaultMaxDuration: TimeInterval = 300
    public static let defaultWarnAt: TimeInterval = 270
    public static let defaultMinClipDuration: TimeInterval = 2
    public static let defaultFreeSpaceReserveBytes: Int64 = 600_000_000

    public static let standard = RecordingLimits()

    /// Recording stops automatically once this much time has elapsed.
    public var maxDuration: TimeInterval
    /// The "recording will stop soon" warning shows from here until `maxDuration`.
    public var warnAt: TimeInterval
    /// Clips shorter than this are discarded.
    public var minClipDuration: TimeInterval
    /// Free space that must remain on the device to start or keep recording.
    public var freeSpaceReserveBytes: Int64

    public init(
        maxDuration: TimeInterval = RecordingLimits.defaultMaxDuration,
        warnAt: TimeInterval = RecordingLimits.defaultWarnAt,
        minClipDuration: TimeInterval = RecordingLimits.defaultMinClipDuration,
        freeSpaceReserveBytes: Int64 = RecordingLimits.defaultFreeSpaceReserveBytes
    ) {
        self.maxDuration = maxDuration
        self.warnAt = warnAt
        self.minClipDuration = minClipDuration
        self.freeSpaceReserveBytes = freeSpaceReserveBytes
    }

    /// True inside the warning window `[warnAt, maxDuration)`.
    public func shouldWarn(elapsed: TimeInterval) -> Bool {
        elapsed >= warnAt && elapsed < maxDuration
    }

    /// True once the duration cap is reached.
    public func shouldStop(elapsed: TimeInterval) -> Bool {
        elapsed >= maxDuration
    }

    /// True at the duration cap or once free space drops below the reserve.
    public func shouldStop(elapsed: TimeInterval, freeBytes: Int64) -> Bool {
        shouldStop(elapsed: elapsed) || !hasReserve(freeBytes)
    }

    /// True when a finished clip is too short to keep, or its duration is not a finite number.
    public func isTooShort(duration: TimeInterval) -> Bool {
        !(duration.isFinite && duration >= minClipDuration)
    }

    /// True when there is enough free space to start recording.
    public func canStart(freeBytes: Int64) -> Bool {
        hasReserve(freeBytes)
    }

    private func hasReserve(_ freeBytes: Int64) -> Bool {
        freeBytes >= freeSpaceReserveBytes
    }
}
