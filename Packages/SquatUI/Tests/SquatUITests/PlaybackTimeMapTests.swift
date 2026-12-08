import Foundation
import Testing
@testable import SquatUI

/// T1 acceptance for `PlaybackTimeMap`. Windows are in analysed time; segments, frames and the map
/// are in source player time (analysed time + `timeOffset`). Segment boundaries are the midpoints between
/// adjacent analysed frames (design item 2); segments are half-open `[start, end)`.
@Suite("PlaybackTimeMap")
struct PlaybackTimeMapTests {
    static let offset = 0.5
    static let tol = 1e-9

    /// 300 frames at 30 fps, analysed time i/30.
    static let times30: [TimeInterval] = (0..<300).map { Double($0) / 30 }

    /// Deterministic variable frame rate: intervals cycle 1/24, 1/30, 1/60.
    static let timesVFR: [TimeInterval] = {
        var t = 0.0
        var out: [TimeInterval] = []
        for i in 0..<300 {
            out.append(t)
            t += [1.0 / 24, 1.0 / 30, 1.0 / 60][i % 3]
        }
        return out
    }()

    static func mid(_ times: [TimeInterval], _ i: Int) -> TimeInterval {
        (times[i] + times[i + 1]) / 2 + offset
    }

    /// Windows spanning frame indices (a1...b1) and (a2...b2) of `times`.
    static func windows(_ times: [TimeInterval], _ a1: Int, _ b1: Int, _ a2: Int, _ b2: Int) -> [ClosedRange<TimeInterval>] {
        [times[a1]...times[b1], times[a2]...times[b2]]
    }

    static func twoWindowMap(_ times: [TimeInterval] = times30) -> PlaybackTimeMap {
        PlaybackTimeMap.make(windows: windows(times, 60, 120, 180, 240), times: times, timeOffset: offset)
    }

    struct Shape: Error {}
    static func two(_ map: PlaybackTimeMap) throws -> (PlaybackTimeMap.Segment, PlaybackTimeMap.Segment) {
        guard map.segments.count == 2 else {
            Issue.record("expected 2 segments, got \(map.segments.count)")
            throw Shape()
        }
        return (map.segments[0], map.segments[1])
    }

    // MARK: identity

    @Test func noWindowsIsIdentity() {
        let map = PlaybackTimeMap.make(windows: [], times: Self.times30, timeOffset: Self.offset)
        #expect(map.isIdentity)
        #expect(map == PlaybackTimeMap.identity)
        #expect(PlaybackTimeMap.identity.isIdentity)
        #expect(map.segments.isEmpty)
        #expect(map.displayDuration == 0)  // the model passes the asset duration through
        for t in [0.0, 0.5, 3.25, 99.0] {
            #expect(map.displayTime(forSource: t) == t)
            #expect(map.sourceTime(forDisplay: t) == t)
            #expect(map.overlaySourceTime(forDisplay: t) == t)
            #expect(map.nearestDisplayTime(forSource: t) == t)
        }
        #expect(map.displayTime(forSource: .nan) == nil)
        #expect(map.sourceTime(forDisplay: .nan) == nil)
        #expect(map.sourceTime(forDisplay: .infinity) == nil)
        #expect(map.overlaySourceTime(forDisplay: -.infinity) == nil)
    }

    @Test func windowsContainingNoFramesAreIdentity() {
        let map = PlaybackTimeMap.make(windows: [100.0...101.0], times: Self.times30, timeOffset: Self.offset)
        #expect(map.isIdentity)
    }

    @Test func emptySegmentsAreIdentity() {
        #expect(PlaybackTimeMap(segments: [], frameTimes: Self.times30).isIdentity)
    }

    // MARK: one window, non-zero offset

