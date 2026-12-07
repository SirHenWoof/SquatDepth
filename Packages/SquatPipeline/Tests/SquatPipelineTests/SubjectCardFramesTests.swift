import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Picker cards (T1): each pickable person gets their own frame.
///  * squatMotion finite and >= config.minSquatMotion (inclusive) AND repWindow non-nil: the rep bottom,
///    basis .deepestRep(window) (same window as repWindow).
///  * else "clearest": tallest finite person box; then higher mean joint confidence (the detection has no
///    single confidence field, only per-joint `Keypoint.confidence`); then nearest Double(N - 1) / 2; then
///    lowest index. NaN or missing box ranks last.
///  * unknown ids, repeats and tracks without detections are dropped; independent of `tracks` order.
@Suite("Subject card frames (picker cards)")
struct SubjectCardFramesTests {

    // MARK: Builders

    struct Spec {
        var sep: Double = 0.2       // hip y minus knee y
        var h: Double = 0.4         // person box height
        var conf: Double = 0.9      // every joint's confidence
        var box: BoxMode = .fromJoints
    }
    enum BoxMode { case fromJoints, missing, nan }

    private static func track(_ id: TrackID, _ frames: [Int: Spec]) -> SubjectTrack {
        var dets: [Int: PersonDetection] = [:]
        var boxes: [Int: TrackBox] = [:]
        for (f, s) in frames {
            let base = 0.1
            let kneeY = base + 0.25 * s.h
            let d = PersonDetection(joints: [
                .leftHip: Keypoint(x: 0.5, y: kneeY + s.sep, confidence: s.conf),
                .rightHip: Keypoint(x: 0.5, y: kneeY + s.sep, confidence: s.conf),
                .leftKnee: Keypoint(x: 0.5, y: kneeY, confidence: s.conf),
                .leftAnkle: Keypoint(x: 0.49, y: base, confidence: s.conf),
                .nose: Keypoint(x: 0.51, y: base + s.h, confidence: s.conf),
            ])
            dets[f] = d
            let person = SubjectTracking.bounds(Array(d.joints.values))!
            switch s.box {
            case .fromJoints:
                boxes[f] = TrackBox(person: person, lowerBody: nil)
            case .missing:
                break
            case .nan:
                boxes[f] = TrackBox(
                    person: NormalizedBox(minX: person.minX, minY: person.minY, maxX: person.maxX, maxY: .nan),
                    lowerBody: nil)
            }
        }
        return SubjectTrack(id: id, detections: dets, boxes: boxes)
    }

    /// A squatter over `0..<n`: separation dips to 0 at `bottom` (triangle, 8 frames each side). Box height
    /// is smallest at the bottom, so the bottom is never also the "clearest" frame.
    private static func squatter(_ id: TrackID, bottom: Int, n: Int = 40) -> SubjectTrack {
        track(id, Dictionary(uniqueKeysWithValues: (0..<n).map { f in
            let dip = max(0, 1 - Double(abs(f - bottom)) / 8)
            return (f, Spec(sep: 0.2 - 0.2 * dip, h: 0.3 + 0.2 * (1 - dip)))
        }))
    }

    /// A track with the same spec in every listed frame, with per-frame overrides.
    private static func flat(_ id: TrackID, frames: Range<Int> = 0..<30, _ over: [Int: Spec] = [:]) -> SubjectTrack {
        track(id, Dictionary(uniqueKeysWithValues: frames.map { ($0, over[$0] ?? Spec()) }))
    }

    private static func score(motion: Double) -> TrackScore {
        TrackScore(frames: 30, validCoverage: 0.5, squatMotion: motion, score: motion, eligible: true)
    }

    private static func selection(_ tracks: [SubjectTrack], motion: [TrackID: Double] = [:]) -> SubjectSelection {
        var scores: [TrackID: TrackScore] = [:]
        for t in tracks { scores[t.id] = score(motion: motion[t.id] ?? 0) }
        return SubjectSelection(tracks: tracks, scores: scores, autoChoice: nil, status: .ambiguous, imageAspectRatio: 16.0 / 9.0)
    }

    // MARK: Squatting tracks

    @Test func squatterGetsRepBottomWithRepWindow() throws {
        let t = Self.squatter(1, bottom: 20)
        let sel = Self.selection([t], motion: [1: 1.0])
        let rep = try #require(SubjectSelection.repWindow(t))
        #expect(abs(rep.bottom - 20) <= 1)  // median-of-5 smoothing may shift the triangle's tip by a frame
        let cards = sel.cardFrames(for: [1], clipFrameCount: 40)
        #expect(cards[1] == CardFrame(frameIndex: rep.bottom, basis: .deepestRep(window: rep.window)))
    }

