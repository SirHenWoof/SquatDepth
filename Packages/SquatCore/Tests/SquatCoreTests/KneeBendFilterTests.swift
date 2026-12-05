import Foundation
import Testing
@testable import SquatCore

// Rule under test: a rep whose measured minimum hip-knee-ankle angle is STRICTLY GREATER than
// `Configuration.maxRepKneeAngleDegrees` (default 120) is not reported. A nil angle is kept.

private func bob(_ amount: Double = 0.45, reps: Int = 1) -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = Array(repeating: 0, count: reps)
    s.bobs = Dictionary(uniqueKeysWithValues: (0..<reps).map { ($0, amount) })
    return s
}

/// walkout bob? no: squat first, then two straight-leg bobs (walk-back), IMG_5296 pattern.
private func squatThenBobs() -> SyntheticSquat {
    var s = SyntheticSquat()
    s.depths = [0.25, 0, 0]
    s.bobs = [1: 0.4, 2: 0.5]
    return s
}

private func analyzer(cutoff: Double? = nil) -> SquatAnalyzer {
    var c = SquatAnalyzer.Configuration()
    if let cutoff { c.maxRepKneeAngleDegrees = cutoff }
    return SquatAnalyzer(configuration: c)
}

private func both(_ s: SyntheticSquat, _ a: SquatAnalyzer = SquatAnalyzer()) -> (plain: AnalysisResult, traced: (result: AnalysisResult, trace: AnalysisTrace)) {
    (a.analyze(frames: s.frames(), imageAspectRatio: s.aspectRatio),
     a.analyzeWithTrace(frames: s.frames(), imageAspectRatio: s.aspectRatio))
}

@Suite("Knee-bend filter")
struct KneeBendFilterTests {
    @Test func defaultCutoffIs120() {
        #expect(SquatAnalyzer.Configuration().maxRepKneeAngleDegrees == 120)
    }

    @Test func generatorBobIsStraightLegged() {
        let t = bob().truth[0]
        #expect(t.minAngleDegrees > 150)
        #expect(squatThenBobs().truth[0].minAngleDegrees < 100)
    }

    // (1)
    @Test(arguments: [0.3, 0.45, 0.6])
    func straightLegBobAloneIsNoRep(amount: Double) {
        let s = bob(amount)
        let r = both(s)
        #expect(r.plain.reps.isEmpty)
        #expect(r.traced.result.reps.isEmpty)
        #expect(r.plain == r.traced.result)
    }

    // (2)
    @Test func squatFollowedByTwoBobsGivesOnlyTheSquat() throws {
        let s = squatThenBobs()
        let r = both(s)
        #expect(r.plain == r.traced.result)
        #expect(r.plain.reps.count == 1)
        let rep = try #require(r.plain.reps.first)
        #expect(rep.verdict == .pass)
        #expect(abs(rep.bottomTime - s.truth[0].bottomTime) <= 0.1)
        let angle = try #require(rep.minHipKneeAnkleAngleDegrees)
        #expect(angle < 120)
    }

    @Test func bobsBeforeAndAfterTheSquat() throws {
        var s = SyntheticSquat()
        s.depths = [0, 0.25, 0]
        s.bobs = [0: 0.4, 2: 0.4]
        let r = both(s)
        #expect(r.plain == r.traced.result)
        #expect(r.plain.reps.count == 1)
        let rep = try #require(r.plain.reps.first)
        #expect(abs(rep.bottomTime - s.truth[1].bottomTime) <= 0.1)
        #expect(r.traced.trace.frames.compactMap(\.repIndex).allSatisfy { $0 == 0 })
    }

    // (3) boundary
    @Test func angleExactlyAtCutoffIsKeptAndEpsilonAboveIsDropped() throws {
        let s = SyntheticSquat()
        let measured = try #require(both(s).plain.reps.first?.minHipKneeAnkleAngleDegrees)

        let atCutoff = both(s, analyzer(cutoff: measured))
        #expect(atCutoff.plain.reps.count == 1, "angle == cutoff must be kept")
        #expect(atCutoff.plain == atCutoff.traced.result)

        let justBelow = both(s, analyzer(cutoff: measured.nextDown))
        #expect(justBelow.plain.reps.isEmpty, "angle > cutoff must be dropped")
        #expect(justBelow.plain == justBelow.traced.result)
    }

