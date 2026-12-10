import Foundation
import Testing
@testable import SquatCore

// MARK: - Helpers

private let frame = 1.0 / 30
/// Window edges may be snapped to a frame time by the implementation; the exact value is seg.start - pad.
private let edgeTolerance = frame + 1e-9

private func close(_ a: Double, _ b: Double, _ tol: Double = edgeTolerance) -> Bool { abs(a - b) <= tol }

private func squat(depths: [Double] = [0.3], _ configure: (inout SyntheticSquat) -> Void = { _ in }) -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = depths
    configure(&s)
    return s
}

private func analyzer(trim: Bool = true, padding: TimeInterval = 5) -> SquatAnalyzer {
    var a = SquatAnalyzer()
    a.configuration.trimToSquats = trim
    a.configuration.trimPadding = padding
    return a
}

private func run(_ frames: [PoseFrame], aspect: Double, trim: Bool = true, padding: TimeInterval = 5)
    -> (result: AnalysisResult, trace: AnalysisTrace) {
    analyzer(trim: trim, padding: padding).analyzeWithTrace(frames: frames, imageAspectRatio: aspect)
}

/// First...last frame time of every rep in a trace (by `repIndex`), in rep order.
private func repSpans(_ trace: AnalysisTrace) -> [ClosedRange<TimeInterval>] {
    var first: [Int: TimeInterval] = [:], last: [Int: TimeInterval] = [:]
    for f in trace.frames {
        guard let r = f.repIndex else { continue }
        if first[r] == nil { first[r] = f.time }
        last[r] = f.time
    }
    return first.keys.sorted().map { first[$0]!...last[$0]! }
}

/// The documented window rule applied to the UNTRIMMED rep spans: pad each span, merge spans whose padded
/// ranges overlap or touch, clamp to the clip.
private func expectedWindows(spans: [ClosedRange<TimeInterval>], padding: TimeInterval, clip: ClosedRange<TimeInterval>)
    -> [ClosedRange<TimeInterval>] {
    var out: [ClosedRange<TimeInterval>] = []
    for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
        let lo = max(clip.lowerBound, s.lowerBound - padding), hi = min(clip.upperBound, s.upperBound + padding)
        if let last = out.last, lo <= last.upperBound { out[out.count - 1] = last.lowerBound...max(last.upperBound, hi) }
        else { out.append(lo...hi) }
    }
    return out
}

private func clipRange(_ frames: [PoseFrame]) -> ClosedRange<TimeInterval> {
    let t = SquatAnalyzer.sortedUnique(frames).map(\.time)
    return t.first!...t.last!
}

private func windowsMatch(_ a: [ClosedRange<TimeInterval>], _ b: [ClosedRange<TimeInterval>], _ tol: Double = edgeTolerance) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { close($0.lowerBound, $1.lowerBound, tol) && close($0.upperBound, $1.upperBound, tol) }
}

/// Every trimmed frame is outside all windows and neutral; every other frame is inside one.
private func checkTrimFlags(_ trace: AnalysisTrace, sourceLocation: SourceLocation = #_sourceLocation) {
    var flagWrong = 0, notNeutral = 0
    for f in trace.frames {
        let inside = trace.analysisWindows.isEmpty || trace.analysisWindows.contains { $0.contains(f.time) }
        if f.isTrimmed == inside { flagWrong += 1 }
        if f.isTrimmed, !(f.phase == .standing && f.repIndex == nil && f.smoothedHipY == nil
            && f.smoothedKneeY == nil && f.smoothedAnkleY == nil && f.depthD == nil && !f.isHole) { notNeutral += 1 }
    }
    #expect(flagWrong == 0, "frames whose isTrimmed disagrees with the windows", sourceLocation: sourceLocation)
    #expect(notNeutral == 0, "trimmed frames that are not neutral standing/nil", sourceLocation: sourceLocation)
}

private func sameRep(_ a: RepResult, _ b: RepResult, shift: TimeInterval = 0) -> Bool {
    func opt(_ x: Double?, _ y: Double?, _ s: Double) -> Bool {
        switch (x, y) { case (nil, nil): true; case let (x?, y?): abs((x - s) - y) < 1e-6; default: false }
    }
    return a.verdict == b.verdict
        && opt(a.minHipKneeAnkleAngleDegrees, b.minHipKneeAnkleAngleDegrees, 0)
        && abs(a.bottomTime - shift - b.bottomTime) < 1e-6
        && abs(a.duration - b.duration) < 1e-6
        && abs(a.confidence - b.confidence) < 1e-6
        && opt(a.depthTime, b.depthTime, shift)
}

