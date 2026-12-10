import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror pass: the `PassDecision` record (what T5 prints) and the status guard on hand-built selections.
/// Complements PassChooserTests (scripted scenes); these pin the edges a 330-frame scene cannot reach.
@Suite("PassDecision")
struct PassDecisionTests {
    /// One track per (coverage, squatMotion); `auto` = the auto choice's index.
    private func selection(_ status: SubjectSelection.Status, _ tracks: [(coverage: Double, motion: Double)],
                           auto: Int? = nil) -> SubjectSelection {
        var scores: [TrackID: TrackScore] = [:]
        let built = tracks.indices.map { i -> SubjectTrack in
            scores[i] = TrackScore(frames: 100, validCoverage: tracks[i].coverage, squatMotion: tracks[i].motion,
                                   score: tracks[i].motion, eligible: status != .none)
            // Track i stands at x = 0.1 + 0.2 i on every frame, so track i of one pass is co-located with track i
            // of the other (T6 same-person scoring).
            let x = 0.1 + 0.2 * Double(i)
            let detections = Dictionary(uniqueKeysWithValues: (0..<100).map { ($0, MirrorScene.person(x)) })
            return SubjectTrack(id: i, detections: detections, boxes: [:])
        }
        return SubjectSelection(tracks: built, scores: scores, autoChoice: auto, status: status, imageAspectRatio: 1.5)
    }

    @Test func theDecisionRecordsBothPassesAndTheLead() {
        let d = PassChooser.decide(
            plain: selection(.chosen, [(0.2, 1)], auto: 0), mirrored: selection(.chosen, [(0.9, 1)], auto: 0))
        #expect(d.chosen == .mirrored)
        #expect(d.reason == .mirroredLeads)
        #expect(d.plain == PassScore(pass: .plain, coverage: 0.2, status: .chosen, lifter: 0))
        #expect(d.mirrored == PassScore(pass: .mirrored, coverage: 0.9, status: .chosen, lifter: 0))
        #expect(abs(d.lead - 0.7) < 1e-12)
        #expect(d.margin == PassChooser.margin)
    }

    @Test func aLeadOfExactlyTheMarginGoesToPlainWhateverTheFloatRounding() {
        // 0.4 - 0.3 == 0.10000000000000003 and 1.0 - 0.9 == 0.09999999999999998: both are "exactly the margin".
        for (p, m) in [(0.3, 0.4), (0.9, 1.0), (0.5, 0.6)] {
            let d = PassChooser.decide(
                plain: selection(.chosen, [(p, 1)], auto: 0), mirrored: selection(.chosen, [(m, 1)], auto: 0))
            #expect(d.reason == .withinMargin, "\(p) vs \(m)")
        }
        let past = PassChooser.decide(
            plain: selection(.chosen, [(0.3, 1)], auto: 0), mirrored: selection(.chosen, [(0.4001, 1)], auto: 0))
        #expect(past.chosen == .mirrored)
    }

    @Test func plainChosenToMirroredAmbiguousIsBlockedByTheStatusGuard() {
        let d = PassChooser.decide(
            plain: selection(.chosen, [(0.2, 1)], auto: 0), mirrored: selection(.ambiguous, [(0.9, 1), (0.9, 1)]))
        #expect(d.reason == .statusGuard)
        #expect(d.chosen == .plain)
    }

    @Test func plainAmbiguousToMirroredNoneIsBlocked() {
        // An ineligible mirrored squatter (status .none) with a big coverage lead must not hide the picker.
        let d = PassChooser.decide(
            plain: selection(.ambiguous, [(0.0, 0), (0.0, 0)]), mirrored: selection(.none, [(0.3, 1)]))
        #expect(d.mirrored.coverage == 0.3, "the lone mirrored squatter is the lifter")
        #expect(d.reason == .statusGuard)
    }

    @Test func mirroredNoneNeverWinsEvenOverPlainNone() {
        let d = PassChooser.decide(plain: selection(.none, []), mirrored: selection(.none, [(0.3, 1)]))
        #expect(d.reason == .statusGuard)
    }

    @Test func plainAmbiguousToMirroredChosenOrAmbiguousMayWin() {
        let toChosen = PassChooser.decide(
            plain: selection(.ambiguous, [(0.2, 1), (0.2, 1)]), mirrored: selection(.chosen, [(0.9, 1)], auto: 0))
        #expect(toChosen.chosen == .mirrored)
        let toAmbiguous = PassChooser.decide(
            plain: selection(.ambiguous, [(0.2, 1), (0.2, 1)]), mirrored: selection(.ambiguous, [(0.9, 1), (0.9, 1)]))
        #expect(toAmbiguous.chosen == .mirrored)
        let fromNone = PassChooser.decide(plain: selection(.none, []), mirrored: selection(.ambiguous, [(0.9, 1), (0.8, 1)]))
        #expect(fromNone.chosen == .mirrored)
    }

