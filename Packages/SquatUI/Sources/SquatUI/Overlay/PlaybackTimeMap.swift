import Foundation

/// Pure mapping between the player's display time (what the scrubber shows) and source player time
/// (what the overlay and markers use). STUB (T1 tests first): every body is deliberately wrong.
public struct PlaybackTimeMap: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        /// Source player time, inclusive.
        public var sourceStart: TimeInterval
        /// Source player time, exclusive.
        public var sourceEnd: TimeInterval
        public var displayStart: TimeInterval
        /// First and last analysed frame (source player time) inside the segment.
        public var firstFrame: TimeInterval
        public var lastFrame: TimeInterval

        public var duration: TimeInterval { sourceEnd - sourceStart }
        public var displayEnd: TimeInterval { displayStart + duration }
        public var sourceRange: Range<TimeInterval> { sourceStart..<sourceEnd }

        public init(sourceStart: TimeInterval, sourceEnd: TimeInterval, displayStart: TimeInterval,
                    firstFrame: TimeInterval, lastFrame: TimeInterval) {
            self.sourceStart = sourceStart
            self.sourceEnd = sourceEnd
            self.displayStart = displayStart
            self.firstFrame = firstFrame
            self.lastFrame = lastFrame
        }
    }

    public private(set) var segments: [Segment]

    public static let identity = PlaybackTimeMap(segments: [])

    private init(segments: [Segment]) { self.segments = segments }

    public var isIdentity: Bool { false }
    public var displayDuration: TimeInterval { -1 }

    public static func make(windows: [ClosedRange<TimeInterval>], times: [TimeInterval],
                            timeOffset: TimeInterval) -> PlaybackTimeMap {
        PlaybackTimeMap(segments: [Segment(sourceStart: -1, sourceEnd: -1, displayStart: -1, firstFrame: -1, lastFrame: -1)])
    }

    public init(segments: [Range<TimeInterval>], frameTimes: [TimeInterval]) {
        self.init(segments: [Segment(sourceStart: -1, sourceEnd: -1, displayStart: -1, firstFrame: -1, lastFrame: -1)])
    }

    public func displayTime(forSource source: TimeInterval) -> TimeInterval? { nil }
    public func sourceTime(forDisplay display: TimeInterval) -> TimeInterval? { nil }
    public func overlaySourceTime(forDisplay display: TimeInterval) -> TimeInterval? { nil }
    public func nearestDisplayTime(forSource source: TimeInterval) -> TimeInterval { -1 }
}
