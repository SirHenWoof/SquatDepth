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

    @Test func frontViewRowsSpeakTheVerdictThenTheCaveat() {
        let p = present(mixedReps, warnings: [.frontViewSuspected])
        let side = present(mixedReps)
        #expect(p.rows.count == 6)
        for (row, s) in zip(p.rows, side.rows) {
            #expect(row.showsVerdictBadge)
            #expect(row.accessibilityLabel.hasPrefix(Copy.repLabel(row.repNumber) + ", " + row.verdictLabel + ", "))
            #expect(Self.verdictTexts.contains(row.verdictLabel))
            #expect(row.verdictLabel == s.verdictLabel)
            let caveat = "Less reliable from this angle."
            #expect(row.accessibilityLabel.hasPrefix(Copy.repLabel(row.repNumber) + ", " + row.verdictLabel + ", " + caveat),
                    "caveat right after the verdict: \(row.accessibilityLabel)")
            if let reason = row.uncertainReason { #expect(row.accessibilityLabel.contains(reason)) }
            #expect(!row.accessibilityLabel.contains("Depth can't be judged"))
        }
    }

    @Test func repNumberInLabelIsNotAPrefixOfALargerNumber() {
        // "Rep 1" must not be satisfied by "Rep 10": check the delimiter after the number.
        let p = present(Array(repeating: Fixtures.rep(), count: 12))
        for row in p.rows {
            #expect(row.accessibilityLabel.hasPrefix(Copy.repLabel(row.repNumber) + ","))
        }
    }

    // MARK: Overlay markers (Milestone 4, T7): markers are separate VoiceOver elements using these labels.

    func overlay(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> OverlayPresentation {
        let analysis = AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left)
        let timeline = OverlayTimeline(
            frames: [], markers: OverlayMarkerPolicy.markers(for: analysis, spans: [:], timeOffset: 0),
            viewCaveat: warnings.contains(.frontViewSuspected))
        return OverlayFormatter.present(timeline, topOfKneeOffset: 0)
    }

    @Test func everyMarkerHasRepVerdictAndBottomTimeInOrder() {
        let p = overlay(mixedReps)
        let rows = present(mixedReps).rows
        #expect(p.markers.count == 6)
        for (m, row) in zip(p.markers, rows) {
            #expect(m.accessibilityLabel.hasPrefix(Copy.repLabel(m.repNumber) + ", "))
            #expect(m.accessibilityLabel == "\(Copy.repLabel(m.repNumber)), \(row.verdictLabel), \(row.bottomTimeText)",
                    "marker and row agree on verdict and bottom time (offset 0)")
        }
    }

    @Test func frontViewMarkersSpeakRepVerdictBottomTimeThenTheCaveat() {
        let p = overlay(mixedReps, warnings: [.frontViewSuspected])
        let rows = present(mixedReps, warnings: [.frontViewSuspected]).rows
        #expect(p.markers.count == 6)
        for (m, row) in zip(p.markers, rows) {
            #expect(m.accessibilityLabel
                == "\(Copy.repLabel(m.repNumber)), \(row.verdictLabel), \(row.bottomTimeText), Less reliable from this angle.",
                    "marker and row agree on the verdict; the caveat is appended")
            for reason in [Copy.reasonLowConfidence, Copy.reasonNearKneeLine, Copy.reasonMissingData] {
                #expect(!m.accessibilityLabel.contains(reason), "marker labels carry no reasons")
            }
        }
    }

    @Test func markerRepNumberIsNotAPrefixOfALargerNumber() {
        let p = overlay(Array(repeating: Fixtures.rep(), count: 12))
        #expect(p.markers.count == 12)
        for m in p.markers { #expect(m.accessibilityLabel.hasPrefix(Copy.repLabel(m.repNumber) + ",")) }
    }
}

// MARK: Rep timeline strip (Milestone 4, T11 -> T12): marker buttons speak the formatter's labels.

extension AccessibilityContractTests {
    static let verdictSymbols = [Copy.symbolPass, Copy.symbolFail, Copy.symbolUncertain]
    static let uncertainReasons = [Copy.reasonLowConfidence, Copy.reasonNearKneeLine, Copy.reasonMissingData]

    @MainActor @Test func stripMarkersInFrontViewCarryVerdictSymbolsAndTheCaveat() {
        let p = overlay(mixedReps, warnings: [.frontViewSuspected])
        let items = RepTimelineStrip(markers: p.markers, duration: 4000).items
        #expect(items.count == 6, "one accessible marker button per rep")
        #expect(items.map(\.symbol) == [Copy.symbolPass, Copy.symbolFail, Copy.symbolUncertain, Copy.symbolUncertain,
                                        Copy.symbolUncertain, Copy.symbolPass])
        #expect(items.map(\.accessibilityLabel) == p.markers.map(\.accessibilityLabel))
        for item in items {
            #expect(item.accessibilityLabel.hasPrefix(Copy.repLabel(item.repNumber) + ", "))
            #expect(item.accessibilityLabel.hasSuffix(", Less reliable from this angle."), "\(item.accessibilityLabel)")
            #expect(Self.verdictTexts.contains { item.accessibilityLabel.contains($0) }, "speaks a verdict")
            #expect(item.label == Copy.repLabel(item.repNumber))
            for text in Self.uncertainReasons { #expect(!item.accessibilityLabel.contains(text), "no reasons on markers") }
        }
    }

    @MainActor @Test func stripMarkersSpeakTheMarkerLabels() {
        let p = overlay(mixedReps)
        let items = RepTimelineStrip(markers: p.markers, duration: 4000).items
        #expect(items.map(\.accessibilityLabel) == p.markers.map(\.accessibilityLabel))
        #expect(items.count == 6)
    }
}
