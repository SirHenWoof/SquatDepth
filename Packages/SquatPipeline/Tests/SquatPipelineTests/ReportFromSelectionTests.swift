import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Milestone 5, task P2: `PosePipeline.report(from:selection:choice:analyzer:)`.
///
/// CONTRACT
///  * Re-analyzes `choice` with the `SubjectSelection` PASSED IN: no linking, no scoring. The analyzed
///    frames are `selection.poseFrames(for: choice, in: set)`; `set` supplies times, aspect and
///    originalStartTime only (its candidates are never read).
///  * With `selection == SubjectSelection.select(from: set)` the result equals
///    `reportWithSelection(from: set, choice: choice, analyzer: analyzer).report` for every track id,
///    `.automatic` (chosen and ambiguous) and `.point`. The only field that legitimately differs is the
///    wall-clock `diagnostics.processingTime`, which is zeroed before comparing.
///  * Unknown track id => empty frames: no reps, `.insufficientData`, `framesWithLegDetected == 0`,
///    `frameCount == set.times.count`. Never another person's reps.
///  * Deterministic; 9,000 frames x 3 people well under 1 s.
/// FAILING FIRST: the stub returns a sentinel report (frameCount -1, no reps).
@Suite("report(from:selection:choice:analyzer:)", .serialized, .timeLimit(.minutes(3)))
struct ReportFromSelectionTests {
    private let frames = 330
    private let fps = 30.0
    private let aspect = 320.0 / 180.0
    private let analyzer = SquatAnalyzer()

    private func crowd(
        _ people: [SyntheticCrowd.Person], frameCount: Int? = nil, order: SyntheticCrowd.Order = .natural,
        noise: Double = 0
    ) -> SyntheticCrowd {
        SyntheticCrowd(people: people, frameCount: frameCount ?? frames, fps: fps, aspect: aspect, order: order, noiseSigma: noise)
    }

    /// Report without the wall-clock field.
    private func stable(_ r: PipelineReport) -> PipelineReport {
        var c = r
        c.diagnostics.processingTime = 0
        return c
    }

    private func direct(_ crowd: SyntheticCrowd, person: Int) -> AnalysisResult {
        analyzer.analyze(frames: crowd.expectedPoseFrames(person: person), imageAspectRatio: crowd.aspect)
    }

    private func new(
        _ set: CandidateSet, _ selection: SubjectSelection, _ choice: SubjectChoice, analyzer: SquatAnalyzer? = nil
    ) -> PipelineReport {
        PosePipeline.report(from: set, selection: selection, choice: choice, analyzer: analyzer ?? self.analyzer)
    }

    private func old(_ set: CandidateSet, _ choice: SubjectChoice, analyzer: SquatAnalyzer? = nil) -> PipelineReport {
        PosePipeline.reportWithSelection(from: set, choice: choice, analyzer: analyzer ?? self.analyzer).report
    }

    // MARK: scenes (2-4 people)

    private struct Scene {
        var name: String
        var crowd: SyntheticCrowd
        var expectedStatus: SubjectSelection.Status
    }