    @Test func boundaryOnAShallowRepAndOnTheBob() throws {
        for s in [{ var x = SyntheticSquat(); x.depths = [-0.2]; return x }(), bob()] {
            // Bob: rep exists only with a permissive cutoff; read its angle that way.
            let measured = try #require(both(s, analyzer(cutoff: 180)).plain.reps.first?.minHipKneeAnkleAngleDegrees)
            #expect(both(s, analyzer(cutoff: measured)).plain.reps.count == 1)
            #expect(both(s, analyzer(cutoff: measured.nextDown)).plain.reps.isEmpty)
        }
    }

    // (4) nil angle is kept
    @Test(arguments: [0.0, -1.0])
    func unmeasurableAngleRepIsKept(cutoff: Double) throws {
        var s = SyntheticSquat()
        s.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 1.8...3.2)]
        let r = both(s, analyzer(cutoff: cutoff))
        #expect(r.plain == r.traced.result)
        #expect(r.plain.reps.count == 1)
        let rep = try #require(r.plain.reps.first)
        #expect(rep.minHipKneeAnkleAngleDegrees == nil)
        #expect(rep.verdict == .uncertain)
    }

    // (5) trace consistency
    @Test func traceIsConsistentAfterDropping() throws {
        let s = squatThenBobs()
        let r = both(s)
        let trace = r.traced.trace
        #expect(trace.frames.count == s.frames().count)
        let indices = Set(trace.frames.compactMap(\.repIndex))
        #expect(indices == Set(0..<r.traced.result.reps.count))
        for f in trace.frames {
            #expect((f.repIndex == nil) == (f.phase == .standing))
        }
        let bobStart = s.truth[1].scheduledStart
        for f in trace.frames where f.time >= bobStart {
            #expect(f.phase == .standing && f.repIndex == nil, "bob frame at \(f.time)")
        }
        let reasons = trace.keyFrames().map(\.reason)
        #expect(reasons.filter { $0 == .descentStart }.count == 1)
        #expect(reasons.filter { $0 == .bottom }.count == 1)
        #expect(reasons.filter { $0 == .ascentEnd }.count == 1)
    }

    @Test func repIndicesContiguousWhenMiddleRepDropped() throws {
        var s = SyntheticSquat()
        s.depths = [0.25, 0, 0.25]
        s.bobs = [1: 0.45]
        let r = both(s)
        #expect(r.plain == r.traced.result)
        #expect(r.plain.reps.count == 2)
        let trace = r.traced.trace
        #expect(Set(trace.frames.compactMap(\.repIndex)) == [0, 1])
        let mid = s.truth[1]
        for f in trace.frames where f.time > mid.scheduledStart + 0.2 && f.time < mid.scheduledStart + mid.scheduledDuration - 0.2 {
            #expect(f.phase == .standing && f.repIndex == nil)
        }
        // Frame repIndex order is non-decreasing.
        let seq = trace.frames.compactMap(\.repIndex)
        #expect(zip(seq, seq.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func nothingDroppedLeavesTraceAsBefore() {
        // A normal 3-rep set: filter must be a no-op (permissive cutoff gives identical output).
        var s = SyntheticSquat()
        s.depths = [0.25, 0.25, -0.2]
        let a = both(s)
        let b = both(s, analyzer(cutoff: 180))
        #expect(a.plain.reps.count == 3)
        #expect(a.plain == b.plain)
        #expect(a.traced.trace == b.traced.trace)
    }

    // (6) setting honoured
    @Test func cutoff180KeepsTheBob() throws {
        let s = bob()
        let r = both(s, analyzer(cutoff: 180))
        #expect(r.plain.reps.count == 1)
        #expect(r.plain == r.traced.result)
        let angle = try #require(r.plain.reps.first?.minHipKneeAnkleAngleDegrees)
        #expect(angle > 150)
    }

    @Test func cutoffZeroDropsEveryMeasurableRep() {
        for s in [SyntheticSquat(), squatThenBobs(), bob()] {
            let r = both(s, analyzer(cutoff: 0))
            #expect(r.plain.reps.isEmpty)
            #expect(r.plain == r.traced.result)
            #expect(r.traced.trace.frames.allSatisfy { $0.repIndex == nil && $0.phase == .standing })
        }
    }

    // (7) shallow-but-real squats must survive the default cutoff.
    @Test(arguments: [-0.2, -0.3, -0.5, -0.8])
    func shallowRealSquatSurvivesDefault(depth: Double) throws {
        var s = SyntheticSquat()
        s.depths = [depth]
        let angle = s.truth[0].minAngleDegrees
        let r = both(s)
        #expect(r.plain.reps.count == 1, "depth \(depth), angle \(angle)")
    }
}