    @Test func oneWindowWithNonZeroOriginalStart() throws {
        let t = Self.times30
        let map = PlaybackTimeMap.make(windows: [t[60]...t[120]], times: t, timeOffset: Self.offset)
        #expect(!map.isIdentity)
        let seg = try #require(map.segments.first)
        #expect(map.segments.count == 1)
        #expect(abs(seg.sourceStart - Self.mid(t, 59)) < Self.tol)
        #expect(abs(seg.sourceEnd - Self.mid(t, 120)) < Self.tol)
        #expect(seg.displayStart == 0)
        #expect(abs(seg.firstFrame - (t[60] + Self.offset)) < Self.tol)
        #expect(abs(seg.lastFrame - (t[120] + Self.offset)) < Self.tol)
        #expect(abs(map.displayDuration - (seg.sourceEnd - seg.sourceStart)) < Self.tol)
        // Source time of a frame maps to its offset from the segment start.
        let d = try #require(map.displayTime(forSource: t[90] + Self.offset))
        #expect(abs(d - (t[90] + Self.offset - seg.sourceStart)) < Self.tol)
        // The window's first analysed time WITHOUT the offset is before the segment: not shown.
        // (t[90] = 3.0 s would still be inside [2.483, 4.517), so it cannot pin this.)
        #expect(map.displayTime(forSource: t[60]) == nil)
    }

    @Test func windowAtClipStartAndEndExtendsHalfAnIntervalAndClampsToTheClip() throws {
        let t = Self.times30
        let map = PlaybackTimeMap.make(windows: [t[0]...t[299]], times: t, timeOffset: Self.offset)
        let seg = try #require(map.segments.first)
        #expect(abs(seg.sourceStart - Self.offset) < Self.tol)  // mirror would fall below the clip start
        #expect(abs(seg.sourceEnd - (t[299] + Self.offset + 1.0 / 60)) < Self.tol)
        #expect(abs(seg.firstFrame - Self.offset) < Self.tol)
    }

    // MARK: the join

    @Test func joinBetweenTwoWindowsIsHalfOpen() throws {
        let t = Self.times30
        let map = Self.twoWindowMap()
        let (s1, s2) = try Self.two(map)
        #expect(abs(s1.sourceStart - Self.mid(t, 59)) < Self.tol)
        #expect(abs(s1.sourceEnd - Self.mid(t, 120)) < Self.tol)
        #expect(abs(s2.sourceStart - Self.mid(t, 179)) < Self.tol)
        #expect(abs(s2.sourceEnd - Self.mid(t, 240)) < Self.tol)
        let d1 = s1.sourceEnd - s1.sourceStart
        #expect(s1.displayStart == 0)
        #expect(abs(s2.displayStart - d1) < Self.tol)
        #expect(abs(map.displayDuration - (d1 + (s2.sourceEnd - s2.sourceStart))) < Self.tol)

        // Display time at the join belongs to the later segment.
        let atJoin = try #require(map.sourceTime(forDisplay: s2.displayStart))
        #expect(abs(atJoin - s2.sourceStart) < Self.tol)
        // Just before it, just under the earlier segment's end.
        let before = try #require(map.sourceTime(forDisplay: s2.displayStart - 1e-9))
        #expect(before < s1.sourceEnd)
        #expect(abs(before - (s1.sourceEnd - 1e-9)) < 1e-10)

        // Half-open in source time.
        #expect(map.displayTime(forSource: s1.sourceEnd) == nil)
        let justIn = try #require(map.displayTime(forSource: s1.sourceEnd - 1e-9))
        #expect(abs(justIn - (s2.displayStart - 1e-9)) < 1e-10)
        let start2 = try #require(map.displayTime(forSource: s2.sourceStart))
        #expect(abs(start2 - s2.displayStart) < Self.tol)
        let start1 = try #require(map.displayTime(forSource: s1.sourceStart))
        #expect(start1 == 0)
        // The gap, and outside the clip.
        #expect(map.displayTime(forSource: (s1.sourceEnd + s2.sourceStart) / 2) == nil)
        #expect(map.displayTime(forSource: 0) == nil)
        #expect(map.displayTime(forSource: s2.sourceEnd) == nil)
        #expect(map.displayTime(forSource: 1000) == nil)
    }

