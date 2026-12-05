import CoreMedia
import Foundation
import SquatCore
import Testing
@testable import SquatUI

// Milestone 4 (T5): frame lookup, frame stepping and seek targets (D9 as CORRECTED after T1):
// - nearest analysed frame AT OR BEFORE the player time, within tolerance max(1.5 x median interval, 0.05 s),
//   with a 1e-4 s matching margin; NO leading hold (T1 measured: an empty leading edit shows no image and the
//   reader's 0.0 sample is black, so a time inside a leading gap draws nothing);
// - seek target CMTime(value: ceil(t * 1e6), timescale: 1_000_000), always >= the frame time and < +1e-5 s;
// - previous/next analysed frame for stepping.
// The offset (CandidateSet.originalStartTime) is 0 for every real clip; 0.25 is unit-level only.

// MARK: - Helpers

private let offsets: [Double] = [0, 0.25]

/// A frame with a visible skeleton (one measured-side segment and joint), or an empty one.
private func frame(_ time: TimeInterval, detected: Bool = true) -> OverlayFrame {
    guard detected else { return OverlayFrame(time: time) }
    let a = NormalizedPoint(x: 0.5, y: 0.5), b = NormalizedPoint(x: 0.55, y: 0.3)
    return OverlayFrame(
        time: time, segments: [OverlaySegment(from: .leftHip, to: .leftKnee, a: a, b: b, isMeasuredSide: true)],
        joints: [OverlayJoint(joint: .leftHip, point: a, isMeasuredSide: true)], hasDetection: true)
}

private func timeline(_ times: [TimeInterval], offset: Double = 0) -> OverlayTimeline {
    OverlayTimeline(frames: times.map { frame($0) }, timeOffset: offset)
}

private func uniform(_ count: Int, fps: Double, start: Double = 0) -> [TimeInterval] {
    (0..<count).map { start + Double($0) / fps }
}

/// Reference lookup by linear scan (the rule in the contract, written the obvious way).
private func referenceIndex(_ times: [TimeInterval], tolerance: Double, analysed t: Double) -> Int? {
    guard let i = times.lastIndex(where: { $0 <= t + OverlayTimeline.matchingMargin }) else { return nil }
    return t - times[i] <= tolerance ? i : nil
}

// MARK: - Tolerance

@Suite("Overlay timeline: hold tolerance")
struct OverlayHoldToleranceTests {
    @Test func constants() {
        #expect(OverlayTimeline.matchingMargin == 1e-4)
        #expect(OverlayTimeline.minimumHoldTolerance == 0.05)
    }

    @Test func thirtyFpsIsOnePointFiveIntervals() {
        let tol = OverlayTimeline.holdTolerance(forFrameTimes: uniform(90, fps: 30))
        #expect(abs(tol - 0.05) < 1e-9, "1.5/30 = 0.05; got \(tol)")
        let t24 = OverlayTimeline.holdTolerance(forFrameTimes: uniform(90, fps: 24))
        #expect(abs(t24 - 1.5 / 24) < 1e-9, "got \(t24)")
        let t10 = OverlayTimeline.holdTolerance(forFrameTimes: uniform(30, fps: 10))
        #expect(abs(t10 - 0.15) < 1e-9, "got \(t10)")
    }

    @Test func highFrameRatesAreFlooredAtFiftyMilliseconds() {
        for fps in [60.0, 120, 240] {
            let tol = OverlayTimeline.holdTolerance(forFrameTimes: uniform(200, fps: fps))
            #expect(abs(tol - 0.05) < 1e-12, "\(fps) fps: \(tol)")
        }
    }

    @Test func variableFrameRateUsesTheMedianInterval() {
        // Intervals 0.1, 0.1, 0.1, 0.02, 0.02, 0.3: median 0.1 (upper and lower median agree) -> 0.15.
        let times = [0, 0.1, 0.2, 0.3, 0.32, 0.34, 0.64]
        let tol = OverlayTimeline.holdTolerance(forFrameTimes: times)
        #expect(abs(tol - 0.15) < 1e-9, "got \(tol)")
        #expect(abs(OverlayTimeline(frames: times.map { frame($0) }).holdTolerance - 0.15) < 1e-9, "init derives it")
    }