/// Sets laid end to end with standing frames in between (the person is present and idle in the gaps).
private struct Composite {
    var frames: [PoseFrame] = []
    var offsets: [TimeInterval] = []
    var aspect: Double = 9.0 / 16.0

    init(parts: [SyntheticSquat], gaps: [TimeInterval]) {
        precondition(gaps.count == parts.count - 1)
        var t0 = 0.0
        for (i, p) in parts.enumerated() {
            offsets.append(t0)
            aspect = p.aspectRatio
            let f = p.frames()
            frames += f.map { PoseFrame(time: $0.time + t0, keypoints: $0.keypoints) }
            t0 += f.last!.time + frame
            if i < gaps.count {
                var g = SyntheticSquat()
                g.depths = []
                g.holdBefore = gaps[i]
                g.holdAfter = 0
                let gf = g.frames()
                frames += gf.map { PoseFrame(time: $0.time + t0, keypoints: $0.keypoints) }
                t0 += gf.last!.time + frame
            }
        }
    }
}

private func favouring(_ side: Side) -> [Joint: Double] {
    var out: [Joint: Double] = [:]
    for j in SyntheticSquat.leftJoints { out[j] = side == .left ? 0.9 : 0.6 }
    for j in SyntheticSquat.rightJoints { out[j] = side == .right ? 0.9 : 0.6 }
    return out
}

private final class SliceLog {
    struct Call { var first: TimeInterval; var last: TimeInterval; var count: Int }
    var calls: [Call] = []
}

/// Runs the core with the slice seam wrapped: every slice analysis is the real `analyzeSlice`, logged, and
/// optionally patched (the patch simulates a pass-2 segment cut off at a trim edge).
private func seamRun(_ frames: [PoseFrame], aspect: Double, padding: TimeInterval = 5,
                     patch: @escaping (_ slice: [PoseFrame], _ outcome: inout SliceOutcome) -> Void = { _, _ in })
    -> (result: AnalysisResult, trace: AnalysisTrace, log: SliceLog) {
    let a = analyzer(padding: padding)
    let log = SliceLog()
    let r = a.analyzeCore(frames: frames, imageAspectRatio: aspect, recordTrace: true) { f, asp, rec in
        var o = a.analyzeSlice(frames: f, aspect: asp, recordTrace: rec)
        log.calls.append(.init(first: f.first?.time ?? .nan, last: f.last?.time ?? .nan, count: f.count))
        patch(f, &o)
        return o
    }
    return (r.result, r.trace ?? AnalysisTrace.empty(frames: []), log)
}

// MARK: - Single window

@Suite("Trim to squats: one set")
struct TrimOneSetTests {
    /// 140 s clip, person present only 80-100 s: 6 s hold, a 3 s rep, then a hold.
    @Test func longClipMostlyAbsent() throws {
        var s = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 11 }
        s.confidence = 0.9
        let frames = s.embedded(duration: 140, offset: 80)
        let (result, trace) = run(frames, aspect: s.aspectRatio)

        #expect(!result.warnings.contains(.insufficientData))
        #expect(result.reps.count == 1)
        let rep = try #require(result.reps.first)
        #expect(rep.verdict == .pass)
        #expect(close(rep.bottomTime, 80 + s.truth[0].bottomTime))
        #expect(result.sideUsed != nil)
        #expect(trace.sideUsed == result.sideUsed)