    @Test func theLifterIsTheStrongestSquatterTiesToTheLowerID() {
        let s = selection(.ambiguous, [(0.4, 0.5), (0.8, 0.9), (0.6, 0.9), (1.0, 0.1)])
        #expect(PassChooser.lifter(of: s) == 1)
        #expect(PassChooser.passScore(of: s) == 0.8)
        let weak = selection(.ambiguous, [(0.9, 0.2), (0.9, 0.24)])
        #expect(PassChooser.lifter(of: weak) == nil, "below minSquatMotion: no lifter")
    }

    @Test func setsThatDoNotShareTheirFramesStayPlain() {
        let full = MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth)])
        let plain = CandidateSet(times: [0], candidates: [[]], imageAspectRatio: full.imageAspectRatio)
        let r = PassChooser.chooseWithDecision(plain: plain, mirrored: full)
        #expect(r.decision.reason == .mismatchedFrames)
        #expect(r.set == plain)
    }

    @Test func chooseWithDecisionAgreesWithChoose() {
        let plain = MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth, dropouts: [62...329])])
        let mirrored = MirrorScene.set([MirrorScene.lifter(depth: MirrorScene.passDepth)])
        let r = PassChooser.chooseWithDecision(plain: plain, mirrored: mirrored)
        #expect(r.set == PassChooser.choose(plain: plain, mirrored: mirrored))
        #expect(r.decision.chosen == .mirrored)
        #expect(r.decision.plain.coverage < 0.2 && r.decision.mirrored.coverage > 0.99)
    }
}

/// Stage 1 reports the decision when both passes ran, and only then.
@Suite("PassDecision: stage 1", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct PassDecisionStageTests {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var decisions: [PassDecision] = []
        func add(_ d: PassDecision) { lock.withLock { decisions.append(d) } }
    }

    @Test func detectCandidatesReportsTheDecisionOnlyWhenBothPassesRan() async throws {
        let url = try await MirrorScene.clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let lifter = MirrorScene.lifter(depth: MirrorScene.passDepth)
        let partial = MirrorScene.lifter(depth: MirrorScene.passDepth, dropouts: [62...329])

        let both = Box()
        let set = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: MirrorScene.source([partial]), mirroredSource: MirrorScene.source([lifter]),
            passDecision: { both.add($0) })
        #expect(set.pass == .mirrored)
        #expect(both.decisions.count == 1)
        #expect(both.decisions.first?.chosen == .mirrored)

        let plainOnly = Box()
        _ = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: MirrorScene.source([lifter]), passDecision: { plainOnly.add($0) })
        #expect(plainOnly.decisions.isEmpty)

        let debug = try await PosePipeline.debugReport(
            videoAt: url, candidateSource: MirrorScene.source([partial]), mirroredSource: MirrorScene.source([lifter]))
        #expect(debug.passDecision == both.decisions.first)
        let plainDebug = try await PosePipeline.debugReport(videoAt: url, candidateSource: MirrorScene.source([lifter]))
        #expect(plainDebug.passDecision == nil)
    }
}

/// Mirror pass: plain sets keep the exact v1 bytes (older builds still read them; history storage unchanged).
@Suite("CandidateSetCodec: plain stays v1")
struct CandidateSetCodecPlainV1Tests {
    private var goldenSet: CandidateSet {
        func person(_ joints: [(SquatCore.Joint, Double, Double, Double)]) -> PersonDetection {
            PersonDetection(joints: Dictionary(uniqueKeysWithValues: joints.map { ($0.0, Keypoint(x: $0.1, y: $0.2, confidence: $0.3)) }))
        }
        return CandidateSet(
            times: [0, 0.5, 0.75],
            candidates: [
                [person([(.leftHip, 0.25, 0.5, 0.875), (.rightHip, 0.3125, 0.4375, 0.5)]),
                 person([(.nose, 0.75, 0.125, 1), (.rightAnkle, 0.625, 0.0625, 0.25)])],
                [],
                [person([(.leftKnee, 0.5, 0.5, 0.25)])],
            ],
            imageAspectRatio: 0.5625, originalStartTime: 12.25)
    }

    @Test func aPlainSetIsWrittenAsTheCommittedV1Bytes() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/golden_v1.sqdc")
        let golden = try Data(contentsOf: url)
        let data = try CandidateSetCodec.encode(goldenSet)
        #expect(data[4] == 1 && data[5] == 0)
        #expect(data == golden)
    }

    @Test func aPlainSetWithACompanionIsUnencodable() {
        var s = goldenSet
        s.plainCandidates = s.candidates
        #expect(throws: CandidateSetCodecError.unencodable) { try CandidateSetCodec.encode(s) }
    }
}