    @Test func evenIntervalCountUsesTheUpperMedian() {
        // Intervals 0.02, 0.04, 0.1, 0.2: upper median 0.1 -> 0.15; lower median 0.04 -> 0.06;
        // mean of the two middle values 0.07 -> 0.105.
        let times = [0, 0.02, 0.06, 0.16, 0.36]
        let tol = OverlayTimeline.holdTolerance(forFrameTimes: times)
        #expect(abs(tol - 0.15) < 1e-9, "upper median; got \(tol)")
        let t = OverlayTimeline(frames: times.map { frame($0) })
        #expect(abs(t.holdTolerance - 0.15) < 1e-9, "init derives it")
        // 0.12 s after the frame at 0.16 (the next is at 0.36): held only with the upper-median tolerance.
        #expect(t.frameIndex(atPlayerTime: 0.16 + 0.12) == 3, "nil with the lower median (0.06) or the mean (0.105)")
        #expect(t.frameIndex(atPlayerTime: 0.16 + 0.16) == nil, "past 0.15")
    }

    @Test func fewerThanTwoFramesUsesTheFloor() {
        #expect(OverlayTimeline.holdTolerance(forFrameTimes: []) == 0.05)
        #expect(OverlayTimeline.holdTolerance(forFrameTimes: [1.0]) == 0.05)
        #expect(OverlayTimeline(frames: []).holdTolerance == 0.05)
    }

    @Test func aSingleHugeLeadingGapDoesNotInflateTheTolerance() {
        // The leading-gap clip shape: black frame at 0.0, then 30 fps from 1.5 s.
        let times = [0.0] + uniform(60, fps: 30, start: 1.5)
        #expect(abs(OverlayTimeline.holdTolerance(forFrameTimes: times) - 0.05) < 1e-9)
    }
}

// MARK: - Lookup

@Suite("Overlay timeline: frame lookup")
struct OverlayFrameLookupTests {
    @Test(arguments: offsets)
    func exactFrameTimesMapToThatFrame(offset: Double) {
        let t = timeline(uniform(90, fps: 30), offset: offset)
        var bad: [Int] = []
        for i in t.frames.indices where t.frameIndex(atPlayerTime: t.frames[i].time + offset) != i { bad.append(i) }
        #expect(bad.isEmpty, "offset \(offset): frames not found at their own time: \(bad.prefix(10))")
        #expect(t.frame(atPlayerTime: t.frames[10].time + offset) == t.frames[10])
    }

    @Test(arguments: offsets)
    func justBeforeAFrameStillMapsToItWithinTheMatchingMargin(offset: Double) throws {
        let t = timeline(uniform(90, fps: 30), offset: offset)
        for i in [1, 2, 45, 89] {
            let pt = t.frames[i].time + offset
            #expect(t.frameIndex(atPlayerTime: pt - 1e-6) == i, "frame time - 1e-6 -> frame \(i)")
            #expect(t.frameIndex(atPlayerTime: pt - 0.9e-4) == i, "inside the 1e-4 margin -> frame \(i)")
            #expect(t.frameIndex(atPlayerTime: pt - 2e-4) == i - 1, "outside the margin -> previous frame")
        }
    }

    @Test(arguments: offsets)
    func betweenFramesMapsToTheEarlierOne(offset: Double) {
        let t = timeline(uniform(90, fps: 30), offset: offset)
        for i in [0, 10, 88] {
            let mid = (t.frames[i].time + t.frames[i + 1].time) / 2 + offset
            #expect(t.frameIndex(atPlayerTime: mid) == i)
            #expect(t.frameIndex(atPlayerTime: t.frames[i + 1].time + offset - 0.002) == i)
        }
    }

    @Test(arguments: offsets)
    func sixtyFpsTicksOverThirtyFpsFramesNeverMapToALaterFrame(offset: Double) throws {
        let t = timeline(uniform(300, fps: 30), offset: offset)
        var bad: [String] = []
        for k in 0..<600 {
            let tick = Double(k) / 60 + offset
            guard let i = t.frameIndex(atPlayerTime: tick) else { bad.append("tick \(k): nil"); continue }
            if i != k / 2 { bad.append("tick \(k) (\(tick)) -> frame \(i), want \(k / 2)") }
            if t.frames[i].time + offset > tick + OverlayTimeline.matchingMargin { bad.append("tick \(k) -> LATER frame \(i)") }
        }
        #expect(bad.isEmpty, "offset \(offset): \(bad.count) bad ticks; first: \(bad.prefix(5))")
    }

