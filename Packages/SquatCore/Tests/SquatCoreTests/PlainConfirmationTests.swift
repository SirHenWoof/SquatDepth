import Testing
@testable import SquatCore

@Suite("PlainConfirmation.reconcile")
struct PlainConfirmationTests {
    private func rep(
        _ v: DepthVerdict, bottom: Double, duration: Double = 2.0,
        angle: Double? = 80, confidence: Double = 0.9, depthTime: Double? = nil,
        reason: RepUncertaintyReason? = nil
    ) -> RepResult {
        RepResult(verdict: v, minHipKneeAnkleAngleDegrees: angle, bottomTime: bottom,
                  duration: duration, confidence: confidence, depthTime: depthTime,
                  uncertaintyReason: reason)
    }

    private func result(_ reps: [RepResult], warnings: [AnalysisWarning] = [], side: Side? = .left) -> AnalysisResult {
        AnalysisResult(reps: reps, warnings: warnings, sideUsed: side)
    }

    @Test func mirroredFailConfirmedByPlainFailStays() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5)]), plain: result([rep(.fail, bottom: 5.1)]))
        #expect(out.reps[0].verdict == .fail)
        #expect(out.reps[0].uncertaintyReason == nil)
    }

    @Test func mirroredFailWithPlainPassBecomesHidden() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5)]), plain: result([rep(.pass, bottom: 5)]))
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func mirroredFailWithPlainUncertainBecomesHidden() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5)]), plain: result([rep(.uncertain, bottom: 5)]))
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func mirroredFailWithNoMatchBecomesHidden() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5)]), plain: result([rep(.fail, bottom: 20)]))
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func mirroredPassKeptEvenWhenPlainFails() {
        let chosen = result([rep(.pass, bottom: 5, depthTime: 4.9)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: result([rep(.fail, bottom: 5)]))
        #expect(out == chosen)
    }

    @Test func mirroredPassKeptWithEmptyPlain() {
        let chosen = result([rep(.pass, bottom: 5)])
        #expect(PlainConfirmation.reconcile(chosen: chosen, plain: result([])) == chosen)
    }

    @Test func mirroredUncertainUntouchedAndKeepsNilReason() {
        let chosen = result([rep(.uncertain, bottom: 5)])
        for plainVerdict in [DepthVerdict.pass, .fail, .uncertain] {
            let out = PlainConfirmation.reconcile(chosen: chosen, plain: result([rep(plainVerdict, bottom: 5)]))
            #expect(out == chosen)
            #expect(out.reps[0].uncertaintyReason == nil)
        }
    }

    @Test func mirroredUncertainKeepsExistingReason() {
        let chosen = result([rep(.uncertain, bottom: 5, reason: .hipMayBeHidden)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: result([rep(.pass, bottom: 5)]))
        #expect(out == chosen)
    }

    @Test func otherFieldsPreserved() {
        let chosen = result(
            [rep(.fail, bottom: 5, duration: 2.5, angle: 97.5, confidence: 0.77, depthTime: 4.8)],
            warnings: [.frontViewSuspected, .lowOverallConfidence], side: .right)
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: result([rep(.pass, bottom: 5)]))
        var expected = chosen
        expected.reps[0].verdict = .uncertain
        expected.reps[0].uncertaintyReason = .hipMayBeHidden
        #expect(out == expected)
        #expect(out.warnings == [.frontViewSuspected, .lowOverallConfidence])
        #expect(out.sideUsed == .right)
        #expect(out.reps[0].depthTime == 4.8)
        #expect(out.reps[0].minHipKneeAnkleAngleDegrees == 97.5)
        #expect(out.reps[0].bottomTime == 5)
        #expect(out.reps[0].duration == 2.5)
        #expect(out.reps[0].confidence == 0.77)
    }

    // Tolerance is max(0.5 s, 0.25 x chosen rep duration).

    @Test func baseToleranceAtEdgeMatches() {
        // duration 1.0 -> 0.25 < 0.5, so tolerance 0.5.
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5, duration: 1.0)]),
            plain: result([rep(.fail, bottom: 5.5, duration: 1.0)]))
        #expect(out.reps[0].verdict == .fail)
    }

    @Test func baseToleranceJustOverDoesNotMatch() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 5, duration: 1.0)]),
            plain: result([rep(.fail, bottom: 5.51, duration: 1.0)]))
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func durationScaledToleranceAtEdgeMatches() {
        // duration 4.0 -> tolerance 1.0; plain before the chosen bottom.
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 10, duration: 4.0)]),
            plain: result([rep(.fail, bottom: 9.0, duration: 4.0)]))
        #expect(out.reps[0].verdict == .fail)
    }

    @Test func durationScaledToleranceJustOverDoesNotMatch() {
        let out = PlainConfirmation.reconcile(
            chosen: result([rep(.fail, bottom: 10, duration: 4.0)]),
            plain: result([rep(.fail, bottom: 8.99, duration: 4.0)]))
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func twoNearbyRepsEachMatchTheirOwnPlainRep() {
        // Bottoms 1.2 s apart; each chosen rep is within tolerance of both plain reps,
        // but the closest must win: first plain fail, second plain pass.
        let chosen = result([rep(.fail, bottom: 10.0, duration: 2.0), rep(.fail, bottom: 11.2, duration: 2.0)])
        let plain = result([rep(.fail, bottom: 10.1, duration: 2.0), rep(.pass, bottom: 11.1, duration: 2.0)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: plain)
        #expect(out.reps[0].verdict == .fail)
        #expect(out.reps[0].uncertaintyReason == nil)
        #expect(out.reps[1].verdict == .uncertain)
        #expect(out.reps[1].uncertaintyReason == .hipMayBeHidden)
    }

    @Test func twoNearbyRepsClosestWinsReversed() {
        let chosen = result([rep(.fail, bottom: 10.0, duration: 2.0), rep(.fail, bottom: 11.2, duration: 2.0)])
        let plain = result([rep(.pass, bottom: 10.1, duration: 2.0), rep(.fail, bottom: 11.1, duration: 2.0)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: plain)
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
        #expect(out.reps[1].verdict == .fail)
    }

    /// Equidistant plain reps (10.0 - 9.75 == 10.25 - 10.0, exact in Double): the earlier one (in time order, as the
    /// analyzer returns them) wins, so the chosen fail follows the earlier plain pass and is not confirmed.
    @Test func equidistantPlainRepsEarlierWins() {
        let chosen = result([rep(.fail, bottom: 10.0, duration: 1.0)])
        let plain = result([rep(.pass, bottom: 9.75, duration: 1.0), rep(.fail, bottom: 10.25, duration: 1.0)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: plain)
        #expect(out.reps[0].verdict == .uncertain)
        #expect(out.reps[0].uncertaintyReason == .hipMayBeHidden)
    }

    /// Plain reps are not consumed: one plain fail within tolerance of two chosen fails confirms both.
    @Test func onePlainFailConfirmsTwoNearbyChosenFails() {
        let chosen = result([rep(.fail, bottom: 10.0, duration: 2.0), rep(.fail, bottom: 10.5, duration: 2.0)])
        let plain = result([rep(.fail, bottom: 10.25, duration: 2.0)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: plain)
        #expect(out.reps.map(\.verdict) == [.fail, .fail])
        #expect(out.reps.allSatisfy { $0.uncertaintyReason == nil })
    }

    @Test func emptyPlainDowngradesEveryFailOnly() {
        let chosen = result([rep(.fail, bottom: 3), rep(.pass, bottom: 8), rep(.uncertain, bottom: 13)])
        let out = PlainConfirmation.reconcile(chosen: chosen, plain: result([], side: nil))
        #expect(out.reps.map(\.verdict) == [.uncertain, .pass, .uncertain])
        #expect(out.reps.map(\.uncertaintyReason) == [.hipMayBeHidden, nil, nil])
    }

    @Test func emptyChosenStaysEmpty() {
        let out = PlainConfirmation.reconcile(chosen: result([]), plain: result([rep(.fail, bottom: 1)]))
        #expect(out.reps.isEmpty)
    }
}