    @Test func oneAnalysedFrameBetweenWindowsKeepsSegmentsApart() throws {
        let t = Self.times30
        // Frame 121 belongs to no window; windows are frames 60...120 and 122...180.
        let map = PlaybackTimeMap.make(windows: Self.windows(t, 60, 120, 122, 180), times: t, timeOffset: Self.offset)
        let (s1, s2) = try Self.two(map)
        #expect(s1.sourceEnd < s2.sourceStart)
        #expect(abs(s1.sourceEnd - Self.mid(t, 120)) < Self.tol)
        #expect(abs(s2.sourceStart - Self.mid(t, 121)) < Self.tol)
        // The lone trimmed frame is not shown, and neither is any half-frame beside it.
        #expect(map.displayTime(forSource: t[121] + Self.offset) == nil)
        #expect(map.displayTime(forSource: t[120] + Self.offset) != nil)
        #expect(map.displayTime(forSource: t[122] + Self.offset) != nil)
    }

    @Test func windowsWithNoFrameBetweenThemMergeIntoOneSegment() throws {
        let t = Self.times30
        let map = PlaybackTimeMap.make(windows: Self.windows(t, 60, 120, 121, 180), times: t, timeOffset: Self.offset)
        #expect(map.segments.count == 1)
        let seg = try #require(map.segments.first)
        #expect(abs(seg.sourceStart - Self.mid(t, 59)) < Self.tol)
        #expect(abs(seg.sourceEnd - Self.mid(t, 180)) < Self.tol)
    }

    // MARK: frame round trip

    @Test(arguments: [0, 1])
    func inWindowFramesRoundTripAndTrimmedFramesMapToNil(which: Int) throws {
        let t = which == 0 ? Self.times30 : Self.timesVFR
        let map = PlaybackTimeMap.make(windows: Self.windows(t, 40, 110, 150, 230), times: t, timeOffset: Self.offset)
        #expect(map.segments.count == 2)
        for i in t.indices {
            let source = t[i] + Self.offset
            let inWindow = (40...110).contains(i) || (150...230).contains(i)
            if inWindow {
                let d = try #require(map.displayTime(forSource: source), "frame \(i)")
                let back = try #require(map.sourceTime(forDisplay: d))
                #expect(abs(back - source) < Self.tol, "frame \(i)")
                let overlay = try #require(map.overlaySourceTime(forDisplay: d))
                #expect(abs(overlay - source) < Self.tol, "frame \(i)")
                #expect(abs(map.nearestDisplayTime(forSource: source) - d) < Self.tol)
            } else {
                #expect(map.displayTime(forSource: source) == nil, "frame \(i)")
            }
        }
    }

    // MARK: display start times and duration

    @Test(arguments: [0, 1])
    func displayStartsAreStrictlyIncreasingAndContiguous(which: Int) {
        let t = which == 0 ? Self.times30 : Self.timesVFR
        let map = PlaybackTimeMap.make(
            windows: [t[10]...t[40], t[60]...t[90], t[93]...t[150], t[200]...t[299]], times: t, timeOffset: Self.offset)
        #expect(map.segments.count == 4)
        #expect(map.segments.first?.displayStart == 0)
        for i in 1..<map.segments.count {
            let prev = map.segments[i - 1], cur = map.segments[i]
            #expect(cur.displayStart > prev.displayStart)
            #expect(abs(cur.displayStart - (prev.displayStart + prev.duration)) < Self.tol)
            #expect(cur.sourceStart > prev.sourceEnd - Self.tol)  // never overlapping
        }
        guard let last = map.segments.last else { return }
        #expect(abs(map.displayDuration - (last.displayStart + last.duration)) < Self.tol)
    }

    // MARK: overlay snap

