import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Task 2: stage-1 linking (`SubjectTracking.link`). FAILING FIRST: the stub returns no tracks.
@Suite("Subject tracking (linking)")
struct SubjectTrackingTests {
    private func link(_ crowd: SyntheticCrowd) -> [SubjectTrack] {
        SubjectTracking.link(crowd.candidateSet())
    }

    private func expectPerfect(_ crowd: SyntheticCrowd, _ tracks: [SubjectTrack], sourceLocation: SourceLocation = #_sourceLocation) {
        let problem = CrowdCheck.partitionProblem(tracks, crowd: crowd)
        #expect(!tracks.isEmpty, "no tracks produced", sourceLocation: sourceLocation)
        #expect(problem == nil, "\(problem ?? "")", sourceLocation: sourceLocation)
        #expect(tracks.count == crowd.people.count, "expected \(crowd.people.count) tracks, got \(tracks.count)", sourceLocation: sourceLocation)
    }

    // MARK: basics

    @Test func twoStaticPeopleGiveTwoTracks() {
        let crowd = SyntheticCrowd(people: [.bystander(), .bystander(cx: 0.7, scale: 0.9)], frameCount: 90)
        let tracks = link(crowd)
        expectPerfect(crowd, tracks)
        #expect(tracks.allSatisfy { $0.detections.count == 90 })
    }

    @Test func trackIDsAreUnique() {
        let crowd = SyntheticCrowd(people: [.bystander(), .bystander(cx: 0.5, scale: 0.9), .bystander(cx: 0.85, scale: 0.7)], frameCount: 40)
        let ids = link(crowd).map(\.id)
        #expect(ids.count == 3 && Set(ids).count == 3)
    }

    @Test func emptyInputGivesNoTracks() {
        #expect(SubjectTracking.link(CandidateSet(times: [], candidates: [], imageAspectRatio: 16.0 / 9.0)).isEmpty)
        let times = (0..<30).map { Double($0) / 30 }
        let blank = CandidateSet(times: times, candidates: Array(repeating: [], count: 30), imageAspectRatio: 9.0 / 16.0)
        #expect(SubjectTracking.link(blank).isEmpty)
    }

    // MARK: order independence (property test over permutations)

    @Test func tracksAreIndependentOfObservationOrder() {
        let people: [SyntheticCrowd.Person] = [
            .bystander(), .squatter(cx: 0.6, holdBefore: 0.5), .bystander(cx: 0.85, scale: 0.7),
        ]
        let natural = SyntheticCrowd(people: people, frameCount: 120, noiseSigma: 0.001)
        let reference = link(natural)
        expectPerfect(natural, reference)
        var orders: [SyntheticCrowd.Order] = [.reversed]
        orders += crowdShuffleSeeds.map { .shuffled(seed: $0) }
        for order in orders {
            var c = natural
            c.order = order
            let tracks = link(c)
            #expect(CrowdCheck.canonical(tracks) == CrowdCheck.canonical(reference), "result changed for order \(order)")
        }
    }

