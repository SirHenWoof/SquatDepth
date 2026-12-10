import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: `PassChooser` (pure; no video). Contract in PassChooser.swift and docs/mirror-pass-plan.md.
/// FAILING FIRST: the stub always returns the plain set.
@Suite("PassChooser")
struct PassChooserTests {
    private func lifter(cx: Double = 0.6, dropouts: [ClosedRange<Int>] = []) -> SyntheticCrowd.Person {
        MirrorScene.lifter(depth: MirrorScene.passDepth, cx: cx, dropouts: dropouts)
    }

    private func expectPlain(_ chosen: CandidateSet, _ plain: CandidateSet, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(chosen.pass == .plain, sourceLocation: sourceLocation)
        #expect(chosen.plainCandidates == nil, sourceLocation: sourceLocation)
        #expect(chosen == plain, sourceLocation: sourceLocation)
    }

    @Test func plainSeesTheLifterIn19PercentMirroredIn100PercentPicksMirrored() {
        let plain = MirrorScene.set([lifter(dropouts: [62...329])])  // frames 0..<62 = 18.8%
        let mirrored = MirrorScene.set([lifter()])
        let chosen = PassChooser.choose(plain: plain, mirrored: mirrored)
        #expect(chosen.pass == .mirrored)
        #expect(chosen.candidates == mirrored.candidates, "the mirrored detections are the working set")
        #expect(chosen.plainCandidates == plain.candidates, "the plain detections ride along as the companion")
        #expect(chosen.times == mirrored.times)
        #expect(chosen.imageAspectRatio == mirrored.imageAspectRatio)
        #expect(chosen.originalStartTime == mirrored.originalStartTime)
    }

    @Test func aLargeLeadWithBothPassesChosenPicksMirrored() {
        let plain = MirrorScene.set([lifter(dropouts: [165...329])])  // 50%
        let mirrored = MirrorScene.set([lifter()])
        #expect(PassChooser.choose(plain: plain, mirrored: mirrored).pass == .mirrored)
    }

    @Test func equalCoverageGoesToPlain() {
        let plain = MirrorScene.set([lifter()])
        let mirrored = MirrorScene.set([lifter()])
        expectPlain(PassChooser.choose(plain: plain, mirrored: mirrored), plain)
    }

    @Test func aLeadBelowTheMarginGoesToPlain() {
        let plain = MirrorScene.set([lifter(dropouts: [306...329])])  // 306/330 = 92.7%, lead 7.3 points < 10
        let mirrored = MirrorScene.set([lifter()])
        expectPlain(PassChooser.choose(plain: plain, mirrored: mirrored), plain)
    }

    @Test func mirroredWithLessCoverageGoesToPlain() {
        let plain = MirrorScene.set([lifter()])
        let mirrored = MirrorScene.set([lifter(dropouts: [165...329])])
        expectPlain(PassChooser.choose(plain: plain, mirrored: mirrored), plain)
    }

    @Test func plainChosenAgainstMirroredAmbiguousGoesToPlain() {
        // Plain: the lone lifter at 50%. Mirrored: full coverage, but a phantom second squatter makes it ambiguous.
        let plain = MirrorScene.set([lifter(dropouts: [165...329])])
        let mirrored = MirrorScene.set([lifter(), lifter(cx: 0.2)])
        #expect(SubjectSelection.select(from: plain).status == .chosen, "setup")
        #expect(SubjectSelection.select(from: mirrored).status == .ambiguous, "setup: the phantom must make it ambiguous")
        expectPlain(PassChooser.choose(plain: plain, mirrored: mirrored), plain)
    }

    @Test func plainChosenAgainstMirroredNoneGoesToPlain() {
        let plain = MirrorScene.set([lifter(dropouts: [165...329])])
        let mirrored = CandidateSet(
            times: plain.times, candidates: MirrorScene.nobody(), imageAspectRatio: plain.imageAspectRatio)
        expectPlain(PassChooser.choose(plain: plain, mirrored: mirrored), plain)
    }

    @Test func bothEmptyGoesToPlain() {
        let empty = CandidateSet(times: [], candidates: [], imageAspectRatio: 1.5)
        expectPlain(PassChooser.choose(plain: empty, mirrored: empty), empty)
    }

    // MARK: passScore

    @Test func passScoreIsTheLifterTracksValidCoverage() {
        let half = SubjectSelection.select(from: MirrorScene.set([lifter(dropouts: [165...329])]))
        #expect(abs(PassChooser.passScore(of: half) - 0.5) < 0.01)
        let full = SubjectSelection.select(from: MirrorScene.set([lifter()]))
        #expect(abs(PassChooser.passScore(of: full) - 1.0) < 0.01)
    }

    @Test func passScoreIsZeroWithoutALifter() {
        #expect(PassChooser.passScore(of: .empty) == 0)
        let ambiguous = SubjectSelection.select(from: MirrorScene.set([
            MirrorScene.lifter(depth: MirrorScene.passDepth), MirrorScene.lifter(depth: MirrorScene.passDepth, cx: 0.2),
        ]))
        // Ambiguous with two equal squatters: the top-squatMotion pickable track still counts (>= minSquatMotion).
        #expect(PassChooser.passScore(of: ambiguous) > 0.9)
        let still = SubjectSelection.select(from: MirrorScene.set([.bystander(), .bystander(cx: 0.7)]))
        #expect(PassChooser.passScore(of: still) == 0, "nobody squats: no lifter, so 0")
    }
}