        let reference = run(frames, aspect: s.aspectRatio, trim: false).trace
        let expected = expectedWindows(spans: repSpans(reference), padding: 5, clip: clipRange(frames))
        #expect(expected.count == 1)
        #expect(windowsMatch(trace.analysisWindows, expected))
        // Equals [rep start - 5, rep end + 5] from ground truth within a few frames.
        let w = try #require(trace.analysisWindows.first)
        #expect(close(w.lowerBound, 80 + s.truth[0].startTime - 5, 4 * frame))
        #expect(close(w.upperBound, 80 + s.truth[0].endTime + 5, 4 * frame))
        #expect(trace.frames.contains { $0.isTrimmed } && trace.frames.contains { !$0.isTrimmed })
        checkTrimFlags(trace)
        #expect(trace.frames.first?.isTrimmed == true && trace.frames.last?.isTrimmed == true)
    }

    /// Person present for the whole clip, standing for 60 s either side of one rep.
    @Test func idlePersonForALongTime() throws {
        let s = squat(depths: [0.3]) { $0.holdBefore = 60; $0.holdAfter = 60 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio)
        let (plainResult, plainTrace) = run(frames, aspect: s.aspectRatio, trim: false)

        #expect(plainTrace.analysisWindows.isEmpty && plainTrace.frames.allSatisfy { !$0.isTrimmed })
        let expected = expectedWindows(spans: repSpans(plainTrace), padding: 5, clip: clipRange(frames))
        #expect(windowsMatch(trace.analysisWindows, expected))
        #expect(trace.analysisWindows.count == 1)
        checkTrimFlags(trace)

        #expect(result.reps.count == 1 && plainResult.reps.count == 1)
        guard result.reps.count == 1, plainResult.reps.count == 1 else { return }
        #expect(sameRep(result.reps[0], plainResult.reps[0]))
        #expect(result.sideUsed == plainResult.sideUsed)
        #expect(result.warnings == plainResult.warnings)

        // Raw keypoints of the chosen side are still echoed on trimmed frames.
        let side = try #require(result.sideUsed)
        let hip: Joint = side == .left ? .leftHip : .rightHip
        for (f, input) in zip(trace.frames, frames) where f.isTrimmed { #expect(f.hip == input.keypoints[hip]) }
    }

    @Test(arguments: [0.3, -0.3])
    func repNearTheClipStartIsClampedAndNotFalselyTruncated(depth: Double) throws {
        let s = squat(depths: [depth]) { $0.holdBefore = 1; $0.holdAfter = 8 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio)
        let (plain, _) = run(frames, aspect: s.aspectRatio, trim: false)

        #expect(trace.analysisWindows.count == 1)
        let w = try #require(trace.analysisWindows.first)
        #expect(w.lowerBound == frames[0].time)
        #expect(trace.frames[0].isTrimmed == false)
        #expect(w.upperBound < frames.last!.time)  // the tail really is trimmed
        #expect(trace.frames.last?.isTrimmed == true)
        checkTrimFlags(trace)
        #expect(result.reps.count == 1)
        #expect(result.reps.first?.verdict == (depth > 0 ? .pass : .fail))
        guard result.reps.count == 1, plain.reps.count == 1 else { return }
        #expect(sameRep(result.reps[0], plain.reps[0]))
    }

    /// The person appears mid-descent: a real data edge, so truncation behaves as without trimming.
    @Test(arguments: [(0.4, DepthVerdict.pass), (-0.3, DepthVerdict.uncertain)])
    func reallyTruncatedAtTheStart(depth: Double, expected: DepthVerdict) throws {
        let s = squat(depths: [depth]) { $0.holdBefore = 1; $0.holdAfter = 8; $0.window = 1.8...100 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio)
        let (plain, _) = run(frames, aspect: s.aspectRatio, trim: false)
        #expect(plain.reps.count == 1 && plain.reps[0].verdict == expected)
        #expect(result.reps.count == 1)
        guard result.reps.count == 1, plain.reps.count == 1 else { return }
        #expect(sameRep(result.reps[0], plain.reps[0]))
        let w = try #require(trace.analysisWindows.first)
        #expect(w.lowerBound == frames[0].time)
        #expect(w.upperBound < frames.last!.time)
        checkTrimFlags(trace)
    }

    /// The clip ends mid-ascent while the start (8 s of standing) is trimmed.
    @Test(arguments: [(0.4, DepthVerdict.pass), (-0.3, DepthVerdict.uncertain)])
    func reallyTruncatedAtTheEnd(depth: Double, expected: DepthVerdict) throws {
        let s = squat(depths: [depth]) { $0.holdBefore = 8; $0.holdAfter = 8; $0.window = 0...10.2 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio)
        let (plain, _) = run(frames, aspect: s.aspectRatio, trim: false)
        #expect(plain.reps.count == 1 && plain.reps[0].verdict == expected)
        #expect(result.reps.count == 1)
        guard result.reps.count == 1, plain.reps.count == 1 else { return }
        #expect(sameRep(result.reps[0], plain.reps[0]))
        let w = try #require(trace.analysisWindows.first)
        #expect(w.lowerBound > frames[0].time)
        #expect(w.upperBound == frames.last!.time)
        checkTrimFlags(trace)
    }

    @Test func standingStillFindsNoRepsAndTrimsNothing() {
        let s = squat(depths: []) { $0.holdBefore = 15; $0.holdAfter = 15; $0.swayAmplitude = 0.05 }
        let frames = s.frames()
        let on = run(frames, aspect: s.aspectRatio)
        let off = run(frames, aspect: s.aspectRatio, trim: false)
        #expect(on.result.reps.isEmpty)
        #expect(on.trace.analysisWindows.isEmpty)
        #expect(on.trace.frames.allSatisfy { !$0.isTrimmed })
        #expect(on.result == off.result)
        #expect(on.trace == off.trace)
        let seam = seamRun(frames, aspect: s.aspectRatio)
        #expect(seam.log.calls.count == 1, "pass 1 only, no pass 2")
    }

    @Test func wholeClipSquatterIsIdenticalToUntrimmed() {
        let s = squat(depths: [0.4, 0.3, -0.2]) { $0.holdBefore = 1; $0.holdAfter = 1 }
        let frames = s.frames()
        let on = run(frames, aspect: s.aspectRatio)
        let off = run(frames, aspect: s.aspectRatio, trim: false)
        #expect(on.result.reps.count == 3)
        #expect(on.result == off.result)
        #expect(on.result.warnings == off.result.warnings)
        #expect(on.trace == off.trace)
        #expect(on.trace.analysisWindows.isEmpty)
        #expect(on.trace.frames.allSatisfy { !$0.isTrimmed })
        #expect(seamRun(frames, aspect: s.aspectRatio).log.calls.count == 1)
    }

    @Test func trimToSquatsOffNeverTrims() {
        let s = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 11 }
        let (_, trace) = run(s.embedded(duration: 140, offset: 80), aspect: s.aspectRatio, trim: false)
        #expect(trace.analysisWindows.isEmpty)
        #expect(trace.frames.allSatisfy { !$0.isTrimmed })
    }

    @Test(arguments: [0.5, 1.0, 5.0, 8.0])
    func trimPaddingShiftsTheWindowEdges(padding: Double) throws {
        let s = squat(depths: [0.3]) { $0.holdBefore = 20; $0.holdAfter = 20 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio, padding: padding)
        let plain = run(frames, aspect: s.aspectRatio, trim: false).trace
        let span = try #require(repSpans(plain).first)
        let w = try #require(trace.analysisWindows.first)
        #expect(trace.analysisWindows.count == 1)
        #expect(close(w.lowerBound, span.lowerBound - padding))
        #expect(close(w.upperBound, span.upperBound + padding))
        #expect(result.reps.count == 1)
        checkTrimFlags(trace)
    }

    /// With zero padding the pass-1 window is exactly the rep span, but that slice starts and ends in the rep,
    /// so the truncation rule may widen it. Whatever the final windows are, they must contain the rep.
    @Test func zeroPaddingWindowsContainTheRep() throws {
        let s = squat(depths: [0.3]) { $0.holdBefore = 20; $0.holdAfter = 20 }
        let frames = s.frames()
        let (result, trace) = run(frames, aspect: s.aspectRatio, padding: 0)
        let span = try #require(repSpans(run(frames, aspect: s.aspectRatio, trim: false).trace).first)
        #expect(result.reps.count == 1)
        #expect(trace.analysisWindows.contains { $0.lowerBound <= span.lowerBound + 1e-9 && $0.upperBound >= span.upperBound - 1e-9 })
        checkTrimFlags(trace)
    }
}

