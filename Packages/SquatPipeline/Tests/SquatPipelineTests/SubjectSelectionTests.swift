import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Task 3: stage-2 selection (`SubjectSelection.select`) and stage-3 resolution to PoseFrames.
/// FAILING FIRST: the stub selects nothing and emits no frames.
@Suite("Subject selection (scoring)")
struct SubjectSelectionTests {
    private static let aspects: [Double] = [16.0 / 9.0, 9.0 / 16.0]
    private static let orders: [SyntheticCrowd.Order] = [.natural, .reversed, .shuffled(seed: 1), .shuffled(seed: 2)]
    private let frames = 330  // 11 s at 30 fps: 3 reps of 2.5 s starting at 1 s

    private func run(_ crowd: SyntheticCrowd, _ choice: SubjectChoice = .automatic) -> (SubjectSelection, [PoseFrame], CandidateSet) {
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        return (sel, sel.poseFrames(for: choice, in: set), set)
    }

    private func trackID(_ crowd: SyntheticCrowd, _ sel: SubjectSelection, person: Int) -> TrackID? {
        CrowdCheck.trackID(for: person, in: sel.tracks, crowd: crowd)
    }

    /// The emitted frames are exactly `person`'s truth (empty keypoints where the person is absent).
    private func expectOutput(
        _ out: [PoseFrame], is person: Int, in crowd: SyntheticCrowd, _ note: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let expected = crowd.expectedPoseFrames(person: person)
        #expect(out.count == expected.count, "frame count \(note)", sourceLocation: sourceLocation)
        #expect(out == expected, "output is not person \(person)'s frames \(note)", sourceLocation: sourceLocation)
    }

    private func expectEmptyOutput(
        _ out: [PoseFrame], count: Int, _ note: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(out.count == count, "must still emit one PoseFrame per input frame \(note)", sourceLocation: sourceLocation)
        #expect(out.allSatisfy { $0.keypoints.isEmpty }, "must never guess a subject \(note)", sourceLocation: sourceLocation)
    }

    // MARK: lifter vs confident bystander

    @Test(arguments: aspects)
    func lowConfidenceSquatterBeatsConfidentStaticBystander(aspect: Double) throws {
        for order in Self.orders {
            for swapped in [false, true] {
                let people: [SyntheticCrowd.Person] = swapped ? [.squatter(), .bystander()] : [.bystander(), .squatter()]
                let crowd = SyntheticCrowd(people: people, frameCount: frames, aspect: aspect, order: order)
                let squatter = swapped ? 0 : 1
                let (sel, out, _) = run(crowd)
                let note = "(aspect \(aspect), \(order), swapped \(swapped))"
                #expect(sel.status == .chosen, "\(note)")
                #expect(sel.tracks.count >= 2, "\(note)")
                let id = try #require(trackID(crowd, sel, person: squatter), "\(note)")
                #expect(sel.autoChoice == id, "\(note)")
                expectOutput(out, is: squatter, in: crowd, note)
            }
        }
    }

