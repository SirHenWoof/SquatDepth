import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// P2a: ScoutMerge (docs/long-clip-perf-plan.md): scout frames outside the focus ranges plus full-rate frames
/// inside them, time order, no duplicate times; pass choice scored on the focus frames only.
@Suite("Scout merge")
struct ScoutMergeTests {

    // MARK: Builders

    /// A detection whose hip x encodes `tag`, so tests can tell which source a merged frame came from.
    private static func person(_ tag: Double) -> PersonDetection {
        PersonDetection(joints: [.leftHip: Keypoint(x: tag, y: 0.5, confidence: 0.9)])
    }

    private static func set(
        _ times: [TimeInterval], tag: Double, pass: DetectionPass = .plain, aspect: Double = 16.0 / 9.0
    ) -> CandidateSet {
        CandidateSet(
            times: times, candidates: times.map { _ in [person(tag)] }, imageAspectRatio: aspect,
            originalStartTime: 3, pass: pass)
    }

    private static func tags(_ set: CandidateSet) -> [Double] {
        set.candidates.map { $0.first?.joints[.leftHip]?.x ?? -1 }
    }

    /// 0, 0.1, ... (step 0.1) up to and including `end`.
    private static func grid(_ start: Double, _ end: Double, step: Double) -> [TimeInterval] {
        let n = Int(((end - start) / step).rounded())
        return (0...n).map { start + Double($0) * step }
    }

    private static let scoutTimes = grid(0, 100, step: 0.3)   // every 3rd frame of a 10 fps clip
    private static let fullTimes = grid(20, 30, step: 0.1)

    // MARK: focusSubset

    @Test func focusSubsetKeepsOnlyFramesInsideTheRanges() {
        let s = Self.set([0, 1, 2, 3, 4, 5], tag: 1)
        let sub = ScoutMerge.focusSubset(of: s, ranges: [1...2, 4...5])
        #expect(sub.times == [1, 2, 4, 5])
        #expect(sub.candidates.count == 4)
        #expect(sub.imageAspectRatio == s.imageAspectRatio)
        #expect(sub.originalStartTime == s.originalStartTime)
        #expect(sub.pass == s.pass)
    }

    @Test func focusSubsetRangesAreClosed() {
        let s = Self.set([0, 1, 2, 3], tag: 1)
        #expect(ScoutMerge.focusSubset(of: s, ranges: [1...2]).times == [1, 2])
    }

    @Test func focusSubsetWithNoRangesIsEmpty() {
        let s = Self.set([0, 1, 2], tag: 1)
        let sub = ScoutMerge.focusSubset(of: s, ranges: [])
        #expect(sub.times.isEmpty)
        #expect(sub.candidates.isEmpty)
    }

    @Test func focusSubsetSubsetsThePlainCompanionToo() {
        var s = Self.set([0, 1, 2, 3], tag: 1, pass: .mirrored)
        s.plainCandidates = (0..<4).map { [Self.person(Double($0))] }
        let sub = ScoutMerge.focusSubset(of: s, ranges: [1...2])
        #expect(sub.plainCandidates?.count == 2)
        #expect(sub.plainCandidates?.map { $0.first?.joints[.leftHip]?.x ?? -1 } == [1, 2])
    }

    // MARK: merge

