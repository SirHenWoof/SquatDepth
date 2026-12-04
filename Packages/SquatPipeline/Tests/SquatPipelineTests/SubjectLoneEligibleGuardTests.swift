import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Guard on the "lone eligible track is chosen regardless of motion" rule, plus the transparency flag.
///
/// CONTRACT
///  * Exactly one eligible track AND some ineligible track T with
///      T.squatMotion >= config.minSquatMotion  AND  T.squatMotion >= config.dominanceRatio * lone.squatMotion
///    (both comparisons inclusive) => status `.ambiguous`, `autoChoice == nil`, automatic poseFrames all empty.
///    `.track(id)` / `.point` overrides still resolve.
///  * Otherwise a lone eligible track stays `.chosen` (single non-squatting person, tiny noisy ineligible
///    track, ineligible competitor below either threshold).
///  * `SubjectSelection.loneEligibleOfMany` (computed from status/scores/tracks, so hand-built selections work):
///    true iff status == .chosen && exactly one eligible track && tracks.count > 1.
///  * DebugWriter.selectionSummary adds the line `selection note: only 1 of N tracks eligible` (N = tracks.count)
///    directly after the `selection:` line iff loneEligibleOfMany. The `selection:` line itself is unchanged.
@Suite("Lone-eligible guard")
struct SubjectLoneEligibleGuardTests {
    private let frames = 330