    @Test(arguments: offsets)
    func beforeTheFirstFrameIsNil(offset: Double) {
        let t = timeline(uniform(30, fps: 30), offset: offset)
        #expect(t.frameIndex(atPlayerTime: offset - 0.001) == nil)
        #expect(t.frameIndex(atPlayerTime: offset - 1) == nil)
        #expect(t.frameIndex(atPlayerTime: offset) == 0)
        if offset > 0 {
            // A player time equal to the ANALYSED time of frame 0 is before the frame on the player timeline.
            #expect(t.frameIndex(atPlayerTime: 0) == nil, "the offset must be subtracted")
            #expect(t.frameIndex(atPlayerTime: 0.2) == nil)
        }
    }

    @Test(arguments: offsets)
    func gapsLongerThanTheToleranceAreNil(offset: Double) throws {
        // 30 fps to 1.0 s, a 1 s gap, then 30 fps again (tolerance 0.05).
        let times = uniform(31, fps: 30) + uniform(30, fps: 30, start: 2.0)
        let t = timeline(times, offset: offset)
        try #require(abs(t.holdTolerance - 0.05) < 1e-9)
        let last = 30  // frame at 1.0 s
        #expect(t.frameIndex(atPlayerTime: 1.0 + offset + 0.04) == last, "inside the tolerance")
        #expect(t.frameIndex(atPlayerTime: 1.0 + offset + 0.06) == nil, "past the tolerance")
        #expect(t.frameIndex(atPlayerTime: 1.5 + offset) == nil)
        #expect(t.frameIndex(atPlayerTime: 2.0 + offset - 0.01) == nil, "never the LATER frame")
        #expect(t.frameIndex(atPlayerTime: 2.0 + offset) == last + 1)
    }

    @Test(arguments: offsets)
    func afterTheLastFramePlusToleranceIsNil(offset: Double) throws {
        let t = timeline(uniform(30, fps: 30), offset: offset)
        let end = try #require(t.frames.last).time + offset
        #expect(t.frameIndex(atPlayerTime: end + 0.049) == 29)
        #expect(t.frameIndex(atPlayerTime: end + 0.051) == nil)
        #expect(t.frameIndex(atPlayerTime: end + 100) == nil)
    }

    @Test func variableFrameRateToleranceIsUsedForLookups() {
        // Median interval 0.1 -> tolerance 0.15; the 0.3 s gap after 0.34 is longer than that.
        let t = timeline([0, 0.1, 0.2, 0.3, 0.32, 0.34, 0.64])
        #expect(t.frameIndex(atPlayerTime: 0.34 + 0.14) == 5)
        #expect(t.frameIndex(atPlayerTime: 0.34 + 0.16) == nil)
        #expect(t.frameIndex(atPlayerTime: 0.64) == 6)
        #expect(t.frameIndex(atPlayerTime: 0.64 + 0.14) == 6)
        #expect(t.frameIndex(atPlayerTime: 0.64 + 0.16) == nil)
    }

    @Test func emptyTimelineAndNonFiniteTimesAreNil() {
        let empty = OverlayTimeline(frames: [])
        #expect(empty.frameIndex(atPlayerTime: 0) == nil)
        #expect(empty.frame(atPlayerTime: 0) == nil)
        let t = timeline(uniform(30, fps: 30))
        #expect(t.frameIndex(atPlayerTime: .nan) == nil)
        #expect(t.frameIndex(atPlayerTime: .infinity) == nil)
        #expect(t.frameIndex(atPlayerTime: -.infinity) == nil)
    }

    @Test func playerTimeForFrameAddsTheOffset() {
        let t = timeline(uniform(30, fps: 30), offset: 0.25)
        #expect(t.playerTime(forFrameAt: 0) == 0.25)
        #expect(t.playerTime(forFrameAt: 3).map { abs($0 - (0.1 + 0.25)) < 1e-12 } == true)
        #expect(t.playerTime(forFrameAt: -1) == nil)
        #expect(t.playerTime(forFrameAt: 30) == nil)
    }
}