    private var scenes: [Scene] {
        // Overshadowed lifter: eligible bystander + a lifter seen too briefly to be eligible (guard => ambiguous).
        var flicker = SyntheticCrowd.Person.squatter(
            cx: 0.8, depths: [0.5], repDuration: 14.0 / 30, holdBefore: 3.0, rest: 0, hipKneeConfidence: nil)
        flicker.firstFrame = 90
        flicker.lastFrame = 103
        // Second lifter arrives after the first leaves (two separate tracks, never stitched).
        var first = SyntheticCrowd.Person.squatter(cx: 0.2, depths: [0.4], hipKneeConfidence: nil)
        first.lastFrame = 150
        var second = SyntheticCrowd.Person.squatter(
            cx: 0.8, depths: [0.4, 0.4], holdBefore: 7.0, hipKneeConfidence: nil)
        second.firstFrame = 200  // gap > maxGapSeconds and far away: never linked or stitched to `first`
        return [
            Scene(name: "bystander + squatter",
                  crowd: crowd([.bystander(), .squatter(hipKneeConfidence: nil)], order: .shuffled(seed: 6)),
                  expectedStatus: .chosen),
            Scene(name: "two equal squatters",
                  crowd: crowd([.squatter(cx: 0.3, hipKneeConfidence: nil), .squatter(cx: 0.7, hipKneeConfidence: nil)]),
                  expectedStatus: .ambiguous),
            Scene(name: "overshadowed lifter",
                  crowd: crowd([.bystander(), flicker], frameCount: 200),
                  expectedStatus: .ambiguous),
            Scene(name: "arrives after the other leaves",
                  crowd: crowd([first, second], frameCount: 420),
                  expectedStatus: .ambiguous),
            Scene(name: "three: bystander, bender, squatter",
                  crowd: crowd([.bystander(cx: 0.1), .bendingBystander(cx: 0.35), .squatter(cx: 0.75)], order: .reversed),
                  expectedStatus: .chosen),
            Scene(name: "four: noisy, shuffled, two squatters of different depth",
                  crowd: crowd([
                      .bystander(cx: 0.08), .walker(cx: 0.3, speed: 0.02),
                      .squatter(cx: 0.55, depths: [0.4, -0.2, 0.4], scale: 0.8),
                      .squatter(cx: 0.85, depths: [0.3, 0.3], scale: 0.7, hipKneeConfidence: nil),
                  ], order: .shuffled(seed: 11), noise: 0.002),
                  expectedStatus: .ambiguous),
        ]
    }

    // MARK: 1. equivalence for every track id

    @Test func everyTrackIdEqualsReportWithSelection() throws {
        var scenesWithReps = 0
        for scene in scenes {
            let set = scene.crowd.candidateSet()
            let sel = SubjectSelection.select(from: set)
            try #require(sel.tracks.count >= 2, "precondition: \(scene.name) has several tracks")
            #expect(sel.status == scene.expectedStatus, "precondition: \(scene.name) status")
            var sawReps = false
            for track in sel.tracks {
                let expected = stable(old(set, .track(track.id)))
                let got = stable(new(set, sel, .track(track.id)))
                #expect(got.analysis == expected.analysis, "\(scene.name): track \(track.id) analysis")
                #expect(got == expected, "\(scene.name): track \(track.id) whole report (processingTime zeroed)")
                sawReps = sawReps || !expected.analysis.reps.isEmpty
            }
            if sawReps { scenesWithReps += 1 }
        }
        // With present-frame coverage (pipeline 2) a track is measured over the frames where it is detected, so
        // every scene now reports reps, including the overshadowed lifter (one 14-frame rep) and the
        // arrives-after-leaves pair (each track present for only part of the clip).
        #expect(scenesWithReps == 6, "precondition: the comparison covers real reps")
    }

