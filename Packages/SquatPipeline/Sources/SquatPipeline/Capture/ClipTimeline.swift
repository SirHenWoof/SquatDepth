import Foundation

// C11: the recorded clip's timing and the per-writer event bookkeeping, pure (macOS and iOS). Pinned by
// ClipTimelineTests and CaptureRecordingTrackerTests.
//
// ClipTimeline (fed the presentation time, in seconds, of every frame ClipWriter ACCEPTED):
// - accept(t) records t only when it is finite and strictly after the last recorded time; otherwise it is ignored
//   (returns false, nothing changes). The first recorded time is `first`, the latest `last`.
// - frameDuration = the median of the intervals between consecutive recorded times once there is at least one
//   interval (even count: mean of the two middle values); before that `defaultFrameDuration` (1/30 s).
// - duration = last - first + frameDuration, snapped to the nominal 30 fps frame grid (n / 30 s) when within 1 µs
//   of it, otherwise unchanged; nil with no frames. One frame -> 1/30 s. The snap absorbs host-clock nanosecond
//   truncation: 60 real frames at 30 fps sum to a hair under 2 s (e.g. 1.99999998) and would otherwise be judged
//   too short; 59 frames (1.9667 s) stay too short. (Plain rounding to 1 µs would also do that, but would move
//   exact values like 1/30 s by 3e-7 s, which the pinned tests forbid.)
//   This is `CameraEvent.writerFinished(duration:)` and what `RecordingLimits.isTooShort` judges.
//
// CaptureRecordingTracker (one per startRecording(to:)):
// - record(.accepted, at:) feeds the timeline; the FIRST accepted frame yields [.recordingStarted(url)].
// - record(.dropped, at:) yields nothing and leaves the timeline alone.
// - record(.stopped, at:) yields [.writerStopped(url)] the first time only; once stopped, every later result yields
//   nothing and is not recorded.
// - finishEvent(_:wasCancelled:): cancelled -> nil (a cancelled writer reports nothing); success ->
//   .writerFinished(url, duration: timeline.duration ?? 0); any error -> .writerFailed(url). The tracker's url is
//   used, never the one inside the result.
// - creationFailedEvents(url:) -> [.writerFailed(url)] (ClipWriter init threw: no .recordingStarted ever follows).

public struct ClipTimeline: Sendable, Equatable {
    public static let defaultFrameDuration: TimeInterval = 1.0 / 30

    public private(set) var first: TimeInterval?
    public private(set) var last: TimeInterval?
    public private(set) var frameCount = 0
    /// Intervals between consecutive recorded times (9000 entries for a 5-minute clip; sorted only when read).
    private var intervals: [TimeInterval] = []

    public init() {}

    /// Records an accepted frame's time. False (and no change) for a non-finite or non-increasing time.
    @discardableResult
    public mutating func accept(_ time: TimeInterval) -> Bool {
        guard time.isFinite else { return false }
        if let last {
            guard time > last else { return false }
            intervals.append(time - last)
        } else {
            first = time
        }
        last = time
        frameCount += 1
        return true
    }

    /// Median recorded frame interval, or `defaultFrameDuration` before two frames.
    public var frameDuration: TimeInterval {
        guard !intervals.isEmpty else { return Self.defaultFrameDuration }
        let sorted = intervals.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// last - first + frameDuration; nil with no frames.
    public var duration: TimeInterval? {
        guard let first, let last else { return nil }
        return Self.snappedToFrameGrid(last - first + frameDuration)
    }

    /// Capture runs at a fixed 30 fps (CaptureFormatChooser.targetFrameRate).
    static let nominalFrameRate: Double = 30
    /// Durations this close to a whole number of nominal frames are timestamp noise.
    static let frameGridTolerance: TimeInterval = 1e-6

    /// Snaps to n / 30 s when within 1 µs of it (removes host-clock nanosecond truncation); otherwise unchanged.
    /// Snapping to the frame grid, rather than rounding to whole microseconds, keeps exact values such as 1/30 s.
    static func snappedToFrameGrid(_ duration: TimeInterval) -> TimeInterval {
        let frames = (duration * nominalFrameRate).rounded()
        let snapped = frames / nominalFrameRate
        return abs(duration - snapped) <= frameGridTolerance ? snapped : duration
    }
}

public struct CaptureRecordingTracker: Sendable {
    public let url: URL
    public private(set) var timeline = ClipTimeline()
    /// True once a frame was accepted (`.recordingStarted` was produced).
    public private(set) var hasStarted = false
    /// True once `.stopped` was seen (`.writerStopped` was produced).
    public private(set) var isStopped = false

    public init(url: URL) {
        self.url = url
    }

    public mutating func record(_ result: ClipWriter.AppendResult, at time: TimeInterval) -> [CaptureControllerEvent] {
        guard !isStopped else { return [] }
        switch result {
        case .accepted:
            timeline.accept(time)
            guard !hasStarted else { return [] }
            hasStarted = true
            return [.recordingStarted(url)]
        case .dropped:
            return []
        case .stopped:
            isStopped = true
            return [.writerStopped(url)]
        }
    }

    public func finishEvent(_ result: Result<URL, ClipWriterError>, wasCancelled: Bool) -> CaptureControllerEvent? {
        guard !wasCancelled else { return nil }
        switch result {
        case .success: return .writerFinished(url, duration: timeline.duration ?? 0)
        case .failure: return .writerFailed(url)
        }
    }

    public static func creationFailedEvents(url: URL) -> [CaptureControllerEvent] {
        [.writerFailed(url)]
    }
}
