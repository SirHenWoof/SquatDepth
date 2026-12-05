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

    // MARK: Front view policy

    @Test func frontViewSuppressesEveryBadgeAndChangesSummary() {
        let p = present(
            [Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain, angle: nil)],
            warnings: [.frontViewSuspected])
        #expect(p.summary == "Depth not measurable")
        #expect(p.banners.first?.kind == .frontView)
        #expect(p.banners.first?.message == "This looks filmed from the front or back. Squat depth can't be measured from that angle. Film from the side or at 45 degrees.")
        #expect(p.rows.count == 3)
        for row in p.rows {
            #expect(!row.showsVerdictBadge)
            #expect(row.verdictSymbol == nil)
            #expect(row.verdictLabel == "Depth can't be judged from this angle")
            #expect(row.isDimmed)
            #expect(row.uncertainReason == nil)
            for word in ["Depth met", "Above parallel", "Couldn't tell"] {
                #expect(!row.accessibilityLabel.contains(word), "leaks '\(word)'")
            }
        }
        for line in ["reps:", "depth met", "above parallel"] { #expect(!p.summary.contains(line)) }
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
        #expect(ambiguous.banners.first?.message == "Several people are in the frame and we can't tell who's lifting. Try a clip with only the lifter in view. Choosing a person will come in a later version.")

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