    @Test func motionExactlyAtGateCountsAsSquatting() throws {
        let cfg = SubjectSelection.Config()
        let t = Self.squatter(1, bottom: 20)
        let sel = Self.selection([t], motion: [1: cfg.minSquatMotion])
        let card = try #require(sel.cardFrames(for: [1], clipFrameCount: 40, config: cfg)[1])
        #expect(card.frameIndex == SubjectSelection.repWindow(t)?.bottom)
        guard case .deepestRep = card.basis else { Issue.record("expected deepestRep, got \(card.basis)"); return }
    }

    @Test func motionJustBelowGateFallsToClearestEvenWithRepWindow() throws {
        let cfg = SubjectSelection.Config()
        let t = Self.squatter(1, bottom: 20)
        #expect(SubjectSelection.repWindow(t) != nil)
        let sel = Self.selection([t], motion: [1: cfg.minSquatMotion.nextDown])
        let card = try #require(sel.cardFrames(for: [1], clipFrameCount: 40, config: cfg)[1])
        #expect(card.basis == .clearest)
        // Max height (dip == 0) holds for frames 0...12 and 28...39; midpoint 19.5 is nearest to 12 (7.5 vs 8.5).
        #expect(card.frameIndex == 12)
    }

    @Test func nonFiniteMotionIsNotSquatting() throws {
        let t = Self.squatter(1, bottom: 20)
        let sel = Self.selection([t], motion: [1: .nan])
        let card = try #require(sel.cardFrames(for: [1], clipFrameCount: 40)[1])
        #expect(card.basis == .clearest)
    }

    @Test func squatterWithFewerThanFiveSamplesFallsToClearest() throws {
        let t = Self.flat(1, frames: 0..<4, [0: Spec(h: 0.3), 1: Spec(h: 0.5), 2: Spec(h: 0.4), 3: Spec(h: 0.4)])
        #expect(SubjectSelection.repWindow(t) == nil)
        let sel = Self.selection([t], motion: [1: 1.0])
        let card = try #require(sel.cardFrames(for: [1], clipFrameCount: 4)[1])
        #expect(card == CardFrame(frameIndex: 1, basis: .clearest))
    }

    @Test func twoSquattersGetDifferentFramesAtEachOwnBottom() throws {
        let a = Self.squatter(1, bottom: 10)
        let b = Self.squatter(2, bottom: 30)
        let sel = Self.selection([a, b], motion: [1: 2.0, 2: 1.0])
        let cards = sel.cardFrames(for: [1, 2], clipFrameCount: 40)
        #expect(cards[1]?.frameIndex == SubjectSelection.repWindow(a)?.bottom)
        #expect(cards[2]?.frameIndex == SubjectSelection.repWindow(b)?.bottom)
        #expect(abs((cards[1]?.frameIndex ?? 0) - 10) <= 1)
        #expect(abs((cards[2]?.frameIndex ?? 0) - 30) <= 1)
        #expect(cards[1]?.frameIndex != cards[2]?.frameIndex)
        #expect(cards[1]?.basis == .deepestRep(window: try #require(SubjectSelection.repWindow(a)).window))
        #expect(cards[2]?.basis == .deepestRep(window: try #require(SubjectSelection.repWindow(b)).window))
    }

    // MARK: Clearest

    @Test func clearestPicksTallestBox() throws {
        let t = Self.flat(1, [7: Spec(h: 0.6), 3: Spec(h: 0.5)])
        let sel = Self.selection([t])
        #expect(sel.cardFrames(for: [1], clipFrameCount: 30)[1] == CardFrame(frameIndex: 7, basis: .clearest))
    }

    @Test func heightTieGoesToNearestMidpointThenLowerIndex() throws {
        // N = 30, midpoint 14.5. Frames 10 and 20 tie on height; 10 is 4.5 away, 20 is 5.5 away.
        let near = Self.flat(1, [10: Spec(h: 0.6), 20: Spec(h: 0.6)])
        // Frames 13 and 16 are both 1.5 from 14.5: lower index wins.
        let equal = Self.flat(2, [16: Spec(h: 0.6), 13: Spec(h: 0.6)])
        let sel = Self.selection([near, equal])
        let cards = sel.cardFrames(for: [1, 2], clipFrameCount: 30)
        #expect(cards[1]?.frameIndex == 10)
        #expect(cards[2]?.frameIndex == 13)
    }

