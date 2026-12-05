import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// Formatter-level accessibility contract for rep rows (the views use `accessibilityLabel` verbatim).
@Suite("Accessibility contract")
struct AccessibilityContractTests {
    func present(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> ResultsPresentation {
        ResultsFormatter.present(
            analysis: AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left),
            selection: Fixtures.selection(.chosen))
    }

    var mixedReps: [RepResult] {
        [Fixtures.rep(.pass), Fixtures.rep(.fail), Fixtures.rep(.uncertain), Fixtures.rep(.uncertain, angle: nil),
         Fixtures.rep(.uncertain, confidence: 0.1), Fixtures.rep(.pass, bottom: 3725.3)]
    }

    static let verdictTexts = [Copy.verdictPass, Copy.verdictFail, Copy.verdictUncertain]

    @Test func everyShownVerdictRowHasLabelWithRepNumberAndVerdict() {
        let p = present(mixedReps)
        #expect(p.rows.count == 6)
        for row in p.rows {
            #expect(!row.accessibilityLabel.isEmpty)
            #expect(row.accessibilityLabel.contains(Copy.repLabel(row.repNumber)))
            #expect(row.accessibilityLabel.contains(row.verdictLabel))
            #expect(Self.verdictTexts.contains(row.verdictLabel))
        }
    }

    @Test func suppressedRowsHaveCantJudgeTextAndNeverPassFailText() {
        let p = present(mixedReps, warnings: [.frontViewSuspected])
        #expect(p.rows.count == 6)
        for row in p.rows {
            #expect(!row.showsVerdictBadge)
            #expect(!row.accessibilityLabel.isEmpty)
            #expect(row.accessibilityLabel.contains(Copy.repLabel(row.repNumber)))
            #expect(row.accessibilityLabel.contains(Copy.depthNotJudged))
            for text in Self.verdictTexts {
                #expect(!row.accessibilityLabel.contains(text), "leaks '\(text)'")
            }
            for reason in [Copy.reasonLowConfidence, Copy.reasonNearKneeLine, Copy.reasonMissingData] {
                #expect(!row.accessibilityLabel.contains(reason))
            }
        }
    }

    @Test func repNumberInLabelIsNotAPrefixOfALargerNumber() {
        // "Rep 1" must not be satisfied by "Rep 10": check the delimiter after the number.
        let p = present(Array(repeating: Fixtures.rep(), count: 12))
        for row in p.rows {
            #expect(row.accessibilityLabel.hasPrefix(Copy.repLabel(row.repNumber) + ","))
        }
    }
}
