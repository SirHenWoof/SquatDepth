import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

@Suite("ResultsFormatter")
struct ResultsFormatterTests {
    func present(
        _ reps: [RepResult], warnings: [AnalysisWarning] = [], status: SubjectSelection.Status = .chosen,
        minRepConfidence: Double = 0.5
    ) -> ResultsPresentation {
        ResultsFormatter.present(
            analysis: AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left),
            selection: Fixtures.selection(status), minRepConfidence: minRepConfidence)
    }

    // MARK: Verdicts

    @Test func eachVerdictHasDistinctTextSymbolAndAccessibility() {
        let p = present([Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain)])
        #expect(p.rows.map(\.verdictLabel) == ["Depth met", "Above parallel", "Couldn't tell"])
        let symbols = p.rows.compactMap(\.verdictSymbol)
        #expect(symbols.count == 3 && Set(symbols).count == 3)
        #expect(Set(p.rows.map(\.accessibilityLabel)).count == 3)
        for row in p.rows {
            #expect(row.showsVerdictBadge)
            #expect(!row.isDimmed)
            #expect(row.accessibilityLabel.contains(row.verdictLabel))
            #expect(row.accessibilityLabel.contains("Rep \(row.repNumber)"))
        }
    }

    @Test func rowsAreNumberedFromOneInOrder() {
        let p = present([Fixtures.rep(), Fixtures.rep(), Fixtures.rep()])
        #expect(p.rows.map(\.repNumber) == [1, 2, 3])
        #expect(p.rows.map(\.id) == [1, 2, 3])
    }

    // MARK: Angle, time, duration

    @Test func angleIsWholeDegreesOrNA() throws {
        let p = present([Fixtures.rep(angle: 92.4), Fixtures.rep(angle: 92.6), Fixtures.rep(.uncertain, angle: nil)])
        try #require(p.rows.count == 3)
        #expect(p.rows[0].angleText == "Knee angle: 92\u{00B0}")
        #expect(p.rows[1].angleText == "Knee angle: 93\u{00B0}")
        #expect(p.rows[2].angleText == "Knee angle: n/a")
    }

    @Test(arguments: [
        (0.0, "0:00.0"), (1.5, "0:01.5"), (9.94, "0:09.9"), (59.9, "0:59.9"), (59.96, "1:00.0"),
        (60.0, "1:00.0"), (65.5, "1:05.5"), (125.04, "2:05.0"), (600.0, "10:00.0"), (3725.3, "62:05.3"),
        (-3.0, "0:00.0"), (Double.nan, "0:00.0"),
    ])
    func timeFormat(seconds: Double, expected: String) {
        #expect(ResultsFormatter.formatTime(seconds) == expected)
    }

    @Test func bottomTimeAndDurationText() throws {
        let p = present([Fixtures.rep(bottom: 65.5, duration: 2.44)])
        try #require(p.rows.count == 1)
        #expect(p.rows[0].bottomTimeText == "Bottom at 1:05.5")
        #expect(p.rows[0].durationText == "Duration: 2.4 s")
    }

    // MARK: Confidence

    @Test func tierBoundariesAreExactAtTheNamedThresholds() {
        #expect(ResultsFormatter.highConfidenceThreshold == 0.7)
        #expect(ResultsFormatter.mediumConfidenceThreshold == 0.4)
        let high = ResultsFormatter.highConfidenceThreshold
        let medium = ResultsFormatter.mediumConfidenceThreshold
        #expect(ResultsFormatter.tier(forConfidence: high) == .high)
        #expect(ResultsFormatter.tier(forConfidence: high.nextDown) == .medium)
        #expect(ResultsFormatter.tier(forConfidence: medium) == .medium)
        #expect(ResultsFormatter.tier(forConfidence: medium.nextDown) == .low)
        #expect(ResultsFormatter.tier(forConfidence: 1) == .high)
        #expect(ResultsFormatter.tier(forConfidence: 0) == .low)
    }

    @Test func confidenceTextShowsTierAndPercent() {
        let p = present([Fixtures.rep(confidence: 0.86), Fixtures.rep(confidence: 0.55), Fixtures.rep(.uncertain, confidence: 0.2)])
        #expect(p.rows.map(\.confidenceText) == ["Confidence: High (86%)", "Confidence: Medium (55%)", "Confidence: Low (20%)"])
        #expect(p.rows.map(\.confidenceTier) == [.high, .medium, .low])
    }

    // MARK: Summary

    @Test func summaryCountsEachVerdict() {
        let reps = [Fixtures.rep(.pass), Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain)]
        #expect(present(reps).summary == "4 reps: 2 depth met, 1 above parallel, 1 couldn't tell.")
    }

    @Test func summaryUsesSingularForOneRep() {
        #expect(present([Fixtures.rep(.fail)]).summary == "1 rep: 0 depth met, 1 above parallel, 0 couldn't tell.")
    }

    @Test func zeroRepsSaysNoSquatsAndFootnoteWithoutACount() {
        let p = present([])
        #expect(p.summary == "No squats detected.")
        #expect(p.rows.isEmpty)
        #expect(p.banners.isEmpty)
        #expect(p.footnotes.contains("Only movements with a clear knee bend are counted."))
        let footnoteDigits = p.footnotes.filter { note in note.contains { $0.isNumber } }
        #expect(footnoteDigits.isEmpty)
        #expect(!p.summary.contains { $0.isNumber })
    }

    @Test func zeroRepFootnoteAbsentWhenThereAreReps() {
        #expect(!present([Fixtures.rep()]).footnotes.contains(Copy.zeroRepFootnote))
    }

    @Test func hipCreaseNoteIsAlwaysPresent() {
        let note = "Depth is estimated from the hip joint, which approximates the hip crease. Treat results as a guide, not a judging decision."
        let cases: [ResultsPresentation] = [
            present([]), present([Fixtures.rep()]), present([Fixtures.rep()], warnings: [.frontViewSuspected]),
            present([], warnings: [.insufficientData], status: .ambiguous),
            present([Fixtures.rep()], warnings: [.lowOverallConfidence]),
        ]
        for p in cases { #expect(p.footnotes.contains(note)) }
    }

    // MARK: Front view policy (rear-view-verdicts: verdicts shown, plus a warning and a per-row caveat)

    static let frontViewWarning =
        "This looks filmed from the front or back, so these results are less reliable than from a side view. For the best results, film from the side or at 45 degrees."
    static let caveat = "Less reliable from this angle."

    var mixedReps: [RepResult] {
        [Fixtures.rep(.pass, confidence: 0.86), Fixtures.rep(.fail, confidence: 0.55),
         Fixtures.rep(.uncertain, angle: nil, confidence: 0.9), Fixtures.rep(.uncertain, angle: 100, confidence: 0.3),
         Fixtures.rep(.uncertain, angle: 100, confidence: 0.9), Fixtures.rep(.pass, bottom: 3725.3, confidence: 0.2)]
    }

    @Test func frontViewKeepsEveryBadgeAndTheNormalSummary() {
        let p = present(
            [Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain, angle: nil)],
            warnings: [.frontViewSuspected])
        #expect(p.summary == "3 reps: 1 depth met, 1 above parallel, 1 couldn't tell.")
        #expect(p.banners.map(\.kind) == [.frontView])
        #expect(p.banners.first?.message == Self.frontViewWarning)
        #expect(p.rows.map(\.verdictLabel) == ["Depth met", "Above parallel", "Couldn't tell"])
        #expect(p.rows.map(\.verdictSymbol) == [Copy.symbolPass, Copy.symbolFail, Copy.symbolUncertain])
        #expect(p.rows.map(\.uncertainReason) == [nil, nil, "Not enough joint data for this rep."])
        for row in p.rows {
            #expect(row.showsVerdictBadge, "rep \(row.repNumber)")
            #expect(!row.isDimmed, "rep \(row.repNumber)")
            #expect(row.viewCaveat == Self.caveat, "rep \(row.repNumber)")
            #expect(row.accessibilityLabel.contains(row.verdictLabel), "rep \(row.repNumber)")
        }
    }

    @Test func frontViewBannerWordingIsExactAndAWarningNotARefusal() {
        #expect(Copy.frontViewBanner == Self.frontViewWarning)
        #expect(!Copy.frontViewBanner.contains("can't be measured"))
        #expect(Copy.viewCaveat == Self.caveat)
    }

    @Test func frontViewSummaryCountsLikeASideView() {
        let reps = [Fixtures.rep(.pass), Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain)]
        #expect(present(reps, warnings: [.frontViewSuspected]).summary == "4 reps: 2 depth met, 1 above parallel, 1 couldn't tell.")
        #expect(present([Fixtures.rep(.fail)], warnings: [.frontViewSuspected]).summary
            == "1 rep: 0 depth met, 1 above parallel, 0 couldn't tell.")
        #expect(present(reps, warnings: [.frontViewSuspected, .lowOverallConfidence]).summary == present(reps).summary)
    }

    @Test func frontViewRowsEqualSideViewRowsExceptTheCaveatAndItsLabel() throws {
        let side = present(mixedReps), front = present(mixedReps, warnings: [.frontViewSuspected])
        try #require(side.rows.count == 6 && front.rows.count == 6)
        for (s, f) in zip(side.rows, front.rows) {
            #expect(f.verdictLabel == s.verdictLabel && f.verdictSymbol == s.verdictSymbol, "rep \(f.repNumber)")
            #expect(f.showsVerdictBadge == s.showsVerdictBadge && f.isDimmed == s.isDimmed, "rep \(f.repNumber)")
            #expect(f.uncertainReason == s.uncertainReason, "rep \(f.repNumber)")
            #expect(f.angleText == s.angleText && f.bottomTimeText == s.bottomTimeText && f.durationText == s.durationText)
            #expect(f.confidenceTier == s.confidenceTier && f.confidenceText == s.confidenceText,
                    "rep \(f.repNumber): confidence shown as measured, not lowered")
            #expect(s.viewCaveat == nil)
            #expect(f.viewCaveat == Self.caveat)
        }
        #expect(front.rows.map(\.confidenceText).first == "Confidence: High (86%)")
    }

    @Test func accessibilityLabelOrderIsRepVerdictCaveatReasonThenDetails() throws {
        let side = present(mixedReps), front = present(mixedReps, warnings: [.frontViewSuspected])
        try #require(side.rows.count == 6 && front.rows.count == 6)
        for (s, f) in zip(side.rows, front.rows) {
            let details = [f.angleText, f.bottomTimeText, f.durationText, f.confidenceText]
            let sideWant = ([Copy.repLabel(s.repNumber), s.verdictLabel, s.uncertainReason].compactMap { $0 } + details)
                .joined(separator: ", ")
            let frontWant = ([Copy.repLabel(f.repNumber), f.verdictLabel, Self.caveat, f.uncertainReason].compactMap { $0 } + details)
                .joined(separator: ", ")
            #expect(s.accessibilityLabel == sideWant, "side rep \(s.repNumber)")
            #expect(f.accessibilityLabel == frontWant, "front rep \(f.repNumber)")
        }
        #expect(front.rows[0].accessibilityLabel
            == "Rep 1, Depth met, Less reliable from this angle., Knee angle: 92\u{00B0}, Bottom at 0:01.5, Duration: 2.4 s, Confidence: High (86%)")
    }

    @Test func sideViewRowsHaveNoCaveatWhateverTheOtherWarnings() {
        for warnings in [[], [AnalysisWarning.lowOverallConfidence], [.lowOverallConfidence, .insufficientData]] {
            let p = present(mixedReps, warnings: warnings)
            #expect(p.rows.allSatisfy { $0.viewCaveat == nil }, "\(warnings)")
            #expect(p.rows.allSatisfy { !$0.accessibilityLabel.contains(Self.caveat) }, "\(warnings)")
            #expect(!p.banners.contains { $0.kind == .frontView })
        }
    }

    @Test func frontViewWithZeroRepsStillSaysNoSquatsWithTheFootnoteAndTheWarning() {
        let p = present([], warnings: [.frontViewSuspected])
        #expect(p.summary == "No squats detected.")
        #expect(p.rows.isEmpty)
        #expect(p.banners.map(\.kind) == [.frontView])
        #expect(p.footnotes.contains(Copy.zeroRepFootnote) && p.footnotes.contains(Copy.hipCreaseNote))
        #expect(!p.footnotes.contains { note in note.contains { $0.isNumber } })
    }

    @Test func retiredFrontViewWordingIsGoneFromCopy() {
        // The old refusal strings must not linger for a later change to pick up again.
        for retired in ["Depth not measurable", "Depth can't be judged from this angle", "Squat depth can't be measured"] {
            #expect(!CopySource.text.contains(retired), "Copy.swift still contains '\(retired)'")
        }
        #expect(!CopySource.text.isEmpty, "harness: Copy.swift was read")
    }

    @Test func frontViewStillShowsAngleTimeAndDuration() throws {
        let p = present([Fixtures.rep(.pass, angle: 88, bottom: 3.2, duration: 1.8)], warnings: [.frontViewSuspected])
        try #require(p.rows.count == 1)
        #expect(p.rows[0].angleText == "Knee angle: 88\u{00B0}")
        #expect(p.rows[0].bottomTimeText == "Bottom at 0:03.2")
        #expect(p.rows[0].durationText == "Duration: 1.8 s")
    }

    // MARK: Other banners

    @Test func lowOverallConfidenceBannerKeepsVerdicts() {
        let p = present([Fixtures.rep(.pass), Fixtures.rep(.fail)], warnings: [.lowOverallConfidence])
        #expect(p.banners.map(\.kind) == [.lowConfidence])
        #expect(p.banners.first?.message == "The app had trouble seeing your joints, so results may be unreliable.")
        #expect(p.rows.map(\.verdictLabel) == ["Depth met", "Above parallel"])
        #expect(p.rows.allSatisfy { $0.showsVerdictBadge && !$0.isDimmed })
        #expect(p.summary == "2 reps: 1 depth met, 1 above parallel, 0 couldn't tell.")
    }

    @Test func frontViewBannerComesBeforeLowConfidence() {
        let p = present([Fixtures.rep()], warnings: [.lowOverallConfidence, .frontViewSuspected])
        #expect(p.banners.map(\.kind) == [.frontView, .lowConfidence])
    }

    @Test func insufficientDataMessageDependsOnSelectionStatus() {
        let ambiguous = present([], warnings: [.insufficientData], status: .ambiguous)
        #expect(ambiguous.banners.map(\.kind) == [.ambiguousSubject])
        // M5 P6: this selection has no pickable tracks, so "Change person" is not offered and the banner must not
        // point at it (the picker version is pinned in ResultsFormatterPersonChoiceTests).
        #expect(ambiguous.banners.first?.message == Copy.ambiguousBannerNoChoice)
        #expect(!ambiguous.canChangePerson)

        let none = present([], warnings: [.insufficientData], status: .none)
        #expect(none.banners.map(\.kind) == [.noSubject])
        #expect(none.banners.first?.message == "We couldn't find a person squatting.")

        let chosen = present([], warnings: [.insufficientData], status: .chosen)
        #expect(chosen.banners.map(\.kind) == [.untrackable])
        #expect(chosen.banners.first?.message == "We couldn't track your legs well enough to measure.")
    }

    @Test func noInsufficientDataWarningMeansNoSelectionBanner() {
        for status in [SubjectSelection.Status.ambiguous, .none, .chosen] {
            #expect(present([Fixtures.rep()], status: status).banners.isEmpty, "\(status)")
        }
    }

    // MARK: Uncertain reasons

    @Test func uncertainReasonDistinguishesMissingDataLowConfidenceAndNearKneeLine() throws {
        let p = present([
            Fixtures.rep(.uncertain, angle: nil, confidence: 0.9),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.3),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.9),
        ])
        try #require(p.rows.count == 3)
        #expect(p.rows[0].uncertainReason == "Not enough joint data for this rep.")
        #expect(p.rows[1].uncertainReason == "Low confidence in the joint positions.")
        #expect(p.rows[2].uncertainReason == "Hip is very close to the knee line.")
    }

    @Test func reasonUsesTheInjectedMinRepConfidence() throws {
        let reps = [Fixtures.rep(.uncertain, angle: 100, confidence: 0.6)]
        let lenient = present(reps, minRepConfidence: 0.5)
        let strict = present(reps, minRepConfidence: 0.7)
        try #require(lenient.rows.count == 1 && strict.rows.count == 1)
        #expect(lenient.rows[0].uncertainReason == "Hip is very close to the knee line.")
        #expect(strict.rows[0].uncertainReason == "Low confidence in the joint positions.")
    }

    @Test func passAndFailRowsHaveNoReason() {
        let p = present([Fixtures.rep(.pass), Fixtures.rep(.fail)])
        #expect(p.rows.allSatisfy { $0.uncertainReason == nil })
    }

    // MARK: Hidden-hip reason (T4)

    static let hiddenHipText =
        "Your hip may have been hidden at the bottom of this rep, so it couldn't be confirmed. Try filming from the other side or further back."

    @Test func hiddenHipCopyIsThePinnedAmericanText() {
        #expect(Copy.reasonHipMayBeHidden == Self.hiddenHipText)
    }

    @Test func reconciledUncertainRepShowsTheHiddenHipReason() throws {
        let p = present([Fixtures.rep(.uncertain, reason: .hipMayBeHidden)])
        try #require(p.rows.count == 1)
        #expect(p.rows[0].uncertainReason == Self.hiddenHipText)
        #expect(p.rows[0].verdictLabel == Copy.verdictUncertain)
    }

    @Test func hiddenHipReasonBeatsMissingDataLowConfidenceAndNearKneeLine() throws {
        let p = present([
            Fixtures.rep(.uncertain, angle: nil, confidence: 0.9, reason: .hipMayBeHidden),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.3, reason: .hipMayBeHidden),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.9, reason: .hipMayBeHidden),
            Fixtures.rep(.uncertain, angle: nil, confidence: 0.3, reason: .hipMayBeHidden),
        ])
        try #require(p.rows.count == 4)
        for row in p.rows { #expect(row.uncertainReason == Self.hiddenHipText, "rep \(row.repNumber)") }
    }

    @Test func normalUncertainRepsAreUnchangedByTheNewReason() throws {
        let p = present([
            Fixtures.rep(.uncertain, angle: nil, confidence: 0.9),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.3),
            Fixtures.rep(.uncertain, angle: 100, confidence: 0.9),
        ])
        #expect(p.rows.map(\.uncertainReason) == [
            "Not enough joint data for this rep.", "Low confidence in the joint positions.",
            "Hip is very close to the knee line.",
        ])
    }

    @Test func frontViewCaveatStillAppearsWithTheHiddenHipReason() throws {
        let p = present([Fixtures.rep(.uncertain, reason: .hipMayBeHidden)], warnings: [.frontViewSuspected])
        try #require(p.rows.count == 1)
        #expect(p.rows[0].viewCaveat == Self.caveat)
        #expect(p.rows[0].uncertainReason == Self.hiddenHipText)
    }

    @Test func hiddenHipAccessibilityOrderIsRepVerdictCaveatReasonThenDetails() throws {
        let rep = Fixtures.rep(.uncertain, reason: .hipMayBeHidden)
        let side = present([rep]).rows[0], front = present([rep], warnings: [.frontViewSuspected]).rows[0]
        let details = [side.angleText, side.bottomTimeText, side.durationText, side.confidenceText]
        #expect(side.accessibilityLabel
            == ([Copy.repLabel(1), side.verdictLabel, Self.hiddenHipText] + details).joined(separator: ", "))
        #expect(front.accessibilityLabel
            == ([Copy.repLabel(1), front.verdictLabel, Self.caveat, Self.hiddenHipText] + details).joined(separator: ", "))
    }

    @Test func hiddenHipRepCountsAsUncertainInTheSummary() {
        let p = present([Fixtures.rep(.pass), Fixtures.rep(.uncertain, reason: .hipMayBeHidden)])
        #expect(p.summary == "2 reps: 1 depth met, 0 above parallel, 1 couldn't tell.")
    }

    @Test func hiddenHipTextLivesOnlyInCopyAndPassesTheLint() throws {
        #expect(!Copy.reasonHipMayBeHidden.isEmpty)
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SquatUI")
        let formatter = try String(contentsOf: sources.appendingPathComponent("Presentation/ResultsFormatter.swift"), encoding: .utf8)
        #expect(!formatter.contains("hidden at the bottom"))
        for banned in ["colour", "favour", "metre"] { #expect(!Copy.reasonHipMayBeHidden.lowercased().contains(banned)) }
    }

    // MARK: Session convenience

    @Test func sessionOverloadMatchesExplicitOverload() {
        let analysis = AnalysisResult(reps: [Fixtures.rep(.fail)], warnings: [.lowOverallConfidence], sideUsed: .right)
        let session = Fixtures.session(analysis: analysis, status: .chosen)
        let expected = ResultsFormatter.present(
            analysis: analysis, selection: session.selection,
            minRepConfidence: session.analyzerConfiguration.minRepConfidence)
        #expect(ResultsFormatter.present(session) == expected)
        #expect(expected.rows.count == 1)
    }
}