    @Test func midpointUsesClipFrameCount() throws {
        // Frames 10 and 20 tie. N = 30: midpoint 14.5 -> 10. N = 50: midpoint 24.5 -> 20.
        let t = Self.flat(1, [10: Spec(h: 0.6), 20: Spec(h: 0.6)])
        let sel = Self.selection([t])
        #expect(sel.cardFrames(for: [1], clipFrameCount: 30)[1]?.frameIndex == 10)
        #expect(sel.cardFrames(for: [1], clipFrameCount: 50)[1]?.frameIndex == 20)
    }

    @Test func nanAndMissingBoxesRankLast() throws {
        let t = Self.flat(1, [0: Spec(h: 0.9, box: .nan), 1: Spec(h: 0.9, box: .missing), 5: Spec(h: 0.41)])
        let sel = Self.selection([t])
        #expect(sel.cardFrames(for: [1], clipFrameCount: 30)[1]?.frameIndex == 5)
    }

    @Test func allBoxesNonFiniteStillReturnsAFrameAtLowestIndexTieBreak() throws {
        // Every height counts as 0 and confidence is equal; frames 1 and 3 are equally far from midpoint 2: lowest index 1.
        let t = Self.track(1, [1: Spec(box: .nan), 3: Spec(box: .missing)])
        let sel = Self.selection([t])
        let card = try #require(sel.cardFrames(for: [1], clipFrameCount: 5)[1])
        #expect(card == CardFrame(frameIndex: 1, basis: .clearest))
    }

    @Test func heightTieGoesToHigherConfidenceBeforeMidpoint() throws {
        // Equal heights. Frame 14 is nearest the midpoint (14.5) but frame 2 has the higher confidence.
        let t = Self.track(1, [14: Spec(conf: 0.5), 2: Spec(conf: 0.95)])
        let sel = Self.selection([t])
        #expect(sel.cardFrames(for: [1], clipFrameCount: 30)[1]?.frameIndex == 2)
    }

    // MARK: API shape

    @Test func inCandidatesFormEqualsClipFrameCountForm() throws {
        let t = Self.flat(1, [10: Spec(h: 0.6), 20: Spec(h: 0.6)])
        let sel = Self.selection([t])
        let set = CandidateSet(
            times: (0..<50).map { Double($0) / 30 }, candidates: Array(repeating: [], count: 50), imageAspectRatio: 16.0 / 9.0)
        let viaSet = sel.cardFrames(for: [1], in: set)
        #expect(!viaSet.isEmpty)
        #expect(viaSet == sel.cardFrames(for: [1], clipFrameCount: 50))
        #expect(viaSet[1]?.frameIndex == 20)
    }

    @Test func emptyPickableGivesEmptyResult() {
        let sel = Self.selection([Self.flat(1)])
        #expect(sel.cardFrames(for: [], clipFrameCount: 30).isEmpty)
    }

    @Test func unknownIdsRepeatsAndEmptyTracksAreDropped() throws {
        let empty = SubjectTrack(id: 3, detections: [:], boxes: [:])
        let sel = Self.selection([Self.flat(1, [4: Spec(h: 0.6)]), empty])
        let cards = sel.cardFrames(for: [1, 99, 1, 3], clipFrameCount: 30)
        #expect(Set(cards.keys) == [1])
        #expect(cards[1]?.frameIndex == 4)
    }

    @Test func trackOrderDoesNotChangeTheResult() throws {
        let tracks = [
            Self.squatter(1, bottom: 10), Self.squatter(2, bottom: 30),
            Self.flat(3, [5: Spec(h: 0.6)]), Self.flat(4, [8: Spec(h: 0.55), 9: Spec(h: 0.55)]),
        ]
        let motion: [TrackID: Double] = [1: 2.0, 2: 1.0]
        let base = Self.selection(tracks, motion: motion).cardFrames(for: [1, 2, 3, 4], clipFrameCount: 40)
        #expect(base.count == 4)
        var rng = CrowdRNG(seed: 7)
        for _ in 0..<8 {
            let shuffled = tracks.shuffled(using: &rng)
            #expect(Self.selection(shuffled, motion: motion).cardFrames(for: [1, 2, 3, 4], clipFrameCount: 40) == base)
        }
    }
}