    @Test func squatterSeenOnlyAsSecondObservationWhileBystanderAloneAtPointEightSeconds() throws {
        var squatter = SyntheticCrowd.Person.squatter()
        squatter.dropouts = [15...34]  // covers t = 0.8 s (frame 24): only the bystander is detected there
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: frames)  // bystander listed first
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .chosen)
        let id = try #require(trackID(crowd, sel, person: 1))
        #expect(sel.autoChoice == id)
        expectOutput(out, is: 1, in: crowd)
        #expect(out.count > 24 && out[24].keypoints.isEmpty, "gap frame must be empty, not the bystander")
    }

    @Test(arguments: aspects)
    func bendingBystanderPlusSquatterPicksSquatter(aspect: Double) throws {
        for order in Self.orders {
            let crowd = SyntheticCrowd(people: [.bendingBystander(), .squatter()], frameCount: frames, aspect: aspect, order: order)
            let (sel, out, _) = run(crowd)
            #expect(sel.status == .chosen, "(\(aspect), \(order))")
            expectOutput(out, is: 1, in: crowd, "(\(aspect), \(order))")
        }
    }

    @Test func bendingBystanderPlusStaticLifterIsAmbiguousAndEmitsNothing() {
        // DOCUMENTED BEHAVIOUR: two tracks, neither squats (a hinge keeps hip-knee separation ~constant):
        // never guess. The lifter never squatted, so there is nothing to find anyway.
        var lifter = SyntheticCrowd.Person.bystander(cx: 0.6, scale: 0.9, confidence: 0.6)
        lifter.hipKneeConfidenceRange = 0.2...0.8
        let crowd = SyntheticCrowd(people: [.bendingBystander(), lifter], frameCount: frames)
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .ambiguous || sel.status == .none)
        #expect(sel.autoChoice == nil)
        expectEmptyOutput(out, count: frames)
    }

    @Test func walkerLosesToSquatter() throws {
        for order in Self.orders {
            var walker = SyntheticCrowd.Person.walker(cx: 0.05, speed: 0.05, scale: 1.0)
            walker.floorY = 0.02
            let crowd = SyntheticCrowd(people: [walker, .squatter(cx: 0.75)], frameCount: frames, order: order)
            let (sel, out, _) = run(crowd)
            #expect(sel.status == .chosen, "\(order)")
            expectOutput(out, is: 1, in: crowd, "\(order)")
        }
    }

    @Test func walkerPlusNonSquattingLifterIsAmbiguousAndEmitsNothing() {
        var walker = SyntheticCrowd.Person.walker(cx: 0.05, speed: 0.05, scale: 1.0)
        walker.floorY = 0.02
        let lifter = SyntheticCrowd.Person.bystander(cx: 0.75, scale: 0.9, confidence: 0.6)
        let crowd = SyntheticCrowd(people: [walker, lifter], frameCount: frames)
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .ambiguous || sel.status == .none)
        expectEmptyOutput(out, count: frames)
    }

    @Test func lifterWithUnrackAndWalkoutPlusThreeRepsBeatsBystander() throws {
        var lifter = SyntheticCrowd.Person.squatter(cx: 0.55, holdBefore: 2.5)
        lifter.walkout = (start: 0.3, duration: 1.2, dx: 0.06)
        for aspect in Self.aspects {
            let crowd = SyntheticCrowd(people: [.bystander(), lifter], frameCount: 400, aspect: aspect, order: .shuffled(seed: 4))
            let (sel, out, _) = run(crowd)
            #expect(sel.status == .chosen, "aspect \(aspect)")
            expectOutput(out, is: 1, in: crowd, "aspect \(aspect)")
        }
    }

    @Test func noisyKeypointsDoNotChangeTheChoice() {
        let crowd = SyntheticCrowd(
            people: [.bystander(), .squatter()], frameCount: frames, order: .shuffled(seed: 5), noiseSigma: 0.004, seed: 11)
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .chosen)
        expectOutput(out, is: 1, in: crowd)
    }

    // MARK: single person / ties / short tracks

    @Test(arguments: aspects)
    func singlePersonWhoNeverSquatsIsStillChosen(aspect: Double) throws {
        let crowd = SyntheticCrowd(people: [.bystander(cx: 0.5)], frameCount: 200, aspect: aspect)
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .chosen)
        #expect(sel.tracks.count == 1)
        #expect(sel.autoChoice == sel.tracks.first?.id)
        expectOutput(out, is: 0, in: crowd)
    }

    @Test func singleSquatterAndSingleWalkerAreChosen() {
        for person in [SyntheticCrowd.Person.squatter(), .walker(cx: 0.2, speed: 0.04)] {
            let crowd = SyntheticCrowd(people: [person], frameCount: frames)
            let (sel, out, _) = run(crowd)
            #expect(sel.status == .chosen)
            expectOutput(out, is: 0, in: crowd)
        }
    }

    @Test func twoEquallyGoodSquattersAreAmbiguousAndDeterministic() {
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, scale: 0.9, hipKneeConfidence: nil)
        let crowd = SyntheticCrowd(people: [a, b], frameCount: frames)
        let (first, out, set) = run(crowd)
        #expect(first.status == .ambiguous, "no winner by 1.5x: must not guess")
        #expect(first.autoChoice == nil)
        expectEmptyOutput(out, count: frames)
        #expect(SubjectSelection.select(from: set) == first, "repeat run must be identical")
        for seed in crowdShuffleSeeds.prefix(5) {
            var c = crowd
            c.order = .shuffled(seed: seed)
            let (s, o, _) = run(c)
            #expect(s.status == .ambiguous)
            #expect(o == out)
        }
    }

    @Test func selectionIsIndependentOfObservationOrder() {
        let crowd = SyntheticCrowd(people: [.bystander(), .bendingBystander(cx: 0.3), .squatter()], frameCount: frames)
        let (_, reference, _) = run(crowd)
        expectOutput(reference, is: 2, in: crowd)
        for seed in crowdShuffleSeeds.prefix(6) {
            var c = crowd
            c.order = .shuffled(seed: seed)
            #expect(run(c).1 == reference, "seed \(seed)")
        }
    }

    @Test func shortFlickeringTrackCannotWin() throws {
        // 12 frames of a violent 0.4 s "squat": huge motion, but below the 15-frame / 1 s eligibility floor.
        var flicker = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.5], repDuration: 0.4, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        flicker.firstFrame = 90
        flicker.lastFrame = 101
        let crowd = SyntheticCrowd(people: [.bystander(), flicker], frameCount: 200)
        let (sel, out, _) = run(crowd)
        #expect(sel.tracks.count >= 2)
        #expect(out.count == 200)
        if let id = trackID(crowd, sel, person: 1) {
            #expect(sel.scores[id]?.eligible == false)
        }
        #expect(sel.autoChoice == nil || sel.autoChoice == trackID(crowd, sel, person: 0))
        for f in 90...101 where out.indices.contains(f) { #expect(out[f].keypoints.isEmpty || out[f].keypoints == crowd.truth(person: 0, frame: f)) }
        if sel.status == .chosen { expectOutput(out, is: 0, in: crowd) }
    }

    @Test func flickerNeverBeatsARealSquatter() {
        var flicker = SyntheticCrowd.Person.squatter(
            cx: 0.4, depths: [0.5], repDuration: 0.4, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        flicker.firstFrame = 90
        flicker.lastFrame = 101
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(cx: 0.75), flicker], frameCount: frames)
        let (sel, out, _) = run(crowd)
        #expect(sel.status == .chosen)
        expectOutput(out, is: 1, in: crowd)
    }

    // MARK: scores

    @Test func scoresExposeSquatMotionAndRankSquatterFirst() throws {
        var walker = SyntheticCrowd.Person.walker(cx: 0.3, speed: 0.04, scale: 0.8)
        walker.floorY = 0.1
        let crowd = SyntheticCrowd(
            people: [.bystander(), .bendingBystander(cx: 0.05, scale: 0.9), .squatter(), walker], frameCount: frames)
        let (sel, _, _) = run(crowd)
        let cfg = SubjectSelection.Config()
        #expect(Set(sel.scores.keys) == Set(sel.tracks.map(\.id)))
        let sq = try #require(trackID(crowd, sel, person: 2).flatMap { sel.scores[$0] })
        #expect(sq.eligible)
        #expect(sq.squatMotion >= cfg.minSquatMotion)
        for other in [0, 1, 3] {
            let s = try #require(trackID(crowd, sel, person: other).flatMap { sel.scores[$0] }, "person \(other)")
            #expect(s.squatMotion < cfg.minSquatMotion, "person \(other) must not look like a squatter")
            #expect(sq.squatMotion >= cfg.dominanceRatio * s.squatMotion || s.squatMotion == 0)
            #expect(sq.score > s.score)
        }
        #expect(sq.validCoverage > 0.5 && sq.validCoverage <= 1)
    }

    // MARK: overrides

    private func anchor(_ crowd: SyntheticCrowd, person: Int, frame: Int) -> (x: Double, y: Double)? {
        guard let kp = crowd.truth(person: person, frame: frame) else { return nil }
        let hips = [kp[.leftHip], kp[.rightHip]].compactMap { $0 }
        guard !hips.isEmpty else { return nil }
        return (hips.map(\.x).reduce(0, +) / Double(hips.count), hips.map(\.y).reduce(0, +) / Double(hips.count))
    }

    @Test func explicitTrackChoiceOverridesAutomatic() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames, order: .shuffled(seed: 3))
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let bystander = try #require(trackID(crowd, sel, person: 0))
        let squatter = try #require(trackID(crowd, sel, person: 1))
        #expect(sel.autoChoice == squatter)
        #expect(sel.resolve(.automatic) == squatter)
        #expect(sel.resolve(.track(bystander)) == bystander)
        expectOutput(sel.poseFrames(for: .track(bystander), in: set), is: 0, in: crowd)
        expectOutput(sel.poseFrames(for: .track(squatter), in: set), is: 1, in: crowd)
        #expect(sel.autoChoice == squatter, "choosing must not mutate the selection")
    }

    @Test func unknownTrackIDGivesDefinedEmptyResult() {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        #expect(!sel.tracks.isEmpty)
        #expect(sel.resolve(.track(987_654)) == nil)
        expectEmptyOutput(sel.poseFrames(for: .track(987_654), in: set), count: frames)
    }

    @Test func pointChoiceSelectsTheTrackUnderThePoint() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let onBystander = try #require(anchor(crowd, person: 0, frame: 50))
        let onSquatter = try #require(anchor(crowd, person: 1, frame: 120))
        let b = SubjectChoice.point(x: onBystander.x, y: onBystander.y, frameIndex: 50)
        let s = SubjectChoice.point(x: onSquatter.x, y: onSquatter.y, frameIndex: 120)
        #expect(sel.resolve(b) == trackID(crowd, sel, person: 0))
        #expect(sel.resolve(s) == trackID(crowd, sel, person: 1))
        expectOutput(sel.poseFrames(for: b, in: set), is: 0, in: crowd)
        expectOutput(sel.poseFrames(for: s, in: set), is: 1, in: crowd)
    }

    @Test func pointWithinToleranceStillResolvesAndFarPointDoesNot() throws {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter()], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let cfg = SubjectSelection.Config()
        let a = try #require(anchor(crowd, person: 1, frame: 120))
        let near = SubjectChoice.point(x: a.x + 0.4 * cfg.pointTolerance / crowd.aspect, y: a.y, frameIndex: 120)
        #expect(sel.resolve(near) == trackID(crowd, sel, person: 1))
        // Halfway between the two people (about 0.24 of the width from each): near no track.
        let far = SubjectChoice.point(x: 0.36, y: a.y, frameIndex: 120)
        #expect(sel.resolve(far) == nil)
        expectEmptyOutput(sel.poseFrames(for: far, in: set), count: frames)
        let top = SubjectChoice.point(x: a.x, y: 0.99, frameIndex: 120)
        #expect(sel.resolve(top) == nil)
    }

    @Test func pointAtFrameWhereTrackIsAbsentOrOutOfRangeIsNone() throws {
        var squatter = SyntheticCrowd.Person.squatter()
        squatter.dropouts = [100...140]
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let was = try #require(anchor(crowd, person: 1, frame: 99))
        // DOCUMENTED: only a detection IN that frame can be pointed at (no search through time).
        #expect(sel.resolve(.point(x: was.x, y: was.y, frameIndex: 120)) == nil)
        #expect(sel.resolve(.point(x: was.x, y: was.y, frameIndex: -1)) == nil)
        #expect(sel.resolve(.point(x: was.x, y: was.y, frameIndex: 100_000)) == nil)
        #expect(sel.resolve(.point(x: was.x, y: was.y, frameIndex: 99)) == trackID(crowd, sel, person: 1))
        expectEmptyOutput(sel.poseFrames(for: .point(x: was.x, y: was.y, frameIndex: 120), in: set), count: frames)
    }

    @Test func pointOverridesAnAmbiguousAutomaticResult() throws {
        var lifter = SyntheticCrowd.Person.bystander(cx: 0.6, scale: 0.9, confidence: 0.6)
        lifter.hipKneeConfidenceRange = 0.2...0.8
        let crowd = SyntheticCrowd(people: [.bendingBystander(), lifter], frameCount: frames)
        let set = crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        #expect(sel.autoChoice == nil)
        let a = try #require(anchor(crowd, person: 1, frame: 60))
        let out = sel.poseFrames(for: .point(x: a.x, y: a.y, frameIndex: 60), in: set)
        expectOutput(out, is: 1, in: crowd)
    }

    // MARK: output shape

    @Test func outputHasOnePoseFramePerInputFrameWithUnchangedTimesAndEmptyGaps() throws {
        var squatter = SyntheticCrowd.Person.squatter()
        squatter.dropouts = [100...130, 200...201]
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: frames)
        var set = crowd.candidateSet()
        // Variable frame rate with a non-zero-based irregular timeline: times must pass through untouched.
        set.times = (0..<frames).map { Double($0) / 30 + 0.003 * Double($0 % 7) }
        let sel = SubjectSelection.select(from: set)
        let out = sel.poseFrames(in: set)
        try #require(out.count == frames)
        #expect(out.map(\.time) == set.times)
        for f in 0..<frames {
            let truth = crowd.truth(person: 1, frame: f)
            if let truth {
                #expect(out[f].keypoints == truth, "frame \(f) must carry the chosen detection verbatim")
            } else {
                #expect(out[f].keypoints.isEmpty, "gap frame \(f) must be empty (never interpolated, never a bystander)")
            }
        }
        #expect(out.filter { $0.keypoints.isEmpty }.count == 31 + 2)
    }

    @Test func noCandidatesAtAllGivesNoneAndAllEmptyFrames() {
        let times = (0..<45).map { Double($0) / 30 }
        let set = CandidateSet(times: times, candidates: Array(repeating: [], count: 45), imageAspectRatio: 9.0 / 16.0)
        let sel = SubjectSelection.select(from: set)
        #expect(sel.status == .none)
        #expect(sel.tracks.isEmpty && sel.autoChoice == nil && sel.scores.isEmpty)
        let out = sel.poseFrames(in: set)
        #expect(out.count == 45 && out.map(\.time) == times && out.allSatisfy { $0.keypoints.isEmpty })
    }

    @Test func emptyCandidateSetGivesNoFrames() {
        let set = CandidateSet(times: [], candidates: [], imageAspectRatio: 1)
        let sel = SubjectSelection.select(from: set)
        #expect(sel.status == .none)
        #expect(sel.poseFrames(in: set).isEmpty)
    }

    @Test func selectionRecordsTheAspectRatio() {
        let crowd = SyntheticCrowd(people: [.bystander()], frameCount: 40, aspect: 9.0 / 16.0)
        #expect(SubjectSelection.select(from: crowd.candidateSet()).imageAspectRatio == 9.0 / 16.0)
    }
}