    @Test func overlaySnapsIntoTheSegmentsFrameRange() throws {
        let t = Self.times30
        let map = Self.twoWindowMap()
        let (s1, s2) = try Self.two(map)
        let first1 = t[60] + Self.offset, last1 = t[120] + Self.offset
        let first2 = t[180] + Self.offset, last2 = t[240] + Self.offset
        // Segment start is half an interval before the first frame: snap forward to it.
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: 0)) - first1) < Self.tol)
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: s2.displayStart)) - first2) < Self.tol)
        // Just before the join: the last frame of window 1, never a trimmed frame or nothing.
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: s2.displayStart - 1e-9)) - last1) < Self.tol)
        // Past the end: the last frame.
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: map.displayDuration)) - last2) < Self.tol)
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: map.displayDuration + 5)) - last2) < Self.tol)
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: -3)) - first1) < Self.tol)
        // Inside, away from the edges, it equals sourceTime.
        let mid = s1.displayStart + 0.5
        #expect(abs(try #require(map.overlaySourceTime(forDisplay: mid)) - (s1.sourceStart + 0.5)) < Self.tol)
        // Always inside some segment's frame range.
        for k in 0...200 {
            let d = map.displayDuration * Double(k) / 200
            let o = try #require(map.overlaySourceTime(forDisplay: d))
            let ok = map.segments.contains { o >= $0.firstFrame - Self.tol && o <= $0.lastFrame + Self.tol }
            #expect(ok, "display \(d) -> \(o)")
        }
    }

    // MARK: clamps, NaN, infinity

    @Test func sourceTimeClampsToTheFirstStartAndLastEnd() throws {
        let map = Self.twoWindowMap()
        let (first, last) = try Self.two(map)
        #expect(try #require(map.sourceTime(forDisplay: 0)) == first.sourceStart)
        #expect(try #require(map.sourceTime(forDisplay: -1)) == first.sourceStart)
        #expect(try #require(map.sourceTime(forDisplay: -1e9)) == first.sourceStart)
        #expect(abs(try #require(map.sourceTime(forDisplay: map.displayDuration)) - last.sourceEnd) < Self.tol)
        #expect(abs(try #require(map.sourceTime(forDisplay: map.displayDuration + 10)) - last.sourceEnd) < Self.tol)
        #expect(abs(try #require(map.sourceTime(forDisplay: 1e9)) - last.sourceEnd) < Self.tol)
    }

    @Test func nonFiniteInputsReturnNilWithoutCrashing() {
        let map = Self.twoWindowMap()
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(map.sourceTime(forDisplay: bad) == nil)
            #expect(map.overlaySourceTime(forDisplay: bad) == nil)
            #expect(map.displayTime(forSource: bad) == nil)
        }
        // nearestDisplayTime is non-optional: NaN and -inf give 0, +inf the last frame.
        let lastFrameDisplay = map.nearestDisplayTime(forSource: 1e9)
        #expect(map.nearestDisplayTime(forSource: .nan) == 0)
        #expect(map.nearestDisplayTime(forSource: -.infinity) == 0)
        #expect(map.nearestDisplayTime(forSource: .infinity) == lastFrameDisplay)
    }

    // MARK: nearestDisplayTime

    @Test func nearestDisplayTimeSnapsForwardAcrossGapsAndClampsAtTheEnds() throws {
        let t = Self.times30
        let map = Self.twoWindowMap()
        let (s1, s2) = try Self.two(map)
        // Inside a segment: exact.
        let inside = t[100] + Self.offset
        #expect(abs(map.nearestDisplayTime(forSource: inside) - (inside - s1.sourceStart)) < Self.tol)
        // A gap snaps forward to the next segment's start (= the join).
        #expect(abs(map.nearestDisplayTime(forSource: t[150] + Self.offset) - s2.displayStart) < Self.tol)
        // The exclusive end of segment 1 is in the gap too.
        #expect(abs(map.nearestDisplayTime(forSource: s1.sourceEnd) - s2.displayStart) < Self.tol)
        // Before the first segment: its start.
        #expect(map.nearestDisplayTime(forSource: 0) == 0)
        #expect(map.nearestDisplayTime(forSource: -5) == 0)
        // After the last: the last frame (not the exclusive end).
        let lastFrame = t[240] + Self.offset
        let expected = s2.displayStart + (lastFrame - s2.sourceStart)
        #expect(abs(map.nearestDisplayTime(forSource: t[280] + Self.offset) - expected) < Self.tol)
        #expect(abs(map.nearestDisplayTime(forSource: s2.sourceEnd) - expected) < Self.tol)
        #expect(map.nearestDisplayTime(forSource: 1e6) == map.nearestDisplayTime(forSource: s2.sourceEnd))
    }

    // MARK: constructors

    @Test(arguments: [0, 1])
    func constructorsAgree(which: Int) throws {
        let t = which == 0 ? Self.times30 : Self.timesVFR
        let made = PlaybackTimeMap.make(windows: Self.windows(t, 30, 100, 140, 220), times: t, timeOffset: Self.offset)
        let ranges = made.segments.map { $0.sourceStart..<$0.sourceEnd }
        let rebuilt = PlaybackTimeMap(segments: ranges, frameTimes: t.map { $0 + Self.offset })
        #expect(made == rebuilt)
        let (r1, r2) = try Self.two(rebuilt)
        // firstFrame/lastFrame are the first/last frame inside each half-open range.
        #expect(abs(r1.firstFrame - (t[30] + Self.offset)) < Self.tol)
        #expect(abs(r2.lastFrame - (t[220] + Self.offset)) < Self.tol)
        #expect(made != PlaybackTimeMap.identity)
    }

    @Test func differentWindowsGiveUnequalMaps() {
        let t = Self.times30
        let a = PlaybackTimeMap.make(windows: [t[60]...t[120]], times: t, timeOffset: 0)
        let b = PlaybackTimeMap.make(windows: [t[60]...t[121]], times: t, timeOffset: 0)
        #expect(a != b)
        #expect(a == PlaybackTimeMap.make(windows: [t[60]...t[120]], times: t, timeOffset: 0))
    }

    // MARK: follow-ups: hardened init, single-frame fallback, nextDown guard

    static let frames10: [TimeInterval] = (0..<10).map { Double($0) / 10 }  // 0.0, 0.1, ... 0.9

    @Test func overlappingStoredRangesAreClippedToThePreviousEnd() throws {
        // Unsorted, the second overlaps the first: its start is clipped up to 0.35.
        let map = PlaybackTimeMap(segments: [0.25..<0.55, 0.05..<0.35], frameTimes: Self.frames10)
        let (s1, s2) = try Self.two(map)
        #expect(s1.sourceStart == 0.05 && s1.sourceEnd == 0.35)
        #expect(s2.sourceStart == 0.35 && s2.sourceEnd == 0.55)
        #expect(s1.firstFrame == 0.1 && s1.lastFrame == 0.3)
        #expect(s2.firstFrame == 0.4 && s2.lastFrame == 0.5)  // 0.3 now belongs to segment 1 only
        #expect(abs(s2.displayStart - s1.duration) < Self.tol)
        #expect(abs(map.displayDuration - 0.5) < Self.tol)
    }

    @Test func storedRangeInsideThePreviousOneIsDropped() throws {
        let map = PlaybackTimeMap(segments: [0.05..<0.55, 0.15..<0.45], frameTimes: Self.frames10)
        #expect(map.segments.count == 1)
        let seg = try #require(map.segments.first)
        #expect(seg.sourceStart == 0.05 && seg.sourceEnd == 0.55)
    }

    @Test func overlapThatLeavesNoFrameIsDropped() throws {
        // Clipped to [0.55, 0.58): no frame left.
        let map = PlaybackTimeMap(segments: [0.05..<0.55, 0.45..<0.58, 0.65..<0.85], frameTimes: Self.frames10)
        let (s1, s2) = try Self.two(map)
        #expect(s1.sourceEnd == 0.55)
        #expect(s2.sourceStart == 0.65 && s2.firstFrame == 0.7 && s2.lastFrame == 0.8)
        #expect(abs(s2.displayStart - s1.duration) < Self.tol)
    }

    @Test func touchingStoredRangesStayHalfOpen() throws {
        let map = PlaybackTimeMap(segments: [0.05..<0.35, 0.35..<0.55], frameTimes: Self.frames10)
        let (s1, s2) = try Self.two(map)
        #expect(s1.sourceEnd == s2.sourceStart)
        #expect(s1.lastFrame == 0.3 && s2.firstFrame == 0.4)
        // The shared point belongs to the later segment.
        let atJoin = try #require(map.displayTime(forSource: 0.35))
        #expect(abs(atJoin - s2.displayStart) < Self.tol)
        #expect(abs(s2.displayStart - s1.duration) < Self.tol)
    }

    @Test func storedRangeWithNoFrameIsDropped() throws {
        let map = PlaybackTimeMap(segments: [0.05..<0.25, 0.31..<0.39, 0.45..<0.65], frameTimes: Self.frames10)
        let (s1, s2) = try Self.two(map)
        #expect(s1.sourceStart == 0.05 && s2.sourceStart == 0.45)
        #expect(abs(s2.displayStart - s1.duration) < Self.tol)
        #expect(map.displayTime(forSource: 0.35) == nil)
    }

    @Test func oneFrameClipUsesTheSingleFrameHalfInterval() throws {
        let map = PlaybackTimeMap.make(windows: [0.0...0.0], times: [0.0], timeOffset: Self.offset)
        let seg = try #require(map.segments.first)
        #expect(map.segments.count == 1)
        #expect(seg.sourceStart == Self.offset)
        #expect(abs(seg.sourceEnd - (Self.offset + PlaybackTimeMap.singleFrameHalfInterval)) < Self.tol)
        #expect(abs(PlaybackTimeMap.singleFrameHalfInterval - 1.0 / 60) < Self.tol)
        #expect(seg.firstFrame == Self.offset && seg.lastFrame == Self.offset)
        #expect(try #require(map.displayTime(forSource: Self.offset)) == 0)
        #expect(map.nearestDisplayTime(forSource: 100) == 0)
        #expect(try #require(map.overlaySourceTime(forDisplay: map.displayDuration)) == Self.offset)
    }

    @Test func nonZeroFirstAnalysedTimeKeptStartsAtThatFrame() throws {
        // One frame at analysed 0.2 s: the segment starts at the frame (no mirror below it).
        let single = PlaybackTimeMap.make(windows: [0.0...1.0], times: [0.2], timeOffset: Self.offset)
        let seg = try #require(single.segments.first)
        #expect(abs(seg.sourceStart - (0.2 + Self.offset)) < Self.tol)
        #expect(abs(seg.sourceEnd - (0.2 + Self.offset + 1.0 / 60)) < Self.tol)
        // Several frames from analysed 0.2 s, the first kept: start is that frame, not a mirrored half interval.
        let times = (0..<30).map { 0.2 + Double($0) / 30 }
        let multi = PlaybackTimeMap.make(windows: [times[0]...times[10]], times: times, timeOffset: Self.offset)
        let m = try #require(multi.segments.first)
        #expect(abs(m.sourceStart - (times[0] + Self.offset)) < Self.tol)
        #expect(abs(m.sourceEnd - ((times[10] + times[11]) / 2 + Self.offset)) < Self.tol)
    }

    @Test(arguments: [0, 1])
    func oneUlpBelowAJoinStaysInTheEarlierSegment(which: Int) throws {
        let t = which == 0 ? Self.times30 : Self.timesVFR
        let map = Self.twoWindowMap(t)
        let (s1, s2) = try Self.two(map)
        let d = s2.displayStart.nextDown
        let source = try #require(map.sourceTime(forDisplay: d))
        #expect(source < s1.sourceEnd)
        #expect(map.displayTime(forSource: source) != nil)
        let overlay = try #require(map.overlaySourceTime(forDisplay: d))
        #expect(overlay == s1.lastFrame)
    }
}