    @Test func mergeReplacesScoutFramesInsideTheRangeWithFullRateOnes() {
        let scout = Self.set(Self.scoutTimes, tag: 1)
        let plain = Self.set(Self.fullTimes, tag: 2)
        let r = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: plain, focusMirrored: nil)
        let m = r.set
        #expect(zip(m.times, m.times.dropFirst()).allSatisfy { $0 < $1 })           // strictly increasing
        let inside = m.times.indices.filter { m.times[$0] >= 20 && m.times[$0] <= 30 }
        #expect(inside.count == Self.fullTimes.count)
        #expect(inside.allSatisfy { Self.tags(m)[$0] == 2 })
        #expect(m.times.indices.filter { !inside.contains($0) }.allSatisfy { Self.tags(m)[$0] == 1 })
        #expect(m.candidates.count == m.times.count)
        #expect(r.focusIndices == inside)
    }

    @Test func mergeKeepsScoutFramesOutsideTheRangesUntouched() {
        let scout = Self.set(Self.scoutTimes, tag: 1)
        let plain = Self.set(Self.fullTimes, tag: 2)
        let m = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: plain, focusMirrored: nil).set
        let expectedOutside = Self.scoutTimes.filter { $0 < 20 || $0 > 30 }
        #expect(m.times.filter { $0 < 20 || $0 > 30 } == expectedOutside)
    }

    @Test func mergeKeepsAspectStartAndPlainPass() {
        let scout = Self.set(Self.scoutTimes, tag: 1, aspect: 9.0 / 16.0)
        let plain = Self.set(Self.fullTimes, tag: 2, aspect: 9.0 / 16.0)
        let m = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: plain, focusMirrored: nil).set
        #expect(m.imageAspectRatio == 9.0 / 16.0)
        #expect(m.originalStartTime == 3)
        #expect(m.pass == .plain)
        #expect(m.plainCandidates == nil)
    }

    @Test func mergeWithNoRangesReturnsTheScoutSet() {
        let scout = Self.set(Self.scoutTimes, tag: 1)
        let plain = Self.set(Self.fullTimes, tag: 2)
        let r = ScoutMerge.merge(scout: scout, ranges: [], focusPlain: plain, focusMirrored: nil)
        #expect(r.set.times == scout.times)
        #expect(r.set.candidates == scout.candidates)
        #expect(r.focusIndices.isEmpty)
    }

    @Test func mergeIgnoresFullRateFramesOutsideTheRanges() {
        let scout = Self.set(Self.scoutTimes, tag: 1)
        let plain = Self.set(Self.grid(15, 35, step: 0.1), tag: 2)   // wider than the range
        let m = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: plain, focusMirrored: nil).set
        let outside = m.times.indices.filter { m.times[$0] < 20 || m.times[$0] > 30 }
        #expect(outside.allSatisfy { Self.tags(m)[$0] == 1 })
    }

    @Test func mergeDedupesEqualTimes() {
        // Scout frame at 20 and a full-rate frame at 20 (and a repeated full-rate time): one frame per time.
        let scout = Self.set([0, 10, 20, 30, 40], tag: 1)
        let full = Self.set([20, 20, 21, 22, 30], tag: 2)
        let m = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: full, focusMirrored: nil).set
        #expect(m.times == [0, 10, 20, 21, 22, 30, 40])
        #expect(Self.tags(m) == [1, 1, 2, 2, 2, 2, 1])
    }

    @Test func mergeKeepsTheFullRateFrameWhenAScoutFrameIsWithinEpsilonAcrossTheEdge() {
        // The scout frame is just outside the range, the full-rate one just inside, < timeEpsilon apart: one frame.
        let scout = Self.set([0, 20 - 5e-7, 40], tag: 1)
        let full = Self.set([20, 25], tag: 2)
        let r = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: full, focusMirrored: nil)
        #expect(r.set.times == [0, 20, 25, 40])
        #expect(Self.tags(r.set) == [1, 2, 2, 1])
        #expect(r.focusIndices == [1, 2])
        // And at the upper edge.
        let scout2 = Self.set([0, 30 + 5e-7, 40], tag: 1)
        let r2 = ScoutMerge.merge(scout: scout2, ranges: [20...30], focusPlain: Self.set([25, 30], tag: 2), focusMirrored: nil)
        #expect(r2.set.times == [0, 25, 30, 40])
        #expect(Self.tags(r2.set) == [1, 2, 2, 1])
        #expect(r2.focusIndices == [1, 2])
    }

    @Test func mergeSortsOutOfOrderFullRateInput() {
        let scout = Self.set([0, 10, 40], tag: 1)
        let full = Self.set([22, 20, 21], tag: 2)
        let m = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: full, focusMirrored: nil).set
        #expect(m.times == [0, 10, 20, 21, 22, 40])
    }

    @Test func mergeTwoRangesKeepsTimeOrderAcrossThem() {
        let scout = Self.set(Self.grid(0, 100, step: 5), tag: 1)
        let full = Self.set(Self.grid(10, 20, step: 1) + Self.grid(60, 70, step: 1), tag: 2)
        let r = ScoutMerge.merge(scout: scout, ranges: [10...20, 60...70], focusPlain: full, focusMirrored: nil)
        #expect(zip(r.set.times, r.set.times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(r.focusIndices.count == 22)
        #expect(r.focusIndices.allSatisfy { Self.tags(r.set)[$0] == 2 })
        #expect(r.set.times.contains(0) && r.set.times.contains(100))
    }

    // MARK: pass choice on the focus frames only

    /// A squatting lifter visible only in the focus window of a mirrored-friendly scene: mirrored finds a lifter,
    /// plain finds nobody. Outside the focus window the scout (plain) frames hold a different, hopeless picture.
    @Test func passChoiceIsScoredOnTheFocusFramesOnly() {
        let squatter = SyntheticCrowd(
            people: [.squatter(cx: 0.5, depths: [0.4, 0.4, 0.4], holdBefore: 1)], frameCount: 300, fps: 10)
        let good = squatter.candidateSet()                                   // 0...29.9 s, a clear lifter
        let nobody = CandidateSet(
            times: good.times, candidates: good.times.map { _ in [] }, imageAspectRatio: good.imageAspectRatio)
        var mirrored = good
        mirrored.pass = .mirrored
        // Scout: 3x sparser, plain frames that are EMPTY everywhere (would make plain look equal to nobody anyway).
        let scoutTimes = stride(from: 0.0, through: 29.9, by: 0.3).map { $0 }
        let scout = CandidateSet(
            times: scoutTimes, candidates: scoutTimes.map { _ in [] }, imageAspectRatio: good.imageAspectRatio)
        let r = ScoutMerge.merge(
            scout: scout, ranges: [0...29.9], focusPlain: nobody, focusMirrored: mirrored)
        #expect(r.decision?.chosen == .mirrored)
        #expect(r.set.pass == .mirrored)
        #expect(r.set.plainCandidates?.count == r.set.times.count)
    }

    @Test func decisionMatchesPassChooserOnTheFocusSubsets() {
        let crowd = SyntheticCrowd(
            people: [.squatter(cx: 0.5, depths: [0.4, 0.4, 0.4], holdBefore: 1)], frameCount: 300, fps: 10)
        let plain = crowd.candidateSet()
        var mirrored = plain
        mirrored.pass = .mirrored
        let scout = Self.set(stride(from: 0.0, through: 29.9, by: 0.3).map { $0 }, tag: 1, aspect: plain.imageAspectRatio)
        let ranges: [ClosedRange<TimeInterval>] = [0...29.9]
        let r = ScoutMerge.merge(scout: scout, ranges: ranges, focusPlain: plain, focusMirrored: mirrored)
        let expected = PassChooser.decide(
            plain: ScoutMerge.focusSubset(of: plain, ranges: ranges),
            mirrored: ScoutMerge.focusSubset(of: mirrored, ranges: ranges))
        #expect(r.decision == expected)
    }

    @Test func noMirroredSetMeansNoDecisionAndPlainPass() {
        let scout = Self.set(Self.scoutTimes, tag: 1)
        let plain = Self.set(Self.fullTimes, tag: 2)
        let r = ScoutMerge.merge(scout: scout, ranges: [20...30], focusPlain: plain, focusMirrored: nil)
        #expect(r.decision == nil)
        #expect(r.set.pass == .plain)
    }

    @Test func mirroredWinningKeepsPlainCompanionAlignedWithTimes() {
        let crowd = SyntheticCrowd(
            people: [.squatter(cx: 0.5, depths: [0.4, 0.4, 0.4], holdBefore: 1)], frameCount: 300, fps: 10)
        let good = crowd.candidateSet()
        let nobody = CandidateSet(
            times: good.times, candidates: good.times.map { _ in [] }, imageAspectRatio: good.imageAspectRatio)
        var mirrored = good
        mirrored.pass = .mirrored
        let scout = Self.set(Self.grid(0, 40, step: 0.5), tag: 1, aspect: good.imageAspectRatio)
        let r = ScoutMerge.merge(scout: scout, ranges: [10...20], focusPlain: nobody, focusMirrored: mirrored)
        #expect(r.set.pass == .mirrored)
        #expect(r.set.plainCandidates?.count == r.set.times.count)
        // Outside the range the scout (plain) frames are in both arrays; inside, the plain companion is the empty plain pass.
        var outsideOK = true, insideOK = true
        for i in r.set.times.indices {
            let t = r.set.times[i]
            if t < 10 || t > 20 {
                outsideOK = outsideOK && r.set.candidates[i] == r.set.plainCandidates?[i]
            } else {
                insideOK = insideOK && r.set.plainCandidates?[i].isEmpty == true
            }
        }
        #expect(outsideOK)
        #expect(insideOK)
    }
}
