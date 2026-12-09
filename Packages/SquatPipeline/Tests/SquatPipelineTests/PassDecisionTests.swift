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
            return SubjectTrack(id: i, detections: [:], boxes: [:])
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