// MARK: - No leading hold (D9 correction)

@Suite("Overlay timeline: no leading hold")
struct OverlayNoLeadingHoldTests {
    /// The measured leading-gap clip: a BLACK frame 0 at 0.0 (no detection), then 30 fps from 1.5 s.
    static let times = [0.0] + uniform(30, fps: 30, start: 1.5)

    static func clip(frame0Detected: Bool) -> OverlayTimeline {
        OverlayTimeline(frames: times.enumerated().map { i, t in frame(t, detected: i > 0 || frame0Detected) })
    }

    @Test func insideTheLeadingGapNothingIsDrawn() throws {
        let t = Self.clip(frame0Detected: false)
        try #require(t.frames.count == 31)
        var bad: [String] = []
        var p = 0.0
        while p < 1.5 - 2e-4 {
            if let f = t.frame(atPlayerTime: p) {
                if f.hasDetection || !f.segments.isEmpty || !f.joints.isEmpty { bad.append("\(p) s draws a skeleton (frame at \(f.time))") }
                if f.time != 0 { bad.append("\(p) s maps to the frame at \(f.time)") }
            }
            p += 0.01
        }
        #expect(bad.isEmpty, "\(bad.count) gap times draw something; first: \(bad.prefix(5))")
        #expect(t.frameIndex(atPlayerTime: 0) == 0, "frame 0 itself (black, no detection)")
        #expect(t.frameIndex(atPlayerTime: 0.04) == 0, "within the tolerance of frame 0")
        #expect(t.frameIndex(atPlayerTime: 0.75) == nil)
        #expect(t.frameIndex(atPlayerTime: 1.49) == nil)
        #expect(t.frameIndex(atPlayerTime: 1.5 - 1e-6) == 1, "the first real frame, from its own time")
    }

    @Test func frameZeroIsNotHeldEvenWhenItHasASkeleton() {
        // Hypothetical: even if frame 0 at 0.0 had a detection, it is NOT held across the gap.
        let t = Self.clip(frame0Detected: true)
        for p in [0.06, 0.1, 0.75, 1.0, 1.49] {
            #expect(t.frameIndex(atPlayerTime: p) == nil, "\(p) s must not hold frame 0 or show frame 1")
        }
        #expect(t.frameIndex(atPlayerTime: 0.0) == 0)
    }
}

// MARK: - Seek targets

@Suite("Overlay timeline: seek time")
struct OverlaySeekTimeTests {
    static var frameTimeSets: [[TimeInterval]] {
        var rng = SystemIndependentRNG(seed: 7)
        var vfr: [TimeInterval] = [0]
        var tail = 0.0
        for _ in 0..<500 {
            tail += 0.012 + rng.next01() * 0.03
            vfr.append(tail)
        }
        return [
            uniform(600, fps: 30), uniform(600, fps: 30000.0 / 1001), uniform(600, fps: 60), uniform(600, fps: 24),
            uniform(300, fps: 120), vfr, [0.0] + uniform(60, fps: 30, start: 1.5), uniform(100, fps: 30, start: 3725.3),
        ]
    }