/// T6: each pass is scored on the SAME person (the plain lifter and its co-located counterpart in the other pass),
/// not on each pass's own strongest squatter. Selections here have real per-frame anchors.
@Suite("PassDecision: same person")
struct PassDecisionSamePersonTests {
    struct T {
        var id: TrackID
        var x: Double
        var frames: Range<Int>
        var coverage: Double
        var motion: Double
        var y: Double = 0.5
    }

    private func selection(_ status: SubjectSelection.Status, _ tracks: [T], auto: TrackID? = nil,
                           aspect: Double = 1.5) -> SubjectSelection {
        var scores: [TrackID: TrackScore] = [:]
        let built = tracks.map { t -> SubjectTrack in
            scores[t.id] = TrackScore(frames: t.frames.count, validCoverage: t.coverage, squatMotion: t.motion,
                                      score: t.motion, eligible: status != .none)
            let detections = Dictionary(uniqueKeysWithValues: t.frames.map { ($0, MirrorScene.person(t.x, hipY: t.y)) })
            return SubjectTrack(id: t.id, detections: detections, boxes: [:])
        }
        return SubjectSelection(tracks: built, scores: scores, autoChoice: auto, status: status, imageAspectRatio: aspect)
    }

    // (1) The same person leads by more than the margin although mirrored's own strongest squatter (B) leads by less.
    @Test func theSamePersonsLeadDecidesNotTheMirroredPassOwnStrongestSquatter() {
        let plain = selection(.ambiguous, [T(id: 7, x: 0.3, frames: 0..<20, coverage: 0.20, motion: 1.0)])
        let mirrored = selection(.ambiguous, [
            T(id: 0, x: 0.8, frames: 0..<100, coverage: 0.25, motion: 1.5),  // B: mirrored's own lifter, lead 0.05
            T(id: 1, x: 0.3, frames: 0..<100, coverage: 0.90, motion: 1.0),  // A, the plain lifter's counterpart
        ])
        #expect(PassChooser.lifter(of: mirrored) == 0, "setup: mirrored's own strongest squatter is B")
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.chosen == .mirrored)
        #expect(d.reason == .mirroredLeads)
        #expect(d.plain.coverage == 0.20)
        #expect(d.mirrored.coverage == 0.90)
        #expect(d.matchedFrames == 20)
        // (8) each side's lifter is its own track id for the same person.
        #expect(d.plain.lifter == 7)
        #expect(d.mirrored.lifter == 1)
    }

    // (2) The same person's lead is under the margin although mirrored's own strongest squatter has a big one.
    @Test func aSamePersonLeadUnderTheMarginKeepsPlain() {
        let plain = selection(.ambiguous, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.50, motion: 1.0)])
        let mirrored = selection(.ambiguous, [
            T(id: 0, x: 0.8, frames: 0..<100, coverage: 0.95, motion: 1.5),
            T(id: 1, x: 0.3, frames: 0..<100, coverage: 0.55, motion: 1.0),
        ])
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.chosen == .plain)
        #expect(d.reason == .withinMargin)
        #expect(d.mirrored.coverage == 0.55)
        #expect(d.mirrored.lifter == 1)
    }

    // (3) No plain lifter: the mirrored lifter is the base, the counterpart is searched in plain.
    @Test func withoutAPlainLifterTheMirroredLifterIsTheBase() {
        let plain = selection(.none, [
            T(id: 3, x: 0.3, frames: 0..<40, coverage: 0.30, motion: 0.0),  // the same person, never squat-like
            T(id: 4, x: 0.8, frames: 0..<100, coverage: 1.00, motion: 0.0),
        ])
        let mirrored = selection(.chosen, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.90, motion: 1.0)], auto: 0)
        #expect(PassChooser.lifter(of: plain) == nil, "setup")
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.plain.lifter == 3)
        #expect(d.plain.coverage == 0.30)
        #expect(d.mirrored.lifter == 0)
        #expect(d.mirrored.coverage == 0.90)
        #expect(d.matchedFrames == 40)
        #expect(d.chosen == .mirrored)
    }

    // (4)
    @Test func withNoLifterInEitherPassBothScoresAreZero() {
        let plain = selection(.none, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.9, motion: 0.0)])
        let mirrored = selection(.none, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 1.0, motion: 0.0)])
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.plain.coverage == 0 && d.mirrored.coverage == 0)
        #expect(d.plain.lifter == nil && d.mirrored.lifter == nil)
        #expect(d.matchedFrames == 0)
        #expect(d.chosen == .plain)
    }

    // (5)
    @Test func noCoLocatedFrameMeansNoCounterpartAndScoreZero() {
        let plain = selection(.chosen, [T(id: 0, x: 0.3, frames: 0..<50, coverage: 0.50, motion: 1.0)], auto: 0)
        // Same place but different frames, and a different place on the same frames.
        let mirrored = selection(.chosen, [
            T(id: 0, x: 0.3, frames: 50..<100, coverage: 0.95, motion: 1.0),
            T(id: 1, x: 0.8, frames: 0..<50, coverage: 0.95, motion: 1.0),
        ], auto: 0)
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.mirrored.lifter == nil)
        #expect(d.mirrored.coverage == 0)
        #expect(d.plain.lifter == 0 && d.plain.coverage == 0.50, "the base keeps its own score")
        #expect(d.matchedFrames == 0)
        #expect(d.chosen == .plain)
    }

    @Test func theTolerenceIsAspectCorrectedAndInclusiveOfNearFrames() {
        let plain = selection(.chosen, [T(id: 0, x: 0.30, frames: 0..<10, coverage: 0.2, motion: 1.0)], auto: 0)
        // dx 0.08: aspect 1.5 gives 0.12 > 0.1 (no match); aspect 1 gives 0.08 (match).
        let near = [T(id: 0, x: 0.38, frames: 0..<10, coverage: 0.9, motion: 1.0)]
        #expect(PassChooser.decide(plain: plain, mirrored: selection(.chosen, near, auto: 0, aspect: 1.5)).matchedFrames == 0)
        let flat = selection(.chosen, [T(id: 0, x: 0.30, frames: 0..<10, coverage: 0.2, motion: 1.0)], auto: 0, aspect: 1)
        #expect(PassChooser.decide(plain: flat, mirrored: selection(.chosen, near, auto: 0, aspect: 1)).matchedFrames == 10)
        // Non-finite aspect counts as 1.
        let nan = selection(.chosen, [T(id: 0, x: 0.30, frames: 0..<10, coverage: 0.2, motion: 1.0)], auto: 0, aspect: .nan)
        #expect(PassChooser.decide(plain: nan, mirrored: selection(.chosen, near, auto: 0, aspect: .nan)).matchedFrames == 10)
    }

    // (6)
    @Test func aTieOnCoLocatedFramesGoesToTheLowerID() {
        let plain = selection(.ambiguous, [T(id: 0, x: 0.3, frames: 0..<10, coverage: 0.2, motion: 1.0)])
        let mirrored = selection(.ambiguous, [
            T(id: 5, x: 0.3, frames: 0..<10, coverage: 0.95, motion: 1.0),
            T(id: 2, x: 0.3, frames: 0..<10, coverage: 0.60, motion: 1.0),
            T(id: 9, x: 0.3, frames: 0..<4, coverage: 0.99, motion: 1.0),
        ])
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.mirrored.lifter == 2)
        #expect(d.mirrored.coverage == 0.60)
        #expect(d.matchedFrames == 10)
    }

    @Test func theCounterpartIsTheTrackWithTheMostCoLocatedFrames() {
        let plain = selection(.ambiguous, [T(id: 0, x: 0.3, frames: 0..<30, coverage: 0.2, motion: 1.0)])
        let mirrored = selection(.ambiguous, [
            T(id: 1, x: 0.3, frames: 0..<10, coverage: 0.99, motion: 1.0),
            T(id: 2, x: 0.3, frames: 10..<30, coverage: 0.60, motion: 1.0),
        ])
        let d = PassChooser.decide(plain: plain, mirrored: mirrored)
        #expect(d.mirrored.lifter == 2)
        #expect(d.matchedFrames == 20)
    }

    // (7) The status guard still uses each pass's own status.
    @Test func theStatusGuardStillBlocksChosenToAmbiguousAndAmbiguousToNone() {
        let chosen = selection(.chosen, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.2, motion: 1.0)], auto: 0)
        let ambiguous = selection(.ambiguous, [
            T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.9, motion: 1.0),
            T(id: 1, x: 0.8, frames: 0..<100, coverage: 0.9, motion: 1.0),
        ])
        let a = PassChooser.decide(plain: chosen, mirrored: ambiguous)
        #expect(a.mirrored.coverage == 0.9)
        #expect(a.reason == .statusGuard)
        #expect(a.chosen == .plain)

        let plainAmbiguous = selection(.ambiguous, [
            T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.2, motion: 1.0),
            T(id: 1, x: 0.8, frames: 0..<100, coverage: 0.2, motion: 0.9),
        ])
        let none = selection(.none, [T(id: 0, x: 0.3, frames: 0..<100, coverage: 0.9, motion: 1.0)])
        let b = PassChooser.decide(plain: plainAmbiguous, mirrored: none)
        #expect(b.reason == .statusGuard)
        let c = PassChooser.decide(plain: selection(.none, []), mirrored: none)
        #expect(c.reason == .statusGuard, "a mirrored .none never wins")
    }
}