    /// Ineligible (12-14 frames) but clearly squatting person.
    private func flicker(cx: Double = 0.8, depth: Double = 0.5, length: Int = 12) -> SyntheticCrowd.Person {
        var f = SyntheticCrowd.Person.squatter(
            cx: cx, depths: [depth], repDuration: Double(length) / 30, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        f.firstFrame = 90
        f.lastFrame = 90 + length - 1
        return f
    }

    private func select(_ crowd: SyntheticCrowd, _ config: SubjectSelection.Config = .init()) -> (SubjectSelection, CandidateSet) {
        let set = crowd.candidateSet()
        return (SubjectSelection.select(from: set, config: config), set)
    }

    private func expectAllEmpty(_ out: [PoseFrame], count: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(out.count == count, sourceLocation: sourceLocation)
        #expect(out.allSatisfy { $0.keypoints.isEmpty }, "must never guess", sourceLocation: sourceLocation)
    }

    /// Scene: lone eligible long squatter (motion ~1.08) + ineligible flicker. Returns (lone, flicker) track ids/motions.
    private func scene(loneDepth: Double = 0.1, flickerDepth: Double, length: Int = 14, config: SubjectSelection.Config = .init())
        -> (sel: SubjectSelection, set: CandidateSet, loneMotion: Double, flickerMotion: Double, flickerID: TrackID)? {
        let crowd = SyntheticCrowd(
            people: [.squatter(cx: 0.4, depths: [loneDepth, loneDepth, loneDepth]), flicker(depth: flickerDepth, length: length)],
            frameCount: frames)
        let (sel, set) = select(crowd, config)
        guard let l = CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd),
              let f = CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd),
              let ls = sel.scores[l], let fs = sel.scores[f], ls.eligible, !fs.eligible else { return nil }
        return (sel, set, ls.squatMotion, fs.squatMotion, f)
    }

    // MARK: scenario: static bystander + briefly seen lifter

    @Test(arguments: [12, 13, 14])
    func briefLifterWithStaticBystanderIsAmbiguous(length: Int) throws {
        let crowd = SyntheticCrowd(people: [.bystander(), flicker(length: length)], frameCount: 200)
        let (sel, set) = select(crowd)
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        #expect(sel.scores[by]?.eligible == true)
        #expect(sel.scores[li]?.eligible == false)
        #expect(sel.status == .ambiguous)
        #expect(sel.autoChoice == nil)
        #expect(sel.loneEligibleOfMany == false)
        expectAllEmpty(sel.poseFrames(for: .automatic, in: set), count: 200)
    }

    @Test func lifterWithLowValidCoverageUnderOneSecondIsAmbiguous() throws {
        // 40 frames visible (>= 15) but hips/knees valid in far fewer than 30 frames: ineligible by valid seconds.
        var lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.5], repDuration: 1.2, holdBefore: 3.0, rest: 0, hipKneeConfidence: 0.0...0.5)
        lifter.firstFrame = 90
        lifter.lastFrame = 129
        let crowd = SyntheticCrowd(people: [.bystander(), lifter], frameCount: 200)
        let (sel, set) = select(crowd)
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        let sc = try #require(sel.scores[li])
        try #require(sc.eligible == false, "precondition: lifter ineligible (valid coverage \(sc.validCoverage))")
        try #require(sc.squatMotion >= 0.25, "precondition: lifter squat motion measurable (\(sc.squatMotion))")
        #expect(sel.status == .ambiguous)
        #expect(sel.autoChoice == nil)
        expectAllEmpty(sel.poseFrames(for: .automatic, in: set), count: 200)
    }

    @Test func sameSceneWithLifterSeenLongEnoughChoosesLifter() throws {
        var lifter = SyntheticCrowd.Person.squatter(cx: 0.6, depths: [0.4])
        lifter.firstFrame = 30
        lifter.lastFrame = 330
        let crowd = SyntheticCrowd(people: [.bystander(), lifter], frameCount: frames)
        let (sel, set) = select(crowd)
        #expect(sel.status == .chosen)
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        #expect(sel.autoChoice == li)
        #expect(sel.poseFrames(for: .automatic, in: set) == crowd.expectedPoseFrames(person: 1))
        #expect(sel.loneEligibleOfMany == false, "two eligible tracks")
    }

    @Test func overridesStillWorkWhenGuardMakesItAmbiguous() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), flicker()], frameCount: 200)
        let (sel, set) = select(crowd)
        try #require(sel.status == .ambiguous)
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        #expect(sel.resolve(.track(li)) == li)
        #expect(sel.poseFrames(for: .track(li), in: set) == crowd.expectedPoseFrames(person: 1))
        #expect(sel.resolve(.track(by)) == by)
        let track = try #require(sel.tracks.first { $0.id == li })
        let a = try #require(track.detections[95].flatMap { SubjectTracking.anchor(of: $0.joints) })
        #expect(sel.resolve(.point(x: a.x, y: a.y, frameIndex: 95)) == li)
        #expect(sel.poseFrames(for: .point(x: a.x, y: a.y, frameIndex: 95), in: set) == crowd.expectedPoseFrames(person: 1))
    }

    // MARK: no regression

    @Test func singlePersonWhoNeverSquatsIsStillChosen() throws {
        let crowd = SyntheticCrowd(people: [.bystander(cx: 0.5)], frameCount: 200)
        let (sel, set) = select(crowd)
        #expect(sel.status == .chosen)
        #expect(sel.autoChoice != nil)
        #expect(sel.poseFrames(for: .automatic, in: set) == crowd.expectedPoseFrames(person: 0))
        #expect(sel.loneEligibleOfMany == false, "single-track scene")
    }

    @Test func loneBystanderPlusTinyNoisyIneligibleTrackIsStillChosen() throws {
        var tiny = SyntheticCrowd.Person(behavior: .stationary, cx: 0.8, scale: 0.9, confidence: 0.5)
        tiny.firstFrame = 90
        tiny.lastFrame = 101
        let crowd = SyntheticCrowd(people: [.bystander(), tiny], frameCount: 200, noiseSigma: 0.003)
        let (sel, set) = select(crowd)
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: crowd))
        let ti = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        #expect(sel.scores[ti]?.eligible == false)
        #expect((sel.scores[ti]?.squatMotion ?? 1) < 0.25, "precondition: noisy track motion \(sel.scores[ti]?.squatMotion ?? -1)")
        #expect(sel.status == .chosen)
        #expect(sel.autoChoice == by)
        #expect(sel.poseFrames(for: .automatic, in: set).contains { !$0.keypoints.isEmpty })
        #expect(sel.loneEligibleOfMany == true)
    }

    @Test func ineligibleCompetitorWithHighButNotDominantMotionKeepsLoneChosen() throws {
        // lone ~1.08 vs flicker ~1.40: high (>= 0.25) but ratio ~1.29 < 1.5.
        let s = try #require(scene(loneDepth: 0.1, flickerDepth: 0.5, length: 14))
        #expect(s.flickerMotion >= 0.25 && s.flickerMotion < 1.5 * s.loneMotion, "precondition \(s.flickerMotion) vs \(s.loneMotion)")
        #expect(s.sel.status == .chosen)
        #expect(s.sel.autoChoice != nil && s.sel.autoChoice != s.flickerID)
        #expect(s.sel.loneEligibleOfMany == true)
    }

    @Test func ineligibleCompetitorWellAboveDominanceAmbiguous() throws {
        // lone ~1.08 vs flicker ~1.71: ratio ~1.58 >= 1.5.
        let s = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14))
        #expect(s.flickerMotion >= 1.5 * s.loneMotion, "precondition \(s.flickerMotion) vs \(s.loneMotion)")
        #expect(s.sel.status == .ambiguous)
        #expect(s.sel.autoChoice == nil)
        expectAllEmpty(s.sel.poseFrames(for: .automatic, in: s.set), count: frames)
        #expect(s.sel.resolve(.track(s.flickerID)) == s.flickerID)
    }

    // MARK: exact boundaries

    /// Smallest ratio r (to the ulp) with r * lone >= flicker, i.e. the inclusive threshold.
    private func exactRatio(lone: Double, flicker: Double) -> Double {
        var r = flicker / lone
        while r * lone < flicker { r = r.nextUp }
        while r.nextDown * lone >= flicker { r = r.nextDown }
        return r
    }

    @Test func dominanceRatioBoundaryIsInclusive() throws {
        let base = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14))
        let r = exactRatio(lone: base.loneMotion, flicker: base.flickerMotion)
        var at = SubjectSelection.Config(); at.dominanceRatio = r
        var above = at; above.dominanceRatio = r.nextUp
        let a = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14, config: at))
        let b = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14, config: above))
        #expect(a.flickerMotion >= at.dominanceRatio * a.loneMotion)
        #expect(a.sel.status == .ambiguous, "flicker exactly at ratio => ambiguous")
        #expect(b.sel.status == .chosen, "flicker just below ratio => lone chosen")
        #expect(b.sel.autoChoice != nil)
    }

    @Test func minSquatMotionBoundaryIsInclusive() throws {
        let base = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14))
        // Make the ratio test trivially pass (lone motion x tiny ratio) so only the 0.25 floor decides.
        var at = SubjectSelection.Config(); at.dominanceRatio = 0.1; at.minSquatMotion = base.flickerMotion
        var above = at; above.minSquatMotion = base.flickerMotion.nextUp
        let a = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14, config: at))
        let b = try #require(scene(loneDepth: 0.1, flickerDepth: 0.8, length: 14, config: above))
        #expect(a.sel.status == .ambiguous, "flicker motion exactly == minSquatMotion => ambiguous")
        #expect(b.sel.status == .chosen, "flicker motion just below minSquatMotion => lone chosen")
    }

    // MARK: two eligible tracks unchanged

    @Test func twoEligibleTracksBehaviourUnchanged() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(), flicker()], frameCount: frames)
        let (sel, _) = select(crowd)
        #expect(sel.status == .chosen)
        #expect(sel.autoChoice == CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: crowd))
        #expect(sel.loneEligibleOfMany == false)
        let two = SyntheticCrowd(people: [.bystander(), .bystander(cx: 0.5)], frameCount: 200)
        let (amb, _) = select(two)
        #expect(amb.status == .ambiguous)
        #expect(amb.loneEligibleOfMany == false)
    }

    // MARK: loneEligibleOfMany

    @Test func loneEligibleOfManyIsFalseWhenNothingEligibleOrEmpty() {
        #expect(SubjectSelection.empty.loneEligibleOfMany == false)
        let crowd = SyntheticCrowd(people: [flicker(cx: 0.3), flicker(cx: 0.7)], frameCount: 200)
        let (sel, _) = select(crowd)
        #expect(sel.status == .none)
        #expect(sel.loneEligibleOfMany == false)
    }

    @Test func loneEligibleOfManyOnHandBuiltSelections() {
        func det() -> [Int: PersonDetection] { [0: PersonDetection(joints: [:])] }
        func sel(_ eligible: [Bool], status: SubjectSelection.Status) -> SubjectSelection {
            var tracks: [SubjectTrack] = [], scores: [TrackID: TrackScore] = [:]
            for (i, e) in eligible.enumerated() {
                tracks.append(SubjectTrack(id: i, detections: det(), boxes: [:]))
                scores[i] = TrackScore(frames: 20, validCoverage: 0.5, squatMotion: 0, score: 0, eligible: e)
            }
            return SubjectSelection(tracks: tracks, scores: scores, autoChoice: status == .chosen ? 0 : nil, status: status, imageAspectRatio: 1.5)
        }
        #expect(sel([true, false, false], status: .chosen).loneEligibleOfMany == true)
        #expect(sel([false, true], status: .chosen).loneEligibleOfMany == true)
        #expect(sel([true], status: .chosen).loneEligibleOfMany == false)
        #expect(sel([true, true], status: .chosen).loneEligibleOfMany == false)
        #expect(sel([true, false], status: .ambiguous).loneEligibleOfMany == false)
        #expect(sel([false, false], status: .none).loneEligibleOfMany == false)
    }

    // MARK: summary.txt

    @Test func selectionSummaryNoteLine() {
        func sel(_ eligible: [Bool], status: SubjectSelection.Status) -> SubjectSelection {
            var tracks: [SubjectTrack] = [], scores: [TrackID: TrackScore] = [:]
            for (i, e) in eligible.enumerated() {
                tracks.append(SubjectTrack(id: i, detections: [0: PersonDetection(joints: [:])], boxes: [:]))
                scores[i] = TrackScore(frames: 20, validCoverage: 0.5, squatMotion: 0, score: 0, eligible: e)
            }
            return SubjectSelection(tracks: tracks, scores: scores, autoChoice: status == .chosen ? 0 : nil, status: status, imageAspectRatio: 1.5)
        }
        let lone = DebugWriter.selectionSummary(sel([true, false, false], status: .chosen)).split(separator: "\n").map(String.init)
        #expect(lone.first == "selection: chosen (track 0 of 3 tracks)", "existing line unchanged")
        #expect(lone.dropFirst().first == "selection note: only 1 of 3 tracks eligible")
        #expect(lone.filter { $0.hasPrefix("selection note:") }.count == 1)

        for other in [sel([true], status: .chosen), sel([true, true], status: .chosen),
                      sel([true, false], status: .ambiguous), sel([false, false], status: .none)] {
            #expect(!DebugWriter.selectionSummary(other).contains("selection note"))
        }
        #expect(!DebugWriter.selectionSummary(.empty).contains("selection note"))
    }
}