    @Test func trackOverrideMatchesTheGroundTruthPerson() throws {
        // Independent oracle (not only "same as the old path"): picking a person analyzes exactly their frames.
        let c = crowd([.squatter(cx: 0.3, hipKneeConfidence: nil), .squatter(cx: 0.7, depths: [0.4, 0.4], hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        for person in c.people.indices {
            let id = try #require(CrowdCheck.trackID(for: person, in: sel.tracks, crowd: c))
            #expect(new(set, sel, .track(id)).analysis == direct(c, person: person), "person \(person)")
        }
        let a = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: c))
        let b = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: c))
        #expect(new(set, sel, .track(a)).analysis.reps.count == 3)
        #expect(new(set, sel, .track(b)).analysis.reps.count == 2)
    }

    @Test func pointChoiceEqualsReportWithSelection() throws {
        let c = crowd([.squatter(cx: 0.3, hipKneeConfidence: nil), .squatter(cx: 0.7, depths: [0.4, 0.4], hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let truth = try #require(c.truth(person: 1, frame: 120))
        let anchor = try #require(SubjectTracking.anchor(of: truth))
        let choice = SubjectChoice.point(x: anchor.x, y: anchor.y, frameIndex: 120)
        #expect(stable(new(set, sel, choice)) == stable(old(set, choice)))
        #expect(new(set, sel, choice).analysis == direct(c, person: 1))
    }

    @Test func customAnalyzerIsHonoured() throws {
        var config = SquatAnalyzer.Configuration()
        config.depthBand = 0.2
        config.minExcursion = 0.5
        let custom = SquatAnalyzer(configuration: config)
        let c = crowd([.bystander(), .squatter(depths: [0.4, 0.05, 0.4], hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let id = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: c))
        let got = new(set, sel, .track(id), analyzer: custom)
        #expect(stable(got) == stable(old(set, .track(id), analyzer: custom)))
        #expect(got.analysis == custom.analyze(frames: c.expectedPoseFrames(person: 1), imageAspectRatio: aspect))
    }

    // MARK: 2. .automatic

    @Test func automaticEqualsTodaysAutomaticReportWhenChosen() throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)], order: .shuffled(seed: 2))
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.status == .chosen, "precondition")
        let got = new(set, sel, .automatic)
        #expect(stable(got) == stable(old(set, .automatic)))
        #expect(stable(got) == stable(PosePipeline.report(from: set, choice: .automatic, analyzer: analyzer)))
        #expect(got.analysis.reps.count == 3)
        #expect(got.analysis == direct(c, person: 1))
    }

    @Test func automaticEqualsTodaysAutomaticReportWhenAmbiguous() throws {
        for scene in scenes where scene.expectedStatus == .ambiguous {
            let set = scene.crowd.candidateSet()
            let sel = SubjectSelection.select(from: set)
            try #require(sel.status == .ambiguous, "precondition: \(scene.name)")
            let got = new(set, sel, .automatic)
            #expect(stable(got) == stable(old(set, .automatic)), "\(scene.name)")
            #expect(got.analysis.reps.isEmpty, "\(scene.name): never guess")
            #expect(got.analysis.warnings.contains(.insufficientData), "\(scene.name)")
            #expect(got.diagnostics.frameCount == set.times.count, "\(scene.name)")
            #expect(got.diagnostics.framesWithLegDetected == 0, "\(scene.name)")
        }
    }

    @Test func automaticOnAnEmptySceneIsInsufficientData() {
        let set = crowd([], frameCount: 60).candidateSet()
        let sel = SubjectSelection.select(from: set)
        let got = new(set, sel, .automatic)
        #expect(stable(got) == stable(old(set, .automatic)))
        #expect(got.diagnostics.frameCount == 60)
        #expect(got.analysis.warnings.contains(.insufficientData))
    }

    // MARK: 3. unknown track id

    @Test func unknownTrackIdHasNoRepsAndNeverAnotherPersons() throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil), .squatter(cx: 0.85, depths: [0.4], scale: 0.7, hipKneeConfidence: nil)])
        var set = c.candidateSet()
        set.originalStartTime = 2.25
        let sel = SubjectSelection.select(from: set)
        let known = Set(sel.tracks.map(\.id))
        for id in [9_999, -1, (known.max() ?? 0) + 1] {
            try #require(!known.contains(id), "precondition: \(id) is unknown")
            let got = new(set, sel, .track(id))
            #expect(got.analysis.reps.isEmpty, "id \(id): no reps")
            #expect(got.analysis.warnings.contains(.insufficientData), "id \(id)")
            #expect(got.diagnostics.frameCount == set.times.count, "id \(id): one (empty) frame per clip frame")
            #expect(got.diagnostics.framesWithLegDetected == 0, "id \(id): empty frames")
            #expect(got.diagnostics.detectionRate == 0, "id \(id)")
            #expect(got.diagnostics.originalStartTime == 2.25, "id \(id)")
            #expect(stable(got) == stable(old(set, .track(id))), "id \(id)")
        }
    }

    // MARK: 4. no relinking / no rescoring: the passed selection is the one used

    /// Bystander (person 0) + squatter (person 1), and the ids of their tracks.
    private func twoPeople() throws -> (crowd: SyntheticCrowd, set: CandidateSet, sel: SubjectSelection, bystander: TrackID, lifter: TrackID) {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.status == .chosen, "precondition")
        let by = try #require(CrowdCheck.trackID(for: 0, in: sel.tracks, crowd: c))
        let li = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: c))
        try #require(sel.autoChoice == li, "precondition: automatic picks the squatter")
        try #require(by != li)
        return (c, set, sel, by, li)
    }

    @Test func candidatesOfTheSetAreNeverRead() throws {
        // Strongest form: strip every candidate from the set. Linking it would find nobody, so any
        // implementation that re-links returns empty frames; one that uses the passed selection does not.
        let (c, set, sel, by, li) = try twoPeople()
        var stripped = set
        stripped.candidates = Array(repeating: [], count: set.candidates.count)
        try #require(SubjectSelection.select(from: stripped).tracks.isEmpty, "precondition: relinking finds nobody")
        for choice in [SubjectChoice.automatic, .track(li), .track(by)] {
            #expect(stable(new(stripped, sel, choice)) == stable(old(set, choice)), "\(choice)")
        }
        #expect(new(stripped, sel, .track(li)).analysis == direct(c, person: 1))
        #expect(new(stripped, sel, .track(li)).analysis.reps.count == 3)
    }

    @Test func remappedIdsAreFollowed() throws {
        // Swap the two track ids (and their scores). A fresh link would give the old ids back.
        let (c, set, sel, by, li) = try twoPeople()
        var swapped = sel
        swapped.tracks = sel.tracks.map { t in
            var u = t
            u.id = t.id == by ? li : (t.id == li ? by : t.id)
            return u
        }
        var scores = sel.scores
        scores[by] = sel.scores[li]
        scores[li] = sel.scores[by]
        swapped.scores = scores
        swapped.autoChoice = by  // still the squatter's track, under its new id
        #expect(new(set, swapped, .track(by)).analysis == direct(c, person: 1), "id `by` now names the squatter")
        #expect(new(set, swapped, .track(li)).analysis == direct(c, person: 0), "id `li` now names the bystander")
        #expect(new(set, swapped, .track(li)).analysis.reps.isEmpty)
        #expect(new(set, swapped, .automatic).analysis == direct(c, person: 1))
    }

    @Test func droppedTrackIsUnknown() throws {
        // A fresh link would find the squatter again; the passed selection does not have it.
        let (_, set, sel, _, li) = try twoPeople()
        var dropped = sel
        dropped.tracks.removeAll { $0.id == li }
        dropped.scores[li] = nil
        dropped.autoChoice = nil
        dropped.status = .none
        let got = new(set, dropped, .track(li))
        #expect(got.analysis.reps.isEmpty)
        #expect(got.analysis.warnings.contains(.insufficientData))
        #expect(got.diagnostics.framesWithLegDetected == 0)
        #expect(got.diagnostics.frameCount == set.times.count)
        let auto = new(set, dropped, .automatic)
        #expect(auto.analysis.reps.isEmpty, "no autoChoice in the passed selection => nothing analyzed")
        #expect(auto.diagnostics.framesWithLegDetected == 0)
    }

    @Test func passedAutoChoiceIsUsedWithoutRescoring() throws {
        // Point autoChoice at the bystander; fresh scoring would pick the squatter.
        let (c, set, sel, by, _) = try twoPeople()
        var altered = sel
        altered.autoChoice = by
        let got = new(set, altered, .automatic)
        #expect(got.analysis == direct(c, person: 0))
        #expect(got.analysis.reps.isEmpty)
        #expect(got.diagnostics.framesWithLegDetected == frames, "bystander is fully visible")
    }

    @Test func truncatedTrackDetectionsAreFollowed() throws {
        // Keep only the squatter's first 150 frames: the result analyzes exactly those.
        let (c, set, sel, _, li) = try twoPeople()
        var cut = sel
        let index = try #require(cut.tracks.firstIndex { $0.id == li })
        cut.tracks[index].detections = cut.tracks[index].detections.filter { $0.key < 150 }
        cut.tracks[index].boxes = cut.tracks[index].boxes.filter { $0.key < 150 }
        let expectedFrames = c.expectedPoseFrames(person: 1).enumerated().map { i, f in
            i < 150 ? f : PoseFrame(time: f.time, keypoints: [:])
        }
        let got = new(set, cut, .track(li))
        #expect(got.analysis == analyzer.analyze(frames: expectedFrames, imageAspectRatio: aspect))
        #expect(got.diagnostics.framesWithLegDetected == 150)
        #expect(got.analysis != direct(c, person: 1), "precondition: truncation changes the analysis")
    }

    @Test func usesTheSetTimesAspectAndStartTime() throws {
        let (c, set, sel, _, li) = try twoPeople()
        var shifted = set
        shifted.times = set.times.map { $0 * 2 }  // 15 fps timeline for the same detections
        shifted.originalStartTime = 7.5
        let got = new(shifted, sel, .track(li))
        let expectedFrames = c.expectedPoseFrames(person: 1).map { PoseFrame(time: $0.time * 2, keypoints: $0.keypoints) }
        #expect(got.analysis == analyzer.analyze(frames: expectedFrames, imageAspectRatio: set.imageAspectRatio))
        #expect(got.diagnostics.originalStartTime == 7.5)
        #expect(got.diagnostics.frameCount == set.times.count)
    }

    // MARK: 5. determinism

    @Test func isDeterministic() throws {
        let scene = scenes[5]
        let set = scene.crowd.candidateSet()
        let sel = SubjectSelection.select(from: set)
        let snapshot = sel
        for choice in [SubjectChoice.automatic] + sel.tracks.map({ .track($0.id) }) {
            let a = stable(new(set, sel, choice))
            let b = stable(new(set, sel, choice))
            #expect(a == b, "\(choice)")
            #expect(a.diagnostics.frameCount == set.times.count, "\(choice)")
        }
        #expect(sel == snapshot, "the selection is not mutated")
        // Independent of candidate order: the same scene shuffled differently gives the same analyses.
        var reshuffled = scene.crowd
        reshuffled.order = .shuffled(seed: 99)
        let set2 = reshuffled.candidateSet()
        let sel2 = SubjectSelection.select(from: set2)
        try #require(sel2.tracks.map(\.id) == sel.tracks.map(\.id), "precondition: same track ids")
        for t in sel.tracks {
            #expect(new(set2, sel2, .track(t.id)).analysis == new(set, sel, .track(t.id)).analysis, "track \(t.id)")
        }
    }

    // MARK: 6. rough performance (TIMING-BASED)

    /// TIMING-BASED: 5 minutes at 30 fps (9,000 frames), 3 people. Plan target: under 1 s on the Mac.
    /// Best of 3 runs (the machine may be loaded); the selection is built outside the timed region.
    @Test(.timeLimit(.minutes(3)))
    func nineThousandFramesThreePeopleIsFast() throws {
        let count = 9_000
        let lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: Array(repeating: 0.4, count: 90), repDuration: 2.5, holdBefore: 1.0, rest: 0.8)
        let c = SyntheticCrowd(
            people: [.bystander(cx: 0.12), .bendingBystander(cx: 0.35, cycles: 100), lifter],
            frameCount: count, fps: fps, aspect: aspect, order: .shuffled(seed: 5))
        let set = c.candidateSet()
        let sel = SubjectSelection.select(from: set)
        try #require(sel.tracks.count >= 3, "precondition")
        let id = try #require(CrowdCheck.trackID(for: 2, in: sel.tracks, crowd: c))
        var best = Duration.seconds(1_000)
        var report: PipelineReport?
        for _ in 0..<3 {
            let clock = ContinuousClock()
            let elapsed = clock.measure { report = new(set, sel, .track(id)) }
            best = min(best, elapsed)
        }
        let got = try #require(report)
        #expect(got.diagnostics.frameCount == count)
        #expect(got.analysis.reps.count >= 80, "precondition: the lifter's reps are analyzed")
        #expect(best < .seconds(1), "best of 3 took \(best); target < 1 s (timing-based)")
    }
}