    @Test func formulaIsMicrosecondsRoundedUp() {
        for t in [0.0, 1.0, 0.1, 1.0 / 30, 1001.0 / 30000, 2.5, 3725.3, 1e-7] {
            let s = OverlayTimeline.seekTime(forPlayerTime: t)
            #expect(s.timescale == 1_000_000, "\(t)")
            #expect(s.value == Int64((t * 1_000_000).rounded(.up)), "\(t): value \(s.value)")
            #expect(s.isValid && s.isNumeric)
        }
        // A naive seconds conversion at 600 kHz can land a whole tick (1.7e-6 s) early; the rule never does.
        let early = (0..<2_000).map { 1.5 + Double($0) / 30 }.filter { t in
            CMTime(seconds: t, preferredTimescale: 600_000).seconds < t - 1e-9
        }
        #expect(!early.isEmpty, "control: the naive conversion is early for some 30 fps frame times")
        for t in early { #expect(OverlayTimeline.seekTime(forPlayerTime: t).seconds >= t - 1e-9, "\(t)") }
        #expect(OverlayTimeline.seekTime(forPlayerTime: 1.0).value == 1_000_000)
        #expect(OverlayTimeline.seekTime(forPlayerTime: 0).value == 0)
    }

    @Test(arguments: offsets)
    func seekIsAtOrAfterTheFrameAndWithinTenMicroseconds(offset: Double) {
        var bad: [String] = []
        var checked = 0
        for times in Self.frameTimeSets {
            let t = timeline(times, offset: offset)
            for i in t.frames.indices {
                guard let pt = t.playerTime(forFrameAt: i) else { bad.append("no player time \(i)"); continue }
                let s = OverlayTimeline.seekTime(forPlayerTime: pt)
                checked += 1
                // ">= the frame time" up to Double rounding: ceil(t * 1e6) can sit 1 ulp below a Double t whose
                // product rounds to an exact integer (measured: 56 of 18,000 frame times, deficit <= 5e-13 s).
                // 1e-9 s is far below one 1/600000 s tick, so this still catches a seek landing a tick early.
                if !(s.seconds >= pt - 1e-9) { bad.append("frame \(i) at \(pt): seek \(s.seconds) is BEFORE the frame") }
                if !(s.seconds < pt + 1e-5) { bad.append("frame \(i) at \(pt): seek \(s.seconds) too late") }
                if t.frameIndex(atPlayerTime: s.seconds) != i { bad.append("frame \(i): seek maps back to \(String(describing: t.frameIndex(atPlayerTime: s.seconds)))") }
                if t.seekTime(forFrameAt: i) != s { bad.append("frame \(i): seekTime(forFrameAt:) differs") }
            }
        }
        #expect(checked > 2500)
        #expect(bad.isEmpty, "offset \(offset): \(bad.count) bad seeks; first: \(bad.prefix(5))")
    }

    @Test func invalidInputsSeekToZero() {
        for t in [-1.0, -1e-9, .nan, .infinity, -.infinity] {
            #expect(OverlayTimeline.seekTime(forPlayerTime: t) == .zero, "\(t)")
        }
        let t = timeline(uniform(10, fps: 30))
        #expect(t.seekTime(forFrameAt: -1) == nil)
        #expect(t.seekTime(forFrameAt: 10) == nil)
    }
}

// MARK: - Frame stepping

@Suite("Overlay timeline: previous/next analysed frame")
struct OverlayFrameStepTests {
    private func same(_ a: TimeInterval?, _ b: TimeInterval?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a - b) < 1e-12
    }

    @Test(arguments: offsets)
    func stepsFromAFrameGoToItsNeighbours(offset: Double) throws {
        let t = timeline(uniform(30, fps: 30), offset: offset)
        for i in 1..<29 {
            let at = try #require(t.playerTime(forFrameAt: i))
            #expect(same(t.adjacentFrameTime(from: at, direction: .next), t.playerTime(forFrameAt: i + 1)), "next from \(i)")
            #expect(same(t.adjacentFrameTime(from: at, direction: .previous), t.playerTime(forFrameAt: i - 1)), "previous from \(i)")
            // From the seek target (up to 1e-6 s after the frame) the steps are the same.
            let seek = OverlayTimeline.seekTime(forPlayerTime: at).seconds
            #expect(same(t.adjacentFrameTime(from: seek, direction: .next), t.playerTime(forFrameAt: i + 1)), "next from seek \(i)")
            #expect(same(t.adjacentFrameTime(from: seek, direction: .previous), t.playerTime(forFrameAt: i - 1)), "previous from seek \(i)")
        }
    }

    @Test(arguments: offsets)
    func bothEnds(offset: Double) throws {
        let t = timeline(uniform(30, fps: 30), offset: offset)
        let first = try #require(t.playerTime(forFrameAt: 0)), last = try #require(t.playerTime(forFrameAt: 29))
        #expect(t.adjacentFrameTime(from: first, direction: .previous) == nil, "no frame before the first")
        #expect(same(t.adjacentFrameTime(from: first, direction: .next), t.playerTime(forFrameAt: 1)))
        #expect(t.adjacentFrameTime(from: last, direction: .next) == nil, "no frame after the last")
        #expect(same(t.adjacentFrameTime(from: last, direction: .previous), t.playerTime(forFrameAt: 28)))
        // Outside the analysed range.
        #expect(same(t.adjacentFrameTime(from: offset - 1, direction: .next), first))
        #expect(t.adjacentFrameTime(from: offset - 1, direction: .previous) == nil)
        #expect(same(t.adjacentFrameTime(from: last + 10, direction: .previous), last))
        #expect(t.adjacentFrameTime(from: last + 10, direction: .next) == nil)
    }