    @Test func linkingIsDeterministic() {
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(holdBefore: 0.5)], frameCount: 100, order: .shuffled(seed: 3))
        let first = link(crowd)
        #expect(!first.isEmpty)
        #expect(first == link(crowd))
    }

    // MARK: gaps and stitching

    @Test func trackSurvivesTwentyFrameGap() {
        var squatter = SyntheticCrowd.Person.squatter(holdBefore: 2.5)
        squatter.dropouts = [40...59]
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: 120)
        let tracks = link(crowd)
        expectPerfect(crowd, tracks)
        let id = CrowdCheck.trackID(for: 1, in: tracks, crowd: crowd)
        let t = tracks.first { $0.id == id }
        #expect(t?.detections[39] != nil && t?.detections[40] == nil && t?.detections[60] != nil)
    }

    @Test func trackIsStitchedAcrossTwoSecondGap() {
        var squatter = SyntheticCrowd.Person.squatter(holdBefore: 4.5)
        squatter.dropouts = [30...89]  // exactly 2 s at 30 fps, longer than the ~1 s survive window
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: 160)
        expectPerfect(crowd, link(crowd))
    }

    @Test func stitchedTrackKeepsLinkingWhenOrderIsShuffled() {
        var squatter = SyntheticCrowd.Person.squatter(holdBefore: 4.5)
        squatter.dropouts = [30...89]
        var crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: 160)
        for seed in crowdShuffleSeeds.prefix(4) {
            crowd.order = .shuffled(seed: seed)
            expectPerfect(crowd, link(crowd))
        }
    }

    @Test func squatterFirstDetectedAfterPointEightSecondsStillStartsATrack() throws {
        var squatter = SyntheticCrowd.Person.squatter(holdBefore: 1.0)
        squatter.firstFrame = 24  // 0.8 s at 30 fps; bystander is the only candidate before that
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: 200)
        let tracks = link(crowd)
        expectPerfect(crowd, tracks)
        let id = try #require(CrowdCheck.trackID(for: 1, in: tracks, crowd: crowd))
        #expect(tracks.first { $0.id == id }?.frameIndices.first == 24)
    }

    // MARK: crossing and aspect

    private func crossingCrowd(aspect: Double, order: SyntheticCrowd.Order) -> SyntheticCrowd {
        var a = SyntheticCrowd.Person.walker(cx: 0.1, speed: 0.08, scale: 1.0)
        a.floorY = 0.02
        var b = SyntheticCrowd.Person.walker(cx: 0.9, speed: -0.08, scale: 0.5)
        b.floorY = 0.40
        return SyntheticCrowd(people: [a, b], frameCount: 300, aspect: aspect, order: order)
    }

    @Test(arguments: [16.0 / 9.0, 9.0 / 16.0])
    func twoPeopleCrossingKeepTheirIdentities(aspect: Double) {
        let crowd = crossingCrowd(aspect: aspect, order: .natural)
        expectPerfect(crowd, link(crowd))
    }

    @Test(arguments: [16.0 / 9.0, 9.0 / 16.0])
    func crossingIsStableUnderShuffledOrder(aspect: Double) {
        for seed in crowdShuffleSeeds.prefix(4) {
            let crowd = crossingCrowd(aspect: aspect, order: .shuffled(seed: seed))
            expectPerfect(crowd, link(crowd))
        }
    }

    @Test(arguments: [16.0 / 9.0, 9.0 / 16.0])
    func walkerPassingCloseBehindAStaticLifterKeepsBothTracks(aspect: Double) {
        // Same PHYSICAL scene at both aspects (normalized dx per second differs 3x between 16:9 and 9:16).
        let physicalSpeed = 0.15  // image heights per second
        var walker = SyntheticCrowd.Person.walker(cx: 0.2, speed: physicalSpeed / aspect, scale: 0.7)
        walker.floorY = 0.12
        let lifter = SyntheticCrowd.Person.squatter(cx: 0.5, hipKneeConfidence: nil)
        let crowd = SyntheticCrowd(people: [lifter, walker, .bystander(cx: 0.05, scale: 1.1)], frameCount: 240, aspect: aspect)
        expectPerfect(crowd, link(crowd))
    }

    // MARK: invariants

    @Test func aDetectionIsNeverInTwoTracksAndNoneIsDropped() {
        let people: [SyntheticCrowd.Person] = [
            .bystander(cx: 0.40, scale: 0.9), .bystander(cx: 0.46, scale: 0.9), .squatter(cx: 0.43, holdBefore: 0.5),
            .bystander(cx: 0.9, scale: 0.8),
        ]
        let crowd = SyntheticCrowd(people: people, frameCount: 90, order: .shuffled(seed: 7), noiseSigma: 0.002)
        let set = crowd.candidateSet()
        let tracks = SubjectTracking.link(set)
        for f in 0..<crowd.frameCount {
            let used = tracks.compactMap { $0.detections[f] }
            #expect(used.count == set.candidates[f].count, "frame \(f): \(used.count) assigned of \(set.candidates[f].count)")
            for (i, d) in used.enumerated() {
                #expect(set.candidates[f].contains(d))
                for e in used[(i + 1)...] { #expect(d != e, "same detection in two tracks at frame \(f)") }
            }
        }
        #expect(tracks.reduce(0) { $0 + $1.detections.count } == set.candidates.reduce(0) { $0 + $1.count })
    }

    @Test func candidatesPerFrameAreCappedKeepingTheLargestBodies() {
        let cap = SubjectTracking.Config().maxCandidatesPerFrame
        let n = cap + 4
        let people = (0..<n).map { i in
            SyntheticCrowd.Person.bystander(cx: 0.05 + 0.9 * Double(i) / Double(n), scale: 1.2 - 0.05 * Double(i))
        }
        let crowd = SyntheticCrowd(people: people, frameCount: 30)
        let tracks = SubjectTracking.link(crowd.candidateSet())
        for f in 0..<30 { #expect(tracks.filter { $0.detections[f] != nil }.count <= cap) }
        // person 0 is the largest body, the last is the smallest: only the large ones survive
        #expect(CrowdCheck.trackID(for: 0, in: tracks, crowd: crowd) != nil)
        #expect(CrowdCheck.trackID(for: n - 1, in: tracks, crowd: crowd) == nil)
    }

    // MARK: fallback anchors

    @Test func hipLessDetectionsLinkThroughKneeAnchor() {
        var hipless = SyntheticCrowd.Person.bystander(cx: 0.3, scale: 0.9)
        hipless.missingJoints = [.leftHip, .rightHip]
        let crowd = SyntheticCrowd(people: [hipless, .bystander(cx: 0.75, scale: 1.0)], frameCount: 60, order: .shuffled(seed: 2))
        expectPerfect(crowd, link(crowd))
    }

    @Test func movingHipLessSquatterLinksThroughKneeAnchor() {
        var squatter = SyntheticCrowd.Person.squatter(holdBefore: 0.5, hipKneeConfidence: nil)
        squatter.missingJoints = [.leftHip, .rightHip]
        let crowd = SyntheticCrowd(people: [.bystander(), squatter], frameCount: 150)
        expectPerfect(crowd, link(crowd))
    }

    @Test func hipsAndKneesMissingLinkThroughShouldersAndNeck() {
        var upper = SyntheticCrowd.Person.bystander(cx: 0.3, scale: 0.9)
        upper.missingJoints = [.leftHip, .rightHip, .leftKnee, .rightKnee]
        let crowd = SyntheticCrowd(people: [upper, .bystander(cx: 0.75)], frameCount: 60, order: .reversed)
        expectPerfect(crowd, link(crowd))
    }

    @Test func ankleOnlyDetectionsStillLink() {
        var feet = SyntheticCrowd.Person.bystander(cx: 0.3, scale: 0.9)
        feet.missingJoints = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftShoulder, .rightShoulder, .neck, .nose]
        let crowd = SyntheticCrowd(people: [feet, .bystander(cx: 0.75)], frameCount: 60)
        expectPerfect(crowd, link(crowd))
    }

    // MARK: boxes

    private func bounds(_ pts: [Keypoint]) -> NormalizedBox? {
        guard let f = pts.first else { return nil }
        return NormalizedBox(
            minX: pts.map(\.x).min() ?? f.x, minY: pts.map(\.y).min() ?? f.y,
            maxX: pts.map(\.x).max() ?? f.x, maxY: pts.map(\.y).max() ?? f.y)
    }

    private func same(_ a: NormalizedBox?, _ b: NormalizedBox?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.minX - b.minX) < 1e-9 && abs(a.minY - b.minY) < 1e-9
            && abs(a.maxX - b.maxX) < 1e-9 && abs(a.maxY - b.maxY) < 1e-9
    }

    @Test func trackBoxesAreExposedPerFrameAndMatchTheJoints() throws {
        var noLower = SyntheticCrowd.Person.bystander(cx: 0.8, scale: 0.8)
        noLower.missingJoints = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        let crowd = SyntheticCrowd(people: [.bystander(), .squatter(holdBefore: 0.5), noLower], frameCount: 100)
        let tracks = link(crowd)
        try #require(tracks.count == 3)
        let lower: [Joint] = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        for t in tracks {
            #expect(Set(t.boxes.keys) == Set(t.detections.keys))
            for (f, det) in t.detections {
                let box = try #require(t.boxes[f])
                #expect(same(box.person, bounds(Array(det.joints.values))), "person box, track \(t.id) frame \(f)")
                #expect(same(box.lowerBody, bounds(lower.compactMap { det.joints[$0] })), "lower box, track \(t.id) frame \(f)")
            }
        }
        let upperOnly = try #require(CrowdCheck.trackID(for: 2, in: tracks, crowd: crowd))
        #expect(tracks.first { $0.id == upperOnly }?.boxes.values.allSatisfy { $0.lowerBody == nil } == true)
    }

    @Test func boxesFollowTheSquatterDownwards() throws {
        let crowd = SyntheticCrowd(people: [.squatter(holdBefore: 0.5, hipKneeConfidence: nil)], frameCount: 120)
        let t = try #require(link(crowd).first)
        let top = try #require(t.boxes[0]?.person.maxY)
        let low = try #require(t.boxes[(0..<120).min { (t.boxes[$0]?.person.maxY ?? 9) < (t.boxes[$1]?.person.maxY ?? 9) }!]?.person.maxY)
        #expect(low < top - 0.05)
    }
}