// MARK: - Window per set

@Suite("Trim to squats: a window per set")
struct TrimPerSetTests {
    private func farApart() -> (Composite, SyntheticSquat, SyntheticSquat) {
        let a = squat(depths: [0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6 }
        let b = squat(depths: [-0.3, 0.4]) { $0.holdBefore = 6; $0.holdAfter = 6 }
        return (Composite(parts: [a, b], gaps: [60]), a, b)
    }

    @Test func twoSetsFarApartGiveTwoWindowsAndTheGapIsTrimmed() throws {
        let (comp, a, b) = farApart()
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        let plain = run(comp.frames, aspect: comp.aspect, trim: false)

        let expected = expectedWindows(spans: repSpans(plain.trace), padding: 5, clip: clipRange(comp.frames))
        #expect(expected.count == 2)
        #expect(windowsMatch(trace.analysisWindows, expected))
        #expect(trace.analysisWindows.count == 2)
        checkTrimFlags(trace)

        guard trace.analysisWindows.count == 2 else { return }
        let w0 = trace.analysisWindows[0], w1 = trace.analysisWindows[1]
        let gap = trace.frames.filter { $0.time > w0.upperBound && $0.time < w1.lowerBound }
        #expect(gap.count > 1500)
        #expect(gap.allSatisfy { $0.isTrimmed })

        // Order and truth.
        #expect(result.reps.count == 4)
        guard result.reps.count == 4 else { return }
        let truth = a.truth.map { ($0.bottomTime, comp.offsets[0]) } + b.truth.map { ($0.bottomTime, comp.offsets[1]) }
        for (rep, t) in zip(result.reps, truth) { #expect(close(rep.bottomTime, t.0 + t.1)) }
        #expect(result.reps.map(\.verdict) == [.pass, .pass, .fail, .pass])

        // Each set equals analysing that set alone.
        let alone = [a, b].map { s in run(s.frames(), aspect: s.aspectRatio, trim: false).result }
        #expect(alone[0].reps.count == 2 && alone[1].reps.count == 2)
        guard alone[0].reps.count == 2, alone[1].reps.count == 2 else { return }
        for i in 0..<2 {
            #expect(sameRep(result.reps[i], alone[0].reps[i], shift: comp.offsets[0]))
            #expect(sameRep(result.reps[2 + i], alone[1].reps[i], shift: comp.offsets[1]))
        }

        // repIndex indexes the combined list.
        #expect(runs(trace.frames.compactMap(\.repIndex)) == [0, 1, 2, 3])
        #expect(trace.sideUsed == result.sideUsed)
        // Full trace length is unchanged.
        #expect(trace.frames.count == SquatAnalyzer.sortedUnique(comp.frames).count)
        #expect(trace.frames.map(\.time) == plain.trace.frames.map(\.time))
    }

    private func runs(_ xs: [Int]) -> [Int] {
        var out: [Int] = []
        for x in xs where out.last != x { out.append(x) }
        return out
    }

    @Test func setsCloseTogetherGiveOneWindow() throws {
        let a = squat(depths: [0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 2 }
        let b = squat(depths: [0.3]) { $0.holdBefore = 2; $0.holdAfter = 6 }
        let comp = Composite(parts: [a, b], gaps: [2])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        let plain = run(comp.frames, aspect: comp.aspect, trim: false)
        let expected = expectedWindows(spans: repSpans(plain.trace), padding: 5, clip: clipRange(comp.frames))
        #expect(expected.count == 1)
        #expect(windowsMatch(trace.analysisWindows, expected))
        #expect(trace.analysisWindows.count == 1)
        #expect(result.reps.count == 3)
        #expect(trace.frames.first?.isTrimmed == true && trace.frames.last?.isTrimmed == true)
        checkTrimFlags(trace)
        guard let w = trace.analysisWindows.first else { return }
        // No frame between the two sets is trimmed.
        #expect(trace.frames.filter { w.contains($0.time) }.allSatisfy { !$0.isTrimmed })
    }

    @Test func sideUsedIsTheSideOfTheSetWithTheMostReps() {
        let a = squat(depths: [0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.jointConfidence = favouring(.left) }
        let b = squat(depths: [0.3, 0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.jointConfidence = favouring(.right) }
        let comp = Composite(parts: [a, b], gaps: [60])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        #expect(result.reps.count == 5)
        #expect(trace.analysisWindows.count == 2)
        #expect(result.sideUsed == .right)
        #expect(trace.sideUsed == .right)
        // Sanity: each set alone picks its own side.
        #expect(run(a.frames(), aspect: a.aspectRatio, trim: false).result.sideUsed == .left)
        #expect(run(b.frames(), aspect: b.aspectRatio, trim: false).result.sideUsed == .right)
    }

    @Test func sideUsedTiesGoToTheEarliestSet() {
        let a = squat(depths: [0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.jointConfidence = favouring(.right) }
        let b = squat(depths: [0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.jointConfidence = favouring(.left) }
        let comp = Composite(parts: [a, b], gaps: [60])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        #expect(result.reps.count == 4)
        #expect(trace.analysisWindows.count == 2)
        #expect(result.sideUsed == .right)
        #expect(trace.sideUsed == .right)
    }

    @Test func warningsAreTheUnionOverSets() {
        // Only the short second set is front-on: the whole clip would not warn, the union does.
        let a = squat(depths: [0.3, 0.3, 0.3]) { $0.holdBefore = 6; $0.holdAfter = 6 }
        let b = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.view = .front }
        let comp = Composite(parts: [a, b], gaps: [60])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        #expect(trace.analysisWindows.count == 2)
        #expect(result.warnings == [.frontViewSuspected])
    }

    @Test func warningsKeepFirstAppearanceOrder() {
        let a = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.confidence = 0.4 }
        let b = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.view = .front }
        let comp = Composite(parts: [a, b], gaps: [60])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        #expect(trace.analysisWindows.count == 2)
        #expect(result.warnings == [.lowOverallConfidence, .frontViewSuspected])
    }

    @Test func warningsAreDeduplicated() {
        func set() -> SyntheticSquat {
            squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 6; $0.confidence = 0.4; $0.view = .front }
        }
        let comp = Composite(parts: [set(), set()], gaps: [60])
        let (result, trace) = run(comp.frames, aspect: comp.aspect)
        #expect(trace.analysisWindows.count == 2)
        #expect(result.warnings == [.lowOverallConfidence, .frontViewSuspected])
        #expect(result.warnings.filter { $0 == .frontViewSuspected }.count == 1)
    }
}

// MARK: - Widening at a trim edge (internal seam)

@Suite("Trim to squats: widening at a trim edge")
struct TrimWideningTests {
    private let s = squat(depths: [0.3]) { $0.holdBefore = 10; $0.holdAfter = 10 }

    @Test func startEdgeWidensToTheClipStartAndReRunsOnce() throws {
        let frames = s.frames()
        let clip = clipRange(frames)
        let out = seamRun(frames, aspect: s.aspectRatio) { slice, o in
            if let f = slice.first, f.time > clip.lowerBound, !o.segments.isEmpty { o.segments[0].truncatedAtStart = true }
        }
        let calls = out.log.calls
        #expect(calls.count == 3, "pass 1, pass 2 (window), one widened re-run")
        guard calls.count == 3 else { return }
        #expect(calls[0].first == clip.lowerBound && calls[0].last == clip.upperBound)
        #expect(calls[1].first > clip.lowerBound + 1)
        #expect(calls[2].first == clip.lowerBound)
        #expect(close(calls[2].last, calls[1].last))  // only the truncated edge moved
        let w = try #require(out.trace.analysisWindows.first)
        #expect(out.trace.analysisWindows.count == 1)
        #expect(w.lowerBound == clip.lowerBound)
        #expect(close(w.upperBound, calls[1].last))
        #expect(out.trace.frames.first?.isTrimmed == false)
        #expect(out.result.reps.count == 1)
        checkTrimFlags(out.trace)
    }

    @Test func endEdgeWidensToTheClipEnd() throws {
        let frames = s.frames()
        let clip = clipRange(frames)
        let out = seamRun(frames, aspect: s.aspectRatio) { slice, o in
            if let f = slice.last, f.time < clip.upperBound, !o.segments.isEmpty { o.segments[o.segments.count - 1].truncatedAtEnd = true }
        }
        let calls = out.log.calls
        #expect(calls.count == 3)
        guard calls.count == 3 else { return }
        #expect(calls[2].last == clip.upperBound)
        #expect(close(calls[2].first, calls[1].first))
        let w = try #require(out.trace.analysisWindows.first)
        #expect(w.upperBound == clip.upperBound)
        checkTrimFlags(out.trace)
    }

    @Test func bothEdgesWidenInOneReRun() {
        let frames = s.frames()
        let clip = clipRange(frames)
        let out = seamRun(frames, aspect: s.aspectRatio) { slice, o in
            guard let f = slice.first, let l = slice.last, !o.segments.isEmpty else { return }
            if f.time > clip.lowerBound { o.segments[0].truncatedAtStart = true }
            if l.time < clip.upperBound { o.segments[o.segments.count - 1].truncatedAtEnd = true }
        }
        let calls = out.log.calls
        #expect(calls.count == 3)
        guard calls.count == 3 else { return }
        #expect(calls[2].first == clip.lowerBound && calls[2].last == clip.upperBound)
    }

    @Test func aTruncationAtARealDataEdgeNeverWidens() {
        let frames = s.frames()
        let clip = clipRange(frames)
        let out = seamRun(frames, aspect: s.aspectRatio) { slice, o in
            // Pass 1 and a window that already starts at the clip start: claims about the CLIP edge are real.
            if slice.first?.time == clip.lowerBound, !o.segments.isEmpty { o.segments[0].truncatedAtStart = true }
        }
        #expect(out.log.calls.count == 2)
    }

    /// Two sets: a start-truncated second set widens only to the END OF THE FIRST SET'S WINDOW, not the clip start.
    @Test func widensToTheNeighbouringWindowNotTheClipEdge() throws {
        let a = squat(depths: [0.3]) { $0.holdBefore = 10; $0.holdAfter = 10 }
        let b = squat(depths: [0.3]) { $0.holdBefore = 10; $0.holdAfter = 10 }
        let comp = Composite(parts: [a, b], gaps: [60])
        let clip = clipRange(comp.frames)
        let out = seamRun(comp.frames, aspect: comp.aspect) { slice, o in
            // Patch every trimmed-start analysis that contains the second set, including the widened re-run
            // (which still starts after the clip start), so a second widening would show as a 5th call.
            if let f = slice.first, let l = slice.last, f.time > clip.lowerBound, l.time > comp.offsets[1],
               !o.segments.isEmpty { o.segments[0].truncatedAtStart = true }
        }
        let calls = out.log.calls
        #expect(calls.count == 4, "pass 1, set A, set B, set B widened once (never a second widening)")
        guard calls.count == 4 else { return }
        #expect(calls[0].first == clip.lowerBound && calls[0].last == clip.upperBound)
        #expect(out.trace.analysisWindows.count == 2)
        guard out.trace.analysisWindows.count == 2 else { return }
        let aWindow = out.trace.analysisWindows[0], bWindow = out.trace.analysisWindows[1]
        // The widened re-run of B starts where A's window ends.
        let rerun = calls[3]
        #expect(close(rerun.first, aWindow.upperBound))
        #expect(rerun.first > clip.lowerBound + 10)
        #expect(close(bWindow.lowerBound, aWindow.upperBound))
        #expect(close(rerun.last, calls[2].last))
        // A's window did not move.
        #expect(close(aWindow.lowerBound, calls[1].first))
        #expect(close(aWindow.upperBound, calls[1].last))
        #expect(out.result.reps.count == 2)
        checkTrimFlags(out.trace)
    }
}

// MARK: - Trace length and key frames

@Suite("Trim to squats: trace")
struct TrimTraceTests {
    private func scenarios() -> [(String, [PoseFrame], Double)] {
        var out: [(String, [PoseFrame], Double)] = []
        let absent = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 11 }
        out.append(("mostly absent", absent.embedded(duration: 140, offset: 80), absent.aspectRatio))
        let idle = squat(depths: [0.3]) { $0.holdBefore = 30; $0.holdAfter = 30 }
        out.append(("idle", idle.frames(), idle.aspectRatio))
        let near = squat(depths: [-0.3]) { $0.holdBefore = 1; $0.holdAfter = 8 }
        out.append(("near start", near.frames(), near.aspectRatio))
        let still = squat(depths: []) { $0.holdBefore = 10; $0.holdAfter = 10 }
        out.append(("standing still", still.frames(), still.aspectRatio))
        let whole = squat(depths: [0.4, 0.3, -0.2])
        out.append(("whole clip", whole.frames(), whole.aspectRatio))
        let a = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 6 }
        let comp = Composite(parts: [a, a], gaps: [40])
        out.append(("two sets", comp.frames, comp.aspect))
        let tiny = squat(depths: [0.3])
        out.append(("insufficient", Array(tiny.frames().prefix(3)), tiny.aspectRatio))
        return out
    }

    @Test func traceHasOneEntryPerSortedDedupedFrameInEveryScenario() {
        for (name, frames, aspect) in scenarios() {
            let expected = SquatAnalyzer.sortedUnique(frames).map(\.time)
            let r = run(frames, aspect: aspect)
            #expect(r.trace.frames.map(\.time) == expected, "\(name)")
            checkTrimFlags(r.trace)
            // Unsorted input with duplicated timestamps.
            let messy = Array((frames + frames.prefix(50) + frames.suffix(50)).reversed())
            let m = run(messy, aspect: aspect)
            #expect(m.trace.frames.map(\.time) == expected, "\(name) messy")
            #expect(m.result.reps.count == r.result.reps.count, "\(name) messy")
        }
    }

    @Test func insufficientDataTraceIsUntrimmed() {
        let s = squat()
        let r = run(Array(s.frames().prefix(3)), aspect: s.aspectRatio)
        #expect(r.result.warnings.contains(.insufficientData))
        #expect(r.trace.frames.count == 3)
        #expect(r.trace.analysisWindows.isEmpty)
        #expect(r.trace.frames.allSatisfy { !$0.isTrimmed })
    }

    @Test func keyFramesSkipTrimmedFramesAndStandingIsTheLastAnalysedFrameBeforeTheRep() throws {
        let s = squat(depths: [0.3]) { $0.holdBefore = 6; $0.holdAfter = 11 }
        let frames = s.embedded(duration: 140, offset: 80)
        let (_, trace) = run(frames, aspect: s.aspectRatio)
        let keys = trace.keyFrames()
        #expect(keys.allSatisfy { !trace.frames[$0.frameIndex].isTrimmed })
        let firstRep = try #require(trace.frames.firstIndex { $0.repIndex != nil })
        let expected = try #require(trace.frames[..<firstRep].lastIndex { !$0.isHole && !$0.isTrimmed })
        let standing = try #require(keys.first { $0.reason == .standing })
        #expect(standing.frameIndex == expected)
        #expect(standing.frameIndex == firstRep - 1)
    }

    /// Hand-built trace: trimmed frames, then the rep begins at the first analysed frame.
    @Test func noStandingKeyFrameWhenTheRepStartsAtTheFirstWindowFrame() {
        var f: [FrameTrace] = []
        for i in 0..<5 { f.append(FrameTrace(time: Double(i) * 0.1, isTrimmed: true)) }
        for (i, p) in [FrameTrace.Phase.descent, .bottom, .ascent].enumerated() {
            f.append(FrameTrace(time: 0.5 + Double(i) * 0.1, smoothedHipY: 0.4, phase: p, repIndex: 0))
        }
        f.append(FrameTrace(time: 0.8))
        var t = AnalysisTrace(sideUsed: .left, thighLength: 0.2, baselineY: 0.5, minExcursion: 0.05, frames: f)
        t.analysisWindows = [0.5...0.8]
        let keys = t.keyFrames()
        #expect(!keys.contains { $0.reason == .standing })
        #expect(keys.allSatisfy { !f[$0.frameIndex].isTrimmed })
        #expect(keys.map(\.reason).contains(.descentStart))
    }

    /// Hand-built trace: a hole between the trimmed frames and the rep is skipped, a trimmed frame never chosen.
    @Test func standingKeyFrameSkipsHolesButNeverLandsOnATrimmedFrame() {
        var f: [FrameTrace] = []
        for i in 0..<3 { f.append(FrameTrace(time: Double(i) * 0.1, isTrimmed: true)) }
        f.append(FrameTrace(time: 0.3, smoothedHipY: 0.5))                  // 3: analysed standing
        f.append(FrameTrace(time: 0.4, isHole: true))                       // 4: hole
        for (i, p) in [FrameTrace.Phase.descent, .bottom, .ascent].enumerated() {
            f.append(FrameTrace(time: 0.5 + Double(i) * 0.1, smoothedHipY: 0.4, phase: p, repIndex: 0))
        }
        let t = AnalysisTrace(sideUsed: .left, thighLength: 0.2, baselineY: 0.5, minExcursion: 0.05, frames: f)
        #expect(t.keyFrames().first { $0.reason == .standing }?.frameIndex == 3)

        // Same, but the only frame before the hole is trimmed: no standing key frame at all.
        var g = f
        g[3] = FrameTrace(time: 0.3, isTrimmed: true)
        let u = AnalysisTrace(sideUsed: .left, thighLength: 0.2, baselineY: 0.5, minExcursion: 0.05, frames: g)
        #expect(!u.keyFrames().contains { $0.reason == .standing })
    }
}