    @Test func fromInsideAGapStepsToTheFramesAroundIt() {
        let t = timeline(uniform(31, fps: 30) + uniform(30, fps: 30, start: 2.0))
        #expect(same(t.adjacentFrameTime(from: 1.5, direction: .previous), t.playerTime(forFrameAt: 30)))
        #expect(same(t.adjacentFrameTime(from: 1.5, direction: .next), t.playerTime(forFrameAt: 31)))
    }

    @Test func leadingGapStepsFromBlackFrameZeroToTheFirstRealFrame() {
        let t = OverlayTimeline(frames: OverlayNoLeadingHoldTests.times.enumerated().map { i, s in frame(s, detected: i > 0) })
        #expect(same(t.adjacentFrameTime(from: 0, direction: .next), 1.5))
        #expect(same(t.adjacentFrameTime(from: 1.5, direction: .previous), 0))
    }

    @Test func emptyTimelineHasNoSteps() {
        let t = OverlayTimeline(frames: [])
        #expect(t.adjacentFrameTime(from: 0, direction: .next) == nil)
        #expect(t.adjacentFrameTime(from: 0, direction: .previous) == nil)
    }
}

// MARK: - Large timeline

@Suite("Overlay timeline: 9,000-frame lookup correctness")
struct OverlayLargeTimelineTests {
    @Test(arguments: offsets)
    func binarySearchAgreesWithALinearReference(offset: Double) throws {
        // 9,000 frames (5 min at 30 fps) with jitter and a few long gaps; no timing assertions.
        var rng = SystemIndependentRNG(seed: 42)
        var times: [TimeInterval] = []
        var t = 0.0
        for k in 0..<9_000 {
            times.append(t)
            t += (1.0 / 30) * (0.7 + 0.6 * rng.next01())
            if k % 1_500 == 1_499 { t += 0.5 + rng.next01() }  // gaps longer than the tolerance
        }
        let tl = timeline(times, offset: offset)
        try #require(tl.frames.count == 9_000)
        let tol = OverlayTimeline.holdTolerance(forFrameTimes: times)
        try #require(abs(tl.holdTolerance - tol) < 1e-15 && tol >= 0.05)

        // Queries: every frame time, +-1e-6 / +-2e-4 around it, mid-points, random times, and both ends.
        var queries: [Double] = []
        for (i, ft) in times.enumerated() {
            queries += [ft, ft - 1e-6, ft + 1e-6, ft - 2e-4, ft + 2e-4]
            if i + 1 < times.count { queries.append((ft + times[i + 1]) / 2) }
        }
        let lastTime = try #require(times.last)
        for _ in 0..<5_000 { queries.append(-1 + rng.next01() * (lastTime + 2)) }
        queries += [-10, lastTime + tol - 1e-3, lastTime + tol + 1e-3, lastTime + 100]

        // Sweep the sorted queries against the sorted frames (O(n + q) reference, same rule as the contract).
        var bad: [String] = []
        var j = -1
        for q in queries.sorted() {
            while j + 1 < times.count, times[j + 1] <= q + OverlayTimeline.matchingMargin { j += 1 }
            let want: Int? = j >= 0 && q - times[j] <= tol ? j : nil
            let got = tl.frameIndex(atPlayerTime: q + offset)
            if got != want, bad.count < 10 { bad.append("t=\(q): got \(String(describing: got)) want \(String(describing: want))") }
        }
        #expect(bad.isEmpty, "offset \(offset): \(bad)")
        // Spot-check the reference itself against the linear scan.
        for q in [times[0], times[4_321] + 0.01, times[1_499] + 0.3] {
            #expect(referenceIndex(times, tolerance: tol, analysed: q) == tl.frameIndex(atPlayerTime: q + offset))
        }
    }
}

/// Seeded SplitMix64 (no system randomness in the suite).
struct SystemIndependentRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next01() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
}
