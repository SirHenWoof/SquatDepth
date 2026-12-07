import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Milestone 5, P1: who the person picker offers (`pickableTracks`) and which frame it shows (`pickerFrame`).
///
/// CONTRACT (approved D13)
///  * pickable = eligible OR squatMotion >= config.minSquatMotion (inclusive); tracks without a score are not
///    pickable. Keep the top 6 by `score` (ties -> lower id). Order left to right by the MEDIAN anchor x
///    (`SubjectTracking.anchor`), ties -> lower id. Fewer than 2 pickable => []. Independent of `status`.
///  * pickerFrame(for: pickable, clipFrameCount: N): frame with the most pickable tracks detected; ties ->
///    largest SMALLEST person-box height among the present tracks, then nearest the clip midpoint
///    Double(N - 1) / 2, then lowest index. `present` = detected pickable tracks in `pickable` order;
///    `missing` = each other pickable track -> its own frame with the largest person box (earliest on ties).
///    Empty pickable => nil; nil also when no pickable id names a known track. Unknown ids and repeats
///    (after the first) are ignored. A missing or non-finite `boxes[f]` counts as height 0.
///  * pickerFrame(for:in: set) == pickerFrame(for:clipFrameCount: set.candidates.count).
///  * track(id:) = the first track in `tracks` with that id, or nil.
@Suite("Subject picking (person picker)")
struct SubjectPickingTests {

    // MARK: Hand-built selections (exact control of scores, positions and box heights)

    /// One detection: hips at `x` (so the anchor x is exactly `x`), person box height `h`, width 0.02.
    /// Box width is constant, so "largest box" by height and by area agree.
    private static func detection(x: Double, h: Double) -> PersonDetection {
        let base = 0.1
        return PersonDetection(joints: [
            .leftHip: Keypoint(x: x, y: base + 0.5 * h, confidence: 0.9),
            .rightHip: Keypoint(x: x, y: base + 0.5 * h, confidence: 0.9),
            .leftKnee: Keypoint(x: x, y: base + 0.25 * h, confidence: 0.9),
            .leftAnkle: Keypoint(x: x - 0.01, y: base, confidence: 0.9),
            .nose: Keypoint(x: x + 0.01, y: base + h, confidence: 0.9),
        ])
    }

    /// Track with a detection (and matching boxes) in each listed frame.
    private static func track(_ id: TrackID, _ frames: [Int: (x: Double, h: Double)]) -> SubjectTrack {
        var dets: [Int: PersonDetection] = [:]
        var boxes: [Int: TrackBox] = [:]
        for (f, v) in frames {
            let d = detection(x: v.x, h: v.h)
            dets[f] = d
            boxes[f] = TrackBox(
                person: SubjectTracking.bounds(Array(d.joints.values))!,
                lowerBody: SubjectTracking.bounds(SubjectTracking.lowerJoints.compactMap { d.joints[$0] }))
        }
        return SubjectTrack(id: id, detections: dets, boxes: boxes)
    }

    /// Track seen in `frames` at constant x and height.
    private static func track(_ id: TrackID, x: Double, h: Double = 0.4, frames: Range<Int> = 0..<30) -> SubjectTrack {
        track(id, Dictionary(uniqueKeysWithValues: frames.map { ($0, (x: x, h: h)) }))
    }

    private static func score(eligible: Bool, motion: Double, score: Double? = nil) -> TrackScore {
        TrackScore(frames: 30, validCoverage: 0.5, squatMotion: motion, score: score ?? motion, eligible: eligible)
    }

    private static func selection(
        _ tracks: [SubjectTrack], _ scores: [TrackID: TrackScore], status: SubjectSelection.Status = .ambiguous,
        autoChoice: TrackID? = nil
    ) -> SubjectSelection {
        SubjectSelection(tracks: tracks, scores: scores, autoChoice: autoChoice, status: status, imageAspectRatio: 16.0 / 9.0)
    }

