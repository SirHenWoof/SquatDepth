import Foundation

/// Pure mapping between the player's *display time* (what the scrubber, readout and seeks use when a trimmed
/// composition is loaded) and *source player time* (what the overlay and markers use: analysed time +
/// `candidates.originalStartTime`).
///
/// Contract (pinned by `PlaybackTimeMapTests`):
/// - **Identity.** No segments means no trimming: `isIdentity`, `displayDuration == 0` (the caller passes the
///   asset duration through), and every finite input maps to itself. Non-finite inputs return nil
///   (`nearestDisplayTime`, which is non-optional, returns 0 for them).
/// - **Segments** are half-open `[sourceStart, sourceEnd)` in source player time, sorted and never overlapping
///   (`make` never produces touching segments; `init(segments:frameTimes:)` keeps touching stored ranges), each holding at least one analysed frame (`firstFrame`/`lastFrame`, inclusive). Display starts are
///   contiguous from 0: `segments[k].displayStart == segments[k-1].displayEnd`; `displayDuration` is the last
///   segment's `displayEnd`.
/// - **Edges (`make`).** A window keeps the analysed frames it contains (closed range, analysed time). Runs of kept
///   frames with no dropped frame between them form one segment, so adjacent windows merge. An interior edge is the
///   midpoint between the adjacent analysed frames, so rounding can never drop or duplicate a frame and a lone
///   trimmed frame keeps two segments apart. If the clip's first frame is kept the segment starts at it (=
///   `timeOffset` when the first analysed time is 0); if the last frame is kept the segment ends half the previous
///   interval after it (1/60 s when the clip has a single frame).
/// - **`displayTime(forSource:)`**: nil in a gap, before the first segment, and at or after a segment's
///   exclusive end.
/// - **`sourceTime(forDisplay:)`**: linear inside a segment; a display time at a join belongs to the later
///   segment; clamps to `[first.sourceStart, last.sourceEnd]`.
/// - **`overlaySourceTime(forDisplay:)`**: as `sourceTime`, then clamped into that segment's
///   `[firstFrame, lastFrame]` (below 0 gives the first frame, at or past the duration the last frame), so the
///   overlay never shows a half-frame of nothing at a join.
/// - **`nearestDisplayTime(forSource:)`**: exact inside a segment; a gap snaps forward to the next segment's
///   display start; before the first segment (and NaN, -inf) gives 0; at or after the last segment's end (and +inf)
///   gives the display time of the last frame.
/// - `make(windows:times:timeOffset:)` builds its ranges and then calls `init(segments:frameTimes:)`, so both
///   constructors give equal maps for the same input. Lookups are binary searches (clips have thousands of frames).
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

    /// End extension used when the clip has a single analysed frame (half a 30 fps interval).
    static let singleFrameHalfInterval: TimeInterval = 1.0 / 60

    public var isIdentity: Bool { segments.isEmpty }
    public var displayDuration: TimeInterval { segments.last?.displayEnd ?? 0 }

    /// - Parameters:
    ///   - windows: analysis windows in analysed time (closed ranges).
    ///   - times: analysed frame times (analysed time); non-finite values are ignored, order is normalised.
    ///   - timeOffset: added to analysed time to get source player time (`originalStartTime`).
    public static func make(windows: [ClosedRange<TimeInterval>], times: [TimeInterval],
                            timeOffset: TimeInterval) -> PlaybackTimeMap {
        let analysed = times.filter(\.isFinite).sorted()
        guard !windows.isEmpty, !analysed.isEmpty else { return .identity }
        var kept = [Bool](repeating: false, count: analysed.count)
        for window in windows {
            let lo = lowerBound(analysed, window.lowerBound)
            let hi = upperBound(analysed, window.upperBound)  // exclusive
            if lo < hi { for i in lo..<hi { kept[i] = true } }
        }
        let source = analysed.map { $0 + timeOffset }
        let last = source.count - 1
        var ranges: [Range<TimeInterval>] = []
        var i = 0
        while i <= last {
            guard kept[i] else { i += 1; continue }
            var j = i
            while j < last, kept[j + 1] { j += 1 }
            let start = i == 0 ? source[0] : (source[i - 1] + source[i]) / 2
            let end: TimeInterval
            if j < last {
                end = (source[j] + source[j + 1]) / 2
            } else if j > 0 {
                end = source[j] + (source[j] - source[j - 1]) / 2
            } else {
                end = source[j] + singleFrameHalfInterval
            }
            if start < end { ranges.append(start..<end) }
            i = j + 1
        }
        return PlaybackTimeMap(segments: ranges, frameTimes: source)
    }

    /// Rebuilds a map from stored source ranges (history). `frameTimes` are analysed frames in source player time.
    /// Ranges that are empty, non-finite or contain no frame are dropped. After sorting by start, a range that
    /// overlaps the previous kept segment has its start clipped up to that segment's end (a touching range is kept
    /// as is; half-open, the shared point belongs to the later one) and is dropped if nothing, or no frame, is left.
    /// Display starts are recomputed, so segments never overlap and display starts are contiguous.
    public init(segments ranges: [Range<TimeInterval>], frameTimes: [TimeInterval]) {
        let frames = frameTimes.filter(\.isFinite).sorted()
        let sorted = ranges
            .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }
        var built: [Segment] = []
        var display: TimeInterval = 0
        for range in sorted {
            // Stored data may overlap: clip the start up to the previous kept segment's end; drop it if nothing is left.
            let start = max(range.lowerBound, built.last?.sourceEnd ?? -.infinity)
            guard start < range.upperBound else { continue }
            let lo = Self.lowerBound(frames, start)
            let hi = Self.lowerBound(frames, range.upperBound)  // first frame >= end: exclusive
            guard lo < hi else { continue }
            let segment = Segment(sourceStart: start, sourceEnd: range.upperBound, displayStart: display,
                                  firstFrame: frames[lo], lastFrame: frames[hi - 1])
            built.append(segment)
            display = segment.displayEnd
        }
        self.init(segments: built)
    }

    public func displayTime(forSource source: TimeInterval) -> TimeInterval? {
        guard source.isFinite else { return nil }
        if isIdentity { return source }
        guard let k = lastIndex(where: { $0.sourceStart <= source }) else { return nil }
        let seg = segments[k]
        guard source < seg.sourceEnd else { return nil }
        return seg.displayStart + (source - seg.sourceStart)
    }

    public func sourceTime(forDisplay display: TimeInterval) -> TimeInterval? {
        guard display.isFinite else { return nil }
        if isIdentity { return display }
        guard let (seg, k) = segment(forDisplay: display) else {
            return display <= 0 ? segments[0].sourceStart : segments[segments.count - 1].sourceEnd
        }
        let value = seg.sourceStart + (display - seg.displayStart)
        // Rounding must never push a non-last segment's time into the following gap.
        return k < segments.count - 1 ? min(value, seg.sourceEnd.nextDown) : min(value, seg.sourceEnd)
    }

    public func overlaySourceTime(forDisplay display: TimeInterval) -> TimeInterval? {
        guard display.isFinite else { return nil }
        if isIdentity { return display }
        guard let (seg, _) = segment(forDisplay: display) else {
            return display <= 0 ? segments[0].firstFrame : segments[segments.count - 1].lastFrame
        }
        let value = seg.sourceStart + (display - seg.displayStart)
        return min(max(value, seg.firstFrame), seg.lastFrame)
    }

    public func nearestDisplayTime(forSource source: TimeInterval) -> TimeInterval {
        if source.isNaN { return 0 }
        if isIdentity { return source.isFinite ? source : 0 }
        let lastSeg = segments[segments.count - 1]
        let lastFrameDisplay = lastSeg.displayStart + (lastSeg.lastFrame - lastSeg.sourceStart)
        guard let k = lastIndex(where: { $0.sourceStart <= source }) else { return 0 }
        let seg = segments[k]
        if source < seg.sourceEnd { return seg.displayStart + (source - seg.sourceStart) }
        return k + 1 < segments.count ? segments[k + 1].displayStart : lastFrameDisplay
    }

    // MARK: search

    /// The segment containing `display` in `[displayStart, displayEnd)` (a join belongs to the later one);
    /// nil when `display` is below 0, or at or past `displayDuration`.
    private func segment(forDisplay display: TimeInterval) -> (Segment, Int)? {
        guard display >= 0, display < displayDuration,
              let k = lastIndex(where: { $0.displayStart <= display }) else { return nil }
        return (segments[k], k)
    }

    /// Index of the last segment satisfying a predicate that is true for a prefix of `segments`.
    private func lastIndex(where isBefore: (Segment) -> Bool) -> Int? {
        var lo = 0, hi = segments.count  // first index where the predicate is false
        while lo < hi {
            let mid = (lo + hi) / 2
            if isBefore(segments[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// First index with `values[i] >= x` (values sorted ascending).
    static func lowerBound(_ values: [TimeInterval], _ x: TimeInterval) -> Int {
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if values[mid] < x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// First index with `values[i] > x` (values sorted ascending).
    static func upperBound(_ values: [TimeInterval], _ x: TimeInterval) -> Int {
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if values[mid] <= x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