    /// Every pickable track with an eligible score; used by the picker-frame tests.
    private static func eligibleScores(_ ids: [TrackID]) -> [TrackID: TrackScore] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, score(eligible: true, motion: 1.0)) })
    }

    // MARK: pickableTracks: who is offered

    @Test func briefPasserByIsExcluded() {
        let sel = Self.selection(
            [Self.track(0, x: 0.2), Self.track(1, x: 0.5), Self.track(2, x: 0.8, frames: 10..<16)],
            [0: Self.score(eligible: true, motion: 0.05), 1: Self.score(eligible: true, motion: 1.2),
             2: Self.score(eligible: false, motion: 0.1)])
        #expect(sel.pickableTracks() == [0, 1])
    }

    @Test func ineligibleTrackThatSquatsIsIncluded() {
        // The overshadowed-lifter case: a lifter seen too briefly to be eligible must still be offered.
        let sel = Self.selection(
            [Self.track(0, x: 0.15), Self.track(1, x: 0.6, frames: 10..<22)],
            [0: Self.score(eligible: true, motion: 0.0), 1: Self.score(eligible: false, motion: 1.4)])
        #expect(sel.pickableTracks() == [0, 1])
    }

    @Test func minSquatMotionIsInclusiveForIneligibleTracks() {
        let tracks = [Self.track(0, x: 0.2), Self.track(1, x: 0.7)]
        var config = SubjectSelection.Config()
        config.minSquatMotion = 0.3
        let at = Self.selection(tracks, [0: Self.score(eligible: true, motion: 0), 1: Self.score(eligible: false, motion: 0.3)])
        let below = Self.selection(tracks, [0: Self.score(eligible: true, motion: 0), 1: Self.score(eligible: false, motion: 0.3.nextDown)])
        #expect(at.pickableTracks(config: config) == [0, 1], "motion == minSquatMotion is pickable")
        #expect(below.pickableTracks(config: config) == [], "just below: only one pickable => no choice")
    }

    @Test func usesTheConfiguredMinSquatMotion() {
        let sel = Self.selection(
            [Self.track(0, x: 0.2), Self.track(1, x: 0.7)],
            [0: Self.score(eligible: true, motion: 0), 1: Self.score(eligible: false, motion: 0.2)])
        var low = SubjectSelection.Config()
        low.minSquatMotion = 0.15
        #expect(sel.pickableTracks() == [], "0.2 < default 0.25")
        #expect(sel.pickableTracks(config: low) == [0, 1])
    }

    @Test func eligibleTrackIsPickableEvenWithoutMotion() {
        let sel = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.6)],
            [0: Self.score(eligible: true, motion: 0), 1: Self.score(eligible: true, motion: 0)])
        #expect(sel.pickableTracks() == [0, 1])
    }

    @Test func trackWithoutScoreIsNotPickable() {
        let sel = Self.selection(
            [Self.track(0, x: 0.2), Self.track(1, x: 0.5), Self.track(2, x: 0.8)],
            [0: Self.score(eligible: true, motion: 1), 1: Self.score(eligible: true, motion: 1)])
        #expect(sel.pickableTracks() == [0, 1])
    }

    @Test func capOfSixKeepsTheHighestScores() {
        // 8 pickable tracks; ids in x order; scores chosen so that ids 1 and 4 are the two lowest.
        let scores: [Double] = [0.9, 0.1, 0.8, 0.7, 0.2, 0.6, 0.5, 0.4]
        let tracks = (0..<8).map { Self.track($0, x: 0.05 + 0.1 * Double($0)) }
        let sel = Self.selection(tracks, Dictionary(uniqueKeysWithValues: scores.enumerated().map {
            ($0.offset, Self.score(eligible: true, motion: 1, score: $0.element))
        }))
        #expect(SubjectSelection.maxPickableTracks == 6)
        #expect(sel.pickableTracks() == [0, 2, 3, 5, 6, 7])
    }

    @Test func capUsesScoreNotSquatMotion() {
        // squatMotion ranks the opposite way to score; the cap must follow `score`.
        let tracks = (0..<7).map { Self.track($0, x: 0.05 + 0.1 * Double($0)) }
        var scores: [TrackID: TrackScore] = [:]
        for i in 0..<7 { scores[i] = Self.score(eligible: true, motion: Double(i), score: Double(7 - i)) }
        #expect(Self.selection(tracks, scores).pickableTracks() == [0, 1, 2, 3, 4, 5])
    }

    @Test func capTieAtTheBoundaryKeepsLowerIDs() {
        // 7 tracks with identical scores: the highest id (6) is dropped. x order is the reverse of id order.
        let tracks = (0..<7).map { Self.track($0, x: 0.9 - 0.1 * Double($0)) }
        let scores = Dictionary(uniqueKeysWithValues: (0..<7).map { ($0, Self.score(eligible: true, motion: 1, score: 0.5)) })
        #expect(Self.selection(tracks, scores).pickableTracks() == [5, 4, 3, 2, 1, 0])
    }

    @Test func capRemovesTheLowestEvenWhenItIsLeftmost() {
        let tracks = (0..<7).map { Self.track($0, x: 0.05 + 0.1 * Double($0)) }
        var scores = Dictionary(uniqueKeysWithValues: (0..<7).map { ($0, Self.score(eligible: true, motion: 1, score: 1.0)) })
        scores[0] = Self.score(eligible: true, motion: 1, score: 0.01)
        #expect(Self.selection(tracks, scores).pickableTracks() == [1, 2, 3, 4, 5, 6])
    }

    @Test func orderedLeftToRight() {
        // ids are NOT in x order; scores are NOT in x order.
        let sel = Self.selection(
            [Self.track(0, x: 0.7), Self.track(1, x: 0.1), Self.track(2, x: 0.45)],
            [0: Self.score(eligible: true, motion: 2), 1: Self.score(eligible: true, motion: 0),
             2: Self.score(eligible: false, motion: 0.9)])
        #expect(sel.pickableTracks() == [1, 2, 0])
    }

    @Test func orderUsesMedianNotMeanAnchorX() {
        // Track 0: x = 0.2 in 9 frames, 0.95 in 2 (mean ~0.336, median 0.2). Track 1: x = 0.3 always.
        var frames0: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<11 { frames0[f] = (x: f < 9 ? 0.2 : 0.95, h: 0.4) }
        let sel = Self.selection(
            [Self.track(0, frames0), Self.track(1, x: 0.3, frames: 0..<11)],
            Self.eligibleScores([0, 1]))
        #expect(sel.pickableTracks() == [0, 1], "median x 0.2 < 0.3 (the mean, 0.336, would order 1 first)")
    }

    @Test func equalMedianXOrdersByID() {
        let sel = Self.selection(
            [Self.track(2, x: 0.5), Self.track(0, x: 0.8), Self.track(1, x: 0.5)],
            Self.eligibleScores([0, 1, 2]))
        #expect(sel.pickableTracks() == [1, 2, 0])
    }

    @Test func fewerThanTwoPickableGivesEmpty() {
        let one = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.6, frames: 0..<5), Self.track(2, x: 0.9, frames: 3..<8)],
            [0: Self.score(eligible: true, motion: 1.2), 1: Self.score(eligible: false, motion: 0.1),
             2: Self.score(eligible: false, motion: 0)], status: .chosen, autoChoice: 0)
        #expect(one.pickableTracks() == [])
        let none = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.6)],
            [0: Self.score(eligible: false, motion: 0), 1: Self.score(eligible: false, motion: 0.1)], status: .none)
        #expect(none.pickableTracks() == [])
        #expect(SubjectSelection.empty.pickableTracks() == [])
        let single = Self.selection([Self.track(0, x: 0.5)], Self.eligibleScores([0]), status: .chosen, autoChoice: 0)
        #expect(single.pickableTracks() == [])
    }

    @Test func pickableIgnoresStatusAndAutoChoice() {
        // D14: "Change person" is offered whenever >= 2 pickable, even after an automatic choice.
        let tracks = [Self.track(0, x: 0.2), Self.track(1, x: 0.7)]
        let scores = [0: Self.score(eligible: true, motion: 0.05), 1: Self.score(eligible: true, motion: 1.3)]
        #expect(Self.selection(tracks, scores, status: .chosen, autoChoice: 1).pickableTracks() == [0, 1])
        #expect(Self.selection(tracks, scores, status: .ambiguous).pickableTracks() == [0, 1])
    }

    @Test func pickableIndependentOfTracksArrayOrder() {
        let tracks = (0..<8).map { Self.track($0, x: [0.6, 0.1, 0.35, 0.9, 0.25, 0.75, 0.5, 0.05][$0]) }
        let scores = Dictionary(uniqueKeysWithValues: (0..<8).map {
            ($0, Self.score(eligible: $0 % 2 == 0, motion: [0.3, 0.9, 0.1, 0.5, 0.26, 0.0, 0.7, 0.4][$0]))
        })
        let base = Self.selection(tracks, scores).pickableTracks()
        #expect(base.count >= 2, "precondition: a real choice (\(base))")
        var rng = CrowdRNG(seed: 42)
        for _ in 0..<10 {
            #expect(Self.selection(tracks.shuffled(using: &rng), scores).pickableTracks() == base)
        }
        #expect(Self.selection(tracks.reversed(), scores).pickableTracks() == base)
    }

    // MARK: pickerFrame

    @Test func emptyPickableGivesNil() {
        let sel = Self.selection([Self.track(0, x: 0.3), Self.track(1, x: 0.7)], Self.eligibleScores([0, 1]))
        #expect(sel.pickerFrame(for: [], clipFrameCount: 30) == nil)
    }

    @Test func twoPeopleAlwaysVisibleGiveOneFrameWithBothAndNothingMissing() throws {
        let sel = Self.selection([Self.track(0, x: 0.3), Self.track(1, x: 0.7)], Self.eligibleScores([0, 1]))
        let pickable = sel.pickableTracks()
        #expect(pickable == [0, 1])
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 30))
        #expect(frame.present == [0, 1])
        #expect(frame.missing.isEmpty)
        #expect((0..<30).contains(frame.frameIndex))
    }

    @Test func personArrivingAfterTheOtherLeavesIsMissingWithItsBestFrame() throws {
        // A (id 0) in frames 0..<10, tallest (0.6) at frame 3; B (id 1) in frames 20..<30, tallest (0.5) at 25.
        var a: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<10 { a[f] = (x: 0.3, h: f == 3 ? 0.6 : 0.4) }
        var b: [Int: (x: Double, h: Double)] = [:]
        for f in 20..<30 { b[f] = (x: 0.7, h: f == 25 ? 0.5 : 0.3) }
        let sel = Self.selection([Self.track(0, a), Self.track(1, b)], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 30))
        // Every candidate frame has 1 present; largest smallest height = A's 0.6 at frame 3.
        #expect(frame == PickerFrame(frameIndex: 3, present: [0], missing: [1: 25]))
    }

    @Test func missingBestFrameTieGoesToTheEarliestFrame() throws {
        // Several scenarios, each with 8 frames of B tied at its max height; candidates come from a Dictionary,
        // so an implementation without the earliest-frame rule passes each scenario ~1/8 of the time at best.
        for start in [20, 33, 47, 61] {
            var a: [Int: (x: Double, h: Double)] = [:]
            for f in 0..<10 { a[f] = (x: 0.3, h: f == 4 ? 0.7 : 0.4) }
            var b: [Int: (x: Double, h: Double)] = [:]
            let tied = Set(stride(from: start + 1, to: start + 17, by: 2))  // 8 frames
            for f in start..<(start + 18) { b[f] = (x: 0.7, h: tied.contains(f) ? 0.5 : 0.3) }
            let sel = Self.selection([Self.track(0, a), Self.track(1, b)], Self.eligibleScores([0, 1]))
            let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: start + 18))
            #expect(frame == PickerFrame(frameIndex: 4, present: [0], missing: [1: start + 1]), "start \(start)")
        }
    }

    @Test func tieBreak1MostPickableTracksPresentWins() throws {
        // A alone in 0..<5 (and very tall there); A and B together in 5..<10 at 0.3. Two present beats one tall.
        var a: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<10 { a[f] = (x: 0.3, h: f < 5 ? 0.9 : 0.3) }
        let b = Self.track(1, x: 0.7, h: 0.3, frames: 5..<15)
        let sel = Self.selection([Self.track(0, a), b], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 15))
        #expect(frame.present == [0, 1])
        #expect(frame.missing.isEmpty)
        // Overlap 5..<10 is flat, so the midpoint (7) decides.
        #expect(frame.frameIndex == 7)
    }

    @Test func tieBreak1CountsOnlyPickableTracks() throws {
        // Non-pickable track 2 is present with A in 0..<10; A and B together only in 20..<25.
        let a = Self.track(0, x: 0.2, h: 0.4, frames: 0..<30)
        let b = Self.track(1, x: 0.6, h: 0.4, frames: 20..<25)
        let other = Self.track(2, x: 0.9, h: 0.4, frames: 0..<10)
        let sel = Self.selection([a, b, other], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 30))
        #expect(frame.present == [0, 1])
        #expect((20..<25).contains(frame.frameIndex))
    }

    @Test func tieBreak2LargestSmallestPresentHeightWins() throws {
        // Both present in 0..<10. Frame 2: 0.8 / 0.3 (bigger sum and max, min 0.3); frame 6: 0.5 / 0.5 (min 0.5).
        var a: [Int: (x: Double, h: Double)] = [:]
        var b: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<10 {
            a[f] = (x: 0.3, h: f == 2 ? 0.8 : (f == 6 ? 0.5 : 0.4))
            b[f] = (x: 0.7, h: f == 2 ? 0.3 : (f == 6 ? 0.5 : 0.4))
        }
        let sel = Self.selection([Self.track(0, a), Self.track(1, b)], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 10))
        #expect(frame == PickerFrame(frameIndex: 6, present: [0, 1], missing: [:]),
                "frame 6 beats frame 2 (larger max/sum) and frames 4/5 (nearer the midpoint)")
    }

    @Test func tieBreak3NearestClipMidpointWins() throws {
        let sel = Self.selection(
            [Self.track(0, x: 0.3, frames: 0..<21), Self.track(1, x: 0.7, frames: 0..<21)], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 21))
        #expect(frame.frameIndex == 10)
    }

    @Test func tieBreak3MidpointIsTheClipsNotTheTracks() throws {
        // Tracks seen only in 0..<10 of a 40-frame clip: clip midpoint 19.5 => frame 9 (track-span midpoint would give 4).
        let early = Self.selection(
            [Self.track(0, x: 0.3, frames: 0..<10), Self.track(1, x: 0.7, frames: 0..<10)], Self.eligibleScores([0, 1]))
        #expect(early.pickerFrame(for: [0, 1], clipFrameCount: 40)?.frameIndex == 9)
        let late = Self.selection(
            [Self.track(0, x: 0.3, frames: 30..<40), Self.track(1, x: 0.7, frames: 30..<40)], Self.eligibleScores([0, 1]))
        #expect(late.pickerFrame(for: [0, 1], clipFrameCount: 40)?.frameIndex == 30)
    }

    @Test func tieBreak4EquidistantFromMidpointTakesTheLowerIndex() throws {
        // (clipFrameCount, lower, upper): both tracks only in `lower` and `upper`, symmetric about the midpoint
        // Double(N - 1) / 2 = 5, 9.5, 20, 50.5. Candidate frames come from Dictionary iteration, so an
        // implementation without the lowest-index rule passes all 10 scenarios with probability ~2^-10.
        let cases: [(n: Int, lo: Int, hi: Int)] = [
            (11, 4, 6), (11, 0, 10), (20, 9, 10), (20, 3, 16), (20, 0, 19),
            (41, 19, 21), (41, 10, 30), (102, 50, 51), (102, 0, 101), (102, 37, 64),
        ]
        for c in cases {
            let fa: [Int: (x: Double, h: Double)] = [c.lo: (x: 0.3, h: 0.4), c.hi: (x: 0.3, h: 0.4)]
            let fb: [Int: (x: Double, h: Double)] = [c.lo: (x: 0.7, h: 0.4), c.hi: (x: 0.7, h: 0.4)]
            let sel = Self.selection([Self.track(0, fa), Self.track(1, fb)], Self.eligibleScores([0, 1]))
            #expect(sel.pickerFrame(for: [0, 1], clipFrameCount: c.n)?.frameIndex == c.lo, "\(c)")
        }
    }

    @Test func presentFollowsThePickableArgumentOrder() throws {
        let sel = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.5), Self.track(2, x: 0.7, frames: 0..<5)],
            Self.eligibleScores([0, 1, 2]))
        let frame = try #require(sel.pickerFrame(for: [2, 0, 1], clipFrameCount: 30))
        // Only frames 0..<5 have all three; flat heights => nearest the midpoint 14.5 within them is 4.
        #expect(frame == PickerFrame(frameIndex: 4, present: [2, 0, 1], missing: [:]))
    }

    @Test func pickerFrameIndependentOfTracksArrayOrder() throws {
        var a: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<12 { a[f] = (x: 0.2, h: 0.3 + 0.01 * Double(f % 5)) }
        var b: [Int: (x: Double, h: Double)] = [:]
        for f in 8..<25 { b[f] = (x: 0.5, h: 0.35 + 0.02 * Double(f % 3)) }
        var c: [Int: (x: Double, h: Double)] = [:]
        for f in 30..<40 { c[f] = (x: 0.8, h: f == 33 ? 0.6 : 0.4) }
        let tracks = [Self.track(0, a), Self.track(1, b), Self.track(2, c)]
        let scores = Self.eligibleScores([0, 1, 2])
        let pickable = Self.selection(tracks, scores).pickableTracks()
        let base = try #require(Self.selection(tracks, scores).pickerFrame(for: pickable, clipFrameCount: 40))
        #expect(base.missing[2] == 33)
        var rng = CrowdRNG(seed: 7)
        for _ in 0..<10 {
            let sel = Self.selection(tracks.shuffled(using: &rng), scores)
            #expect(sel.pickableTracks() == pickable)
            #expect(sel.pickerFrame(for: pickable, clipFrameCount: 40) == base)
        }
    }

    @Test func deterministicAcrossRepeatedCalls() throws {
        var a: [Int: (x: Double, h: Double)] = [:]
        for f in 0..<20 { a[f] = (x: 0.25, h: 0.4) }
        var b: [Int: (x: Double, h: Double)] = [:]
        for f in 5..<20 { b[f] = (x: 0.75, h: 0.4) }
        let sel = Self.selection([Self.track(0, a), Self.track(1, b)], Self.eligibleScores([0, 1]))
        let p = sel.pickableTracks()
        let f = sel.pickerFrame(for: p, clipFrameCount: 20)
        #expect(f != nil)
        for _ in 0..<20 {
            #expect(sel.pickableTracks() == p)
            #expect(sel.pickerFrame(for: p, clipFrameCount: 20) == f)
        }
    }

    // MARK: Edge cases

    @Test func duplicateAndUnknownIDsInPickableAreIgnored() throws {
        let sel = Self.selection([Self.track(0, x: 0.3), Self.track(1, x: 0.7)], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [1, 99, 0, 1], clipFrameCount: 30))
        #expect(frame.present == [1, 0])
        #expect(frame.missing.isEmpty, "99 is neither present nor missing (\(frame.missing))")
        // Same with the known tracks apart, so `missing` is not trivially empty.
        let apart = Self.selection(
            [Self.track(0, x: 0.3, frames: 0..<10), Self.track(1, x: 0.7, h: 0.5, frames: 20..<30)],
            Self.eligibleScores([0, 1]))
        let f2 = try #require(apart.pickerFrame(for: [1, 99, 0, 1], clipFrameCount: 30))
        #expect(f2.present == [1])
        #expect(Set(f2.missing.keys) == [0])
        #expect(!f2.present.contains(99) && f2.missing[99] == nil)
    }

    @Test func onlyUnknownIDsGiveNil() {
        let sel = Self.selection([Self.track(0, x: 0.3), Self.track(1, x: 0.7)], Self.eligibleScores([0, 1]))
        #expect(sel.pickerFrame(for: [7, 99], clipFrameCount: 30) == nil)
        #expect(sel.pickerFrame(for: [99, 99], clipFrameCount: 30) == nil)
    }

    @Test func duplicateTrackIDInTracksIsOfferedOnce() {
        let sel = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.7), Self.track(1, x: 0.5)], Self.eligibleScores([0, 1]))
        let p = sel.pickableTracks()
        #expect(p == [0, 1])
        #expect(p.filter { $0 == 1 }.count == 1)
    }

    @Test func nanScoreRanksLastAndIsDroppedByTheCap() {
        // 7 pickable, all score 1 except one NaN: the NaN track is the one the cap removes (wherever it sits).
        for nanID in [0, 3, 6] {
            let tracks = (0..<7).map { Self.track($0, x: 0.05 + 0.1 * Double($0)) }
            var scores = Dictionary(uniqueKeysWithValues: (0..<7).map { ($0, Self.score(eligible: true, motion: 1, score: 1)) })
            scores[nanID] = Self.score(eligible: true, motion: 1, score: .nan)
            #expect(Self.selection(tracks, scores).pickableTracks() == (0..<7).filter { $0 != nanID }, "NaN at \(nanID)")
        }
    }

    @Test func nanScoreBelowTheCapIsStillOffered() {
        let sel = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.7)],
            [0: Self.score(eligible: true, motion: 1, score: .nan), 1: Self.score(eligible: true, motion: 1)])
        #expect(sel.pickableTracks() == [0, 1], "NaN ranks last but is not excluded when the cap is not reached")
    }

    @Test func nanSquatMotionOnIneligibleTrackIsNotPickable() {
        let sel = Self.selection(
            [Self.track(0, x: 0.3), Self.track(1, x: 0.7)],
            [0: Self.score(eligible: true, motion: 1), 1: Self.score(eligible: false, motion: .nan, score: 1)])
        #expect(sel.pickableTracks() == [])
    }

    /// Track whose detections have only a nose (no hips, knees, shoulders or ankles => no anchor).
    private static func anchorlessTrack(_ id: TrackID, x: Double, frames: Range<Int> = 0..<30) -> SubjectTrack {
        var dets: [Int: PersonDetection] = [:]
        var boxes: [Int: TrackBox] = [:]
        for f in frames {
            dets[f] = PersonDetection(joints: [.nose: Keypoint(x: x, y: 0.8, confidence: 0.9)])
            boxes[f] = TrackBox(person: NormalizedBox(minX: x, minY: 0.8, maxX: x, maxY: 0.8), lowerBody: nil)
        }
        return SubjectTrack(id: id, detections: dets, boxes: boxes)
    }

    @Test func trackWithoutAnchorSortsAfterAnchoredTracks() {
        // Anchorless ids 0 and 3 (nose far left) go last, by id; anchored 2 (x 0.5) and 1 (x 0.8) first.
        let tracks = [Self.anchorlessTrack(3, x: 0.02), Self.track(1, x: 0.8), Self.anchorlessTrack(0, x: 0.01), Self.track(2, x: 0.5)]
        let sel = Self.selection(tracks, Self.eligibleScores([0, 1, 2, 3]))
        #expect(SubjectTracking.anchor(of: tracks[0].detections[0]!.joints) == nil, "precondition: no anchor")
        #expect(sel.pickableTracks() == [2, 1, 0, 3])
    }

    @Test func missingBoxCountsAsHeightZero() throws {
        // Both in 0..<11 at 0.4; frame 5 (the midpoint) is tallest (0.9) but A has no box there => min height 0.
        var a = Self.track(0, Dictionary(uniqueKeysWithValues: (0..<11).map { ($0, (x: 0.3, h: $0 == 5 ? 0.9 : 0.4)) }))
        let b = Self.track(1, Dictionary(uniqueKeysWithValues: (0..<11).map { ($0, (x: 0.7, h: $0 == 5 ? 0.9 : 0.4)) }))
        a.boxes[5] = nil
        let sel = Self.selection([a, b], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 11))
        #expect(frame == PickerFrame(frameIndex: 4, present: [0, 1], missing: [:]), "frame 5 loses tie-break 2")
    }

    @Test func missingTrackWithNoBoxesAtAllUsesItsEarliestFrame() throws {
        let a = Self.track(0, x: 0.3, h: 0.5, frames: 0..<10)
        var b = Self.track(1, x: 0.7, h: 0.4, frames: 20..<25)
        b.boxes = [:]
        let sel = Self.selection([a, b], Self.eligibleScores([0, 1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 30))
        #expect(frame.present == [0])
        #expect(frame.missing == [1: 20])
    }

    @Test func nanBoxCountsAsHeightZeroAndLosesToAFiniteBox() throws {
        for bad in [Double.nan, .infinity] {
            var a = Self.track(0, Dictionary(uniqueKeysWithValues: (0..<11).map { ($0, (x: 0.3, h: $0 == 5 ? 0.9 : 0.4)) }))
            let b = Self.track(1, Dictionary(uniqueKeysWithValues: (0..<11).map { ($0, (x: 0.7, h: $0 == 5 ? 0.9 : 0.4)) }))
            a.boxes[5]?.person.maxY = bad
            let sel = Self.selection([a, b], Self.eligibleScores([0, 1]))
            let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 11))
            #expect(frame.frameIndex == 4, "non-finite (\(bad)) box at frame 5 must lose tie-break 2")
            #expect(frame.present == [0, 1])
        }
        // A missing track whose tallest-looking frame has a NaN box: the NaN frame is not chosen.
        let a = Self.track(0, x: 0.3, h: 0.5, frames: 0..<10)
        var b = Self.track(1, Dictionary(uniqueKeysWithValues: (20..<25).map { ($0, (x: 0.7, h: $0 == 23 ? 0.45 : 0.3)) }))
        b.boxes[21]?.person.minY = .nan
        let sel = Self.selection([a, b], Self.eligibleScores([0, 1]))
        #expect(sel.pickerFrame(for: [0, 1], clipFrameCount: 30)?.missing == [1: 23])
    }

    // MARK: Convenience APIs (pickerFrame(for:in:), track(id:))

    private static func candidateSet(candidateCount: Int, timesCount: Int) -> CandidateSet {
        CandidateSet(
            times: (0..<timesCount).map { Double($0) / 30 },
            candidates: [[PersonDetection]](repeating: [], count: candidateCount), imageAspectRatio: 16.0 / 9.0)
    }

    @Test func pickerFrameInCandidatesUsesCandidatesCount() throws {
        // Tracks only in 0..<10. N = 40 => midpoint 19.5 => frame 9; N = 10 => midpoint 4.5 => frame 4.
        let sel = Self.selection(
            [Self.track(0, x: 0.3, frames: 0..<10), Self.track(1, x: 0.7, frames: 0..<10)], Self.eligibleScores([0, 1]))
        let long = Self.candidateSet(candidateCount: 40, timesCount: 40)
        let short = Self.candidateSet(candidateCount: 10, timesCount: 10)
        let viaLong = try #require(sel.pickerFrame(for: [0, 1], in: long))
        let viaShort = try #require(sel.pickerFrame(for: [0, 1], in: short))
        #expect(viaLong == sel.pickerFrame(for: [0, 1], clipFrameCount: 40))
        #expect(viaShort == sel.pickerFrame(for: [0, 1], clipFrameCount: 10))
        #expect(viaLong.frameIndex == 9)
        #expect(viaShort.frameIndex == 4)
        // The count is `candidates.count`, not `times.count`.
        let mixed = Self.candidateSet(candidateCount: 40, timesCount: 10)
        #expect(sel.pickerFrame(for: [0, 1], in: mixed)?.frameIndex == 9)
    }

    @Test func pickerFrameInCandidatesMatchesOnCrowd() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let p = sel.pickableTracks()
        let via = try #require(sel.pickerFrame(for: p, in: set))
        #expect(via == sel.pickerFrame(for: p, clipFrameCount: set.candidates.count))
        #expect(sel.pickerFrame(for: [], in: set) == nil)
    }

    @Test func trackByIDReturnsTheFirstMatchOrNil() throws {
        let first = Self.track(1, x: 0.7)
        let duplicate = Self.track(1, x: 0.5)
        let zero = Self.track(0, x: 0.3)
        let sel = Self.selection([first, zero, duplicate], Self.eligibleScores([0, 1]))
        #expect(sel.track(id: 1) == first, "first occurrence wins")
        #expect(sel.track(id: 0) == zero)
        #expect(sel.track(id: 99) == nil)
        #expect(SubjectSelection.empty.track(id: 0) == nil)
    }

    // MARK: End-to-end on synthetic crowds (SubjectSelection.select)

    private let frames = 330

    @Test func crowdBriefPasserByIsExcluded() throws {
        var passer = SyntheticCrowd.Person(behavior: .stationary, cx: 0.88, scale: 1.0, confidence: 0.9)
        passer.firstFrame = 100
        passer.lastFrame = 111
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(), passer], frameCount: frames)
        let sel = SubjectSelection.select(from: crowd.candidateSet())
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let sq = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        let pa = try #require(CrowdCheck.trackID(for: 2, in: sel.tracks, crowd: crowd))
        try #require(sel.scores[pa]?.eligible == false && (sel.scores[pa]?.squatMotion ?? 1) < 0.25,
                     "precondition: passer-by ineligible and still")
        #expect(sel.pickableTracks() == [by, sq], "bystander (x 0.12) then squatter (x 0.6)")
    }

    @Test func crowdOvershadowedLifterIsOffered() throws {
        var flicker = SyntheticCrowd.Person.squatter(
            cx: 0.8, depths: [0.5], repDuration: 14.0 / 30, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        flicker.firstFrame = 90
        flicker.lastFrame = 103
        let crowd = SyntheticCrowd(people: [.bystander(), flicker], frameCount: 200)
        let sel = SubjectSelection.select(from: crowd.candidateSet())
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        try #require(sel.scores[li]?.eligible == false && (sel.scores[li]?.squatMotion ?? 0) >= 0.25,
                     "precondition: lifter ineligible but squatting")
        #expect(sel.status == .ambiguous)
        #expect(sel.pickableTracks() == [by, li])
        let frame = try #require(sel.pickerFrame(for: [by, li], clipFrameCount: 200))
        #expect(frame.present == [by, li], "the only frames with both are the lifter's")
        #expect((90...103).contains(frame.frameIndex))
        #expect(frame.missing.isEmpty)
    }

    @Test func crowdTwoPeopleAlwaysVisible() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames)
        let sel = SubjectSelection.select(from: crowd.candidateSet())
        let pickable = sel.pickableTracks()
        #expect(pickable.count == 2)
        let frame = try #require(sel.pickerFrame(for: pickable, clipFrameCount: frames))
        #expect(frame.present == pickable)
        #expect(frame.missing.isEmpty)
    }

    @Test func crowdSecondLifterArrivesAfterTheFirstLeaves() throws {
        var a = SyntheticCrowd.Person.squatter(cx: 0.2)
        a.lastFrame = 150
        var b = SyntheticCrowd.Person.squatter(cx: 0.8)
        b.firstFrame = 200  // gap > maxGapSeconds and far away: never linked or stitched to A
        let crowd = SyntheticCrowd(people: [a, b], frameCount: frames)
        let sel = SubjectSelection.select(from: crowd.candidateSet())
        let ta = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let tb = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        try #require(ta != tb, "precondition: not stitched into one track")
        #expect(sel.pickableTracks() == [ta, tb])
        let frame = try #require(sel.pickerFrame(for: [ta, tb], clipFrameCount: frames))
        #expect(frame.present.count == 1)
        let shown = try #require(frame.present.first)
        let absent = shown == ta ? tb : ta
        #expect(Array(frame.missing.keys) == [absent])
        // Oracle: the absent track's own frame with the tallest person box, earliest on ties.
        let track = try #require(sel.tracks.first { $0.id == absent })
        let best = track.frameIndices.max { f, g in
            let hf = track.boxes[f]!.person.maxY - track.boxes[f]!.person.minY
            let hg = track.boxes[g]!.person.maxY - track.boxes[g]!.person.minY
            return hf != hg ? hf < hg : f > g
        }
        #expect(frame.missing[absent] == best)
    }

    @Test(arguments: [16.0 / 9.0, 9.0 / 16.0])
    func crowdResultIndependentOfCandidateOrder(aspect: Double) throws {
        // Passer-by appears while everyone else is already tracked, so it cannot be linked into another track.
        var passer = SyntheticCrowd.Person(behavior: .stationary, cx: 0.95, scale: 1.0, confidence: 0.9)
        passer.firstFrame = 250
        passer.lastFrame = 260
        var late = SyntheticCrowd.Person.squatter(cx: 0.75, scale: 0.8)
        late.firstFrame = 60
        let people: [SyntheticCrowd.Person] = [.bystander(), .squatter(cx: 0.45), passer, late]
        func run(_ order: SyntheticCrowd.Order) -> ([TrackID], PickerFrame?) {
            let crowd = SyntheticCrowd(people: people, frameCount: frames, aspect: aspect, order: order)
            let sel = SubjectSelection.select(from: crowd.candidateSet())
            let p = sel.pickableTracks()
            return (p, sel.pickerFrame(for: p, clipFrameCount: frames))
        }
        let base = run(.natural)
        #expect(base.0.count == 3, "bystander, squatter, late squatter; not the passer-by (\(base.0))")
        #expect(base.1 != nil)
        for order in [SyntheticCrowd.Order.reversed] + crowdShuffleSeeds.map({ .shuffled(seed: $0) }) {
            let r = run(order)
            #expect(r.0 == base.0, "\(order)")
            #expect(r.1 == base.1, "\(order)")
        }
    }

    // MARK: T4.3 picker frame from the strongest squatter's rep

    /// Track whose hip height follows `hipY(frame)` (knee fixed at 0.35, ankle 0.1), seen in `frames`.
    private static func movingTrack(_ id: TrackID, x: Double, frames: Range<Int> = 0..<200, hipY: (Int) -> Double) -> SubjectTrack {
        var dets: [Int: PersonDetection] = [:]
        var boxes: [Int: TrackBox] = [:]
        for f in frames {
            let hy = hipY(f)
            let d = PersonDetection(joints: [
                .leftHip: Keypoint(x: x, y: hy, confidence: 0.9),
                .rightHip: Keypoint(x: x, y: hy, confidence: 0.9),
                .leftKnee: Keypoint(x: x, y: 0.35, confidence: 0.9),
                .leftAnkle: Keypoint(x: x - 0.01, y: 0.1, confidence: 0.9),
                .nose: Keypoint(x: x + 0.01, y: 0.9, confidence: 0.9),
            ])
            dets[f] = d
            boxes[f] = TrackBox(
                person: SubjectTracking.bounds(Array(d.joints.values))!,
                lowerBody: SubjectTracking.bounds(SubjectTracking.lowerJoints.compactMap { d.joints[$0] }))
        }
        return SubjectTrack(id: id, detections: dets, boxes: boxes)
    }

    /// Standing hip y 0.6; each (start, end, drop) is a triangular dip, lowest at the midpoint.
    private static func dips(_ list: [(start: Int, end: Int, drop: Double)]) -> (Int) -> Double {
        { f in
            for d in list where f >= d.start && f <= d.end {
                let mid = Double(d.start + d.end) / 2
                let u = 1 - abs(Double(f) - mid) / (Double(d.end - d.start) / 2)
                return 0.6 - d.drop * u
            }
            return 0.6
        }
    }

    private static func flat(_ id: TrackID, x: Double, frames: Range<Int> = 0..<200) -> SubjectTrack {
        movingTrack(id, x: x, frames: frames) { _ in 0.6 }
    }

    private static func scores(_ motion: [TrackID: Double]) -> [TrackID: TrackScore] {
        Dictionary(uniqueKeysWithValues: motion.map { ($0.key, score(eligible: true, motion: $0.value)) })
    }

    @Test func frameIsInsideTheStrongestSquattersRepNotAtTheMidpoint() throws {
        // Clip midpoint is 99.5; the dip is 40...80 (lowest at 60).
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.7, hipY: Self.dips([(40, 80, 0.25)]))],
            Self.scores([0: 0.1, 1: 1.0]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect((41...79).contains(frame.frameIndex), "frame \(frame.frameIndex)")
        #expect(frame.present == [0, 1] && frame.missing.isEmpty)
        guard case let .strongestRep(track, window) = frame.basis else {
            Issue.record("basis \(frame.basis)"); return
        }
        #expect(track == 1)
        #expect(window.contains(60) && window.contains(frame.frameIndex))
        #expect(window.lowerBound >= 40 && window.upperBound <= 80)
    }

    @Test func configMinSquatMotionGatesTheRepPreferenceViaCandidates() throws {
        // Strongest squatMotion is 1.0: it passes the default gate (0.25) but not a raised one (1.5).
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.7, hipY: Self.dips([(40, 80, 0.25)]))],
            Self.scores([0: 0.1, 1: 1.0]))
        let set = Self.candidateSet(candidateCount: 200, timesCount: 200)
        var strict = SubjectSelection.Config()
        strict.minSquatMotion = 1.5
        let gated = try #require(sel.pickerFrame(for: [0, 1], in: set, config: strict))
        #expect(gated.basis == .mostPeople)
        #expect(gated.frameIndex == 99, "today's rule: nearest the midpoint, lower index on the tie")
        #expect(gated == sel.pickerFrame(for: [0, 1], clipFrameCount: 200, config: strict))
        let preferred = try #require(sel.pickerFrame(for: [0, 1], in: set))
        if case let .strongestRep(track, _) = preferred.basis { #expect(track == 1) } else { Issue.record("basis \(preferred.basis)") }
        #expect((41...79).contains(preferred.frameIndex), "frame \(preferred.frameIndex)")
    }

    @Test func deepestOfSeveralRepsIsUsed() throws {
        // Rep 1 (20...60, shallow) and rep 2 (120...160, deep, lowest 140); midpoint 99.5 is in neither.
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.7, hipY: Self.dips([(20, 60, 0.1), (120, 160, 0.3)]))],
            Self.scores([0: 0.1, 1: 1.0]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect((121...159).contains(frame.frameIndex), "frame \(frame.frameIndex)")
        if case let .strongestRep(_, window) = frame.basis { #expect(window.contains(140)) } else { Issue.record("basis \(frame.basis)") }
    }

    @Test func topSquatMotionTrackDecidesNotTheLeftmostOrLowestID() throws {
        // Track 0 squats (motion 0.5) at 20...60; track 1 (motion 0.9) at 140...180. Track 1 is the strongest.
        let sel = Self.selection(
            [Self.movingTrack(0, x: 0.2, hipY: Self.dips([(20, 60, 0.3)])),
             Self.movingTrack(1, x: 0.7, hipY: Self.dips([(140, 180, 0.2)]))],
            Self.scores([0: 0.5, 1: 0.9]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect((141...179).contains(frame.frameIndex), "frame \(frame.frameIndex)")
        if case let .strongestRep(track, _) = frame.basis { #expect(track == 1) } else { Issue.record("basis \(frame.basis)") }
    }

    @Test func squatMotionTieGoesToTheLowerID() throws {
        let sel = Self.selection(
            [Self.movingTrack(0, x: 0.2, hipY: Self.dips([(20, 60, 0.3)])),
             Self.movingTrack(1, x: 0.7, hipY: Self.dips([(140, 180, 0.3)]))],
            Self.scores([0: 0.8, 1: 0.8]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect((21...59).contains(frame.frameIndex), "frame \(frame.frameIndex)")
    }

    @Test func mostPeopleStillBeatsTheRepWindow() throws {
        // Three people are together only in 150...199, outside the strongest rep (40...80).
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.5, hipY: Self.dips([(40, 80, 0.25)])),
             Self.flat(2, x: 0.8, frames: 150..<200)],
            Self.scores([0: 0.1, 1: 1.0, 2: 0.2]))
        let frame = try #require(sel.pickerFrame(for: [0, 1, 2], clipFrameCount: 200))
        #expect((150...199).contains(frame.frameIndex))
        #expect(frame.present == [0, 1, 2])
        #expect(frame.basis == .mostPeople, "window does not intersect the max-count frames")
    }

    @Test func windowAppliesWithinTheMaxCountFrames() throws {
        // Three people together from 60 on; the rep 40...80 overlaps that only at 60...80.
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.5, hipY: Self.dips([(40, 80, 0.25)])),
             Self.flat(2, x: 0.8, frames: 60..<200)],
            Self.scores([0: 0.1, 1: 1.0, 2: 0.2]))
        let frame = try #require(sel.pickerFrame(for: [0, 1, 2], clipFrameCount: 200))
        #expect((60...80).contains(frame.frameIndex), "frame \(frame.frameIndex)")
        #expect(frame.present == [0, 1, 2])
        if case .strongestRep = frame.basis {} else { Issue.record("basis \(frame.basis)") }
    }

    @Test func noMovementFallsBackToTodaysRule() throws {
        let sel = Self.selection([Self.flat(0, x: 0.2), Self.flat(1, x: 0.7)], Self.scores([0: 0.1, 1: 0.1]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect(frame.frameIndex == 99, "nearest the midpoint, lower index on the tie")
        #expect(frame.basis == .mostPeople)
    }

    @Test func trackWithoutHipsFallsBackToTodaysRule() throws {
        // The top-squatMotion track has no hip keypoints at all, so there is no window.
        func noHips(_ id: TrackID, x: Double) -> SubjectTrack {
            var t = Self.flat(id, x: x)
            for f in t.detections.keys {
                t.detections[f]?.joints[.leftHip] = nil
                t.detections[f]?.joints[.rightHip] = nil
            }
            return t
        }
        let sel = Self.selection([Self.flat(0, x: 0.2), noHips(1, x: 0.7)], Self.scores([0: 0.1, 1: 1.0]))
        let frame = try #require(sel.pickerFrame(for: [0, 1], clipFrameCount: 200))
        #expect(frame.frameIndex == 99)
        #expect(frame.basis == .mostPeople)
    }

    @Test func d13PickableRuleIsUnchangedByTheRepPreference() throws {
        let sel = Self.selection(
            [Self.flat(0, x: 0.2), Self.movingTrack(1, x: 0.7, hipY: Self.dips([(40, 80, 0.25)])),
             Self.flat(2, x: 0.9)],
            [0: Self.score(eligible: true, motion: 0.1), 1: Self.score(eligible: true, motion: 1.0),
             2: Self.score(eligible: false, motion: 0.05)])
        #expect(sel.pickableTracks() == [0, 1])
    }

    @Test func crowdPickerFrameFallsInTheDeepestRepOfTheLifter() throws {
        // Reps start at 1.0 s (frame 30), 4.1 s (123), 7.2 s (216); the third (216...291) is the deepest.
        // The clip midpoint (164) sits inside the second, shallower rep.
        let lifter = SyntheticCrowd.Person.squatter(depths: [0.3, 0.3, 0.6], hipKneeConfidence: nil)
        let crowd = SyntheticCrowd(people: [.bystander(), lifter], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        let pickable = sel.pickableTracks()
        try #require(pickable.count == 2, "precondition: both pickable")
        let frame = try #require(sel.pickerFrame(for: pickable, in: set))
        #expect((216...291).contains(frame.frameIndex), "frame \(frame.frameIndex)")
        #expect(frame.present == pickable)
        if case let .strongestRep(track, window) = frame.basis {
            #expect(track == li)
            #expect(window.contains(frame.frameIndex))
        } else { Issue.record("basis \(frame.basis)") }
    }

    @Test func debugBasisLines() {
        #expect(DebugWriter.pickerBasisLine(PickerFrame(frameIndex: 5, present: [0, 1], missing: [:]))
                == "picker basis: most people present")
        var pf = PickerFrame(frameIndex: 60, present: [0, 1], missing: [:])
        pf.basis = .strongestRep(track: 1, window: 40...80)
        #expect(DebugWriter.pickerBasisLine(pf) == "picker basis: strongest rep of track 1 (frames 40-80)")
    }
}
