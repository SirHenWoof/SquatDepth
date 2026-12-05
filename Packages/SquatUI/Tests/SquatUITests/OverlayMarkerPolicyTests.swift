import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 4 (T7): marker kinds/times (OverlayMarkerPolicy) and overlay wording (OverlayFormatter + Copy),
// including the front-view rule (D6: no verdict wording anywhere) and the D7/D8 labels.

private func analysis(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> AnalysisResult {
    AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left)
}

private func span(_ start: Double, _ end: Double, bottom: Double? = nil) -> RepSpan {
    RepSpan(startTime: start, bottomTime: bottom, endTime: end, startFrameIndex: 0, bottomFrameIndex: bottom == nil ? nil : 1, endFrameIndex: 2)
}

private let mixedReps: [RepResult] = [
    Fixtures.rep(.pass, bottom: 1.5), Fixtures.rep(.fail, bottom: 4.25), Fixtures.rep(.uncertain, bottom: 7.0),
    Fixtures.rep(.uncertain, angle: nil, bottom: 9.96), Fixtures.rep(.uncertain, bottom: 12, confidence: 0.1),
    Fixtures.rep(.pass, bottom: 3725.3),
]

private let verdictTexts = [Copy.verdictPass, Copy.verdictFail, Copy.verdictUncertain]
private let verdictSymbols = [Copy.symbolPass, Copy.symbolFail, Copy.symbolUncertain]
private let uncertainReasons = [Copy.reasonLowConfidence, Copy.reasonNearKneeLine, Copy.reasonMissingData]

private func timeline(_ a: AnalysisResult, offset: Double = 0) -> OverlayTimeline {
    OverlayTimeline(
        frames: [], markers: OverlayMarkerPolicy.markers(for: a, spans: [:], timeOffset: offset), timeOffset: offset,
        verdictsSuppressed: a.warnings.contains(.frontViewSuspected))
}

// MARK: - Policy

@Suite("Overlay markers: policy")
struct OverlayMarkerPolicyTests {
    @Test func verdictMapsToKind() {
        #expect(OverlayMarkerPolicy.kind(for: .pass, verdictsSuppressed: false) == .depthMet)
        #expect(OverlayMarkerPolicy.kind(for: .fail, verdictsSuppressed: false) == .aboveParallel)
        #expect(OverlayMarkerPolicy.kind(for: .uncertain, verdictsSuppressed: false) == .couldntTell)
        for v in [DepthVerdict.pass, .fail, .uncertain] {
            #expect(OverlayMarkerPolicy.kind(for: v, verdictsSuppressed: true) == .notJudged, "\(v)")
        }
    }

    @Test func oneMarkerPerRepInOrderWithKinds() throws {
        let m = OverlayMarkerPolicy.markers(for: analysis(mixedReps), spans: [:], timeOffset: 0)
        try #require(m.count == mixedReps.count)
        #expect(m.map(\.repNumber) == Array(1...mixedReps.count))
        #expect(m.map(\.kind) == [.depthMet, .aboveParallel, .couldntTell, .couldntTell, .couldntTell, .depthMet])
        #expect(m.map(\.id) == m.map(\.repNumber))
    }

    @Test func frontViewMakesEveryMarkerNotJudged() throws {
        let m = OverlayMarkerPolicy.markers(for: analysis(mixedReps, warnings: [.lowOverallConfidence, .frontViewSuspected]), spans: [:], timeOffset: 0)
        try #require(m.count == mixedReps.count)
        #expect(m.allSatisfy { $0.kind == .notJudged })
    }

    @Test func zeroRepsNoMarkers() {
        #expect(OverlayMarkerPolicy.markers(for: analysis([]), spans: [:], timeOffset: 0).isEmpty)
        #expect(OverlayMarkerPolicy.markers(for: analysis([], warnings: [.insufficientData]), spans: [0: span(1, 2)], timeOffset: 0.25).isEmpty)
        #expect(OverlayFormatter.present(timeline(analysis([])), topOfKneeOffset: 0).markers.isEmpty)
    }

    @Test(arguments: [0.0, 0.25])
    func markerTimesAreTheReportBottomAndTheSpanPlusTheOffset(offset: Double) throws {
        let reps = [Fixtures.rep(.pass, bottom: 1.5), Fixtures.rep(.fail, bottom: 4.25)]
        // RepSpan.bottomTime (key-frame rule) deliberately differs from RepResult.bottomTime: markers use the REPORT.
        let spans = [0: span(0.9, 2.2, bottom: 1.4667), 1: span(3.5, 5.0, bottom: 4.3)]
        let m = OverlayMarkerPolicy.markers(for: analysis(reps), spans: spans, timeOffset: offset)
        try #require(m.count == 2)
        #expect(m[0].bottomTime == 1.5 + offset && m[1].bottomTime == 4.25 + offset)
        #expect(m[0].startTime == 0.9 + offset && m[0].endTime == 2.2 + offset)
        #expect(m[1].startTime == 3.5 + offset && m[1].endTime == 5.0 + offset)
    }

    @Test func missingSpanLeavesStartAndEndNil() throws {
        let m = OverlayMarkerPolicy.markers(for: analysis([Fixtures.rep(), Fixtures.rep(bottom: 5)]), spans: [1: span(4, 6)], timeOffset: 0.25)
        try #require(m.count == 2)
        #expect(m[0].startTime == nil && m[0].endTime == nil)
        #expect(m[0].bottomTime == 1.75)
        #expect(m[1].startTime == 4.25 && m[1].endTime == 6.25)
    }
}

// MARK: - Formatter

@Suite("Overlay markers: formatter and copy")
struct OverlayFormatterTests {
    @Test func distinctShapeSymbolPerKind() {
        let symbols = RepMarker.Kind.allCases.map(OverlayFormatter.symbol(for:))
        #expect(symbols.count == 4)
        #expect(Set(symbols).count == 4, "one distinct symbol per kind: \(symbols)")
        #expect(symbols.allSatisfy { !$0.isEmpty })
        #expect(OverlayFormatter.symbol(for: .depthMet) == Copy.symbolPass)
        #expect(OverlayFormatter.symbol(for: .aboveParallel) == Copy.symbolFail)
        #expect(OverlayFormatter.symbol(for: .couldntTell) == Copy.symbolUncertain)
        #expect(OverlayFormatter.symbol(for: .notJudged) == Copy.symbolNotJudged)
        #expect(!verdictSymbols.contains(Copy.symbolNotJudged), "the neutral symbol is not a verdict symbol")
    }

    @Test func verdictTextPerKind() {
        #expect(OverlayFormatter.verdictText(for: .depthMet) == Copy.verdictPass)
        #expect(OverlayFormatter.verdictText(for: .aboveParallel) == Copy.verdictFail)
        #expect(OverlayFormatter.verdictText(for: .couldntTell) == Copy.verdictUncertain)
        #expect(OverlayFormatter.verdictText(for: .notJudged) == Copy.depthNotJudged)
    }

    @Test func presentedMarkersCarrySymbolLabelAndTime() throws {
        let p = OverlayFormatter.present(timeline(analysis(mixedReps), offset: 0.25), topOfKneeOffset: 0)
        try #require(p.markers.count == mixedReps.count)
        for (k, m) in p.markers.enumerated() {
            #expect(m.repNumber == k + 1)
            #expect(m.label == Copy.repLabel(k + 1))
            #expect(m.symbol == OverlayFormatter.symbol(for: m.kind))
            #expect(m.bottomTime == mixedReps[k].bottomTime + 0.25)
        }
        #expect(p.markers.map(\.kind) == [.depthMet, .aboveParallel, .couldntTell, .couldntTell, .couldntTell, .depthMet])
    }

    @Test func accessibilityLabelIsRepVerdictAndBottomTime() throws {
        let p = OverlayFormatter.present(timeline(analysis(mixedReps)), topOfKneeOffset: 0)
        try #require(p.markers.count == 6)
        #expect(p.markers[0].accessibilityLabel == "Rep 1, Depth met, Bottom at 0:01.5")
        #expect(p.markers[1].accessibilityLabel == "Rep 2, Above parallel, Bottom at 0:04.3")  // formatTime rounds 42.5 tenths up
        #expect(p.markers[2].accessibilityLabel == "Rep 3, Couldn't tell, Bottom at 0:07.0")
        #expect(p.markers[3].accessibilityLabel == "Rep 4, Couldn't tell, Bottom at 0:10.0")
        #expect(p.markers[5].accessibilityLabel == "Rep 6, Depth met, Bottom at 62:05.3")
        // Built from Copy (not literals) for every marker.
        for m in p.markers {
            let want = [Copy.repLabel(m.repNumber), OverlayFormatter.verdictText(for: m.kind),
                        Copy.bottomTime(ResultsFormatter.formatTime(m.bottomTime))].joined(separator: ", ")
            #expect(m.accessibilityLabel == want)
            for reason in uncertainReasons { #expect(!m.accessibilityLabel.contains(reason), "marker labels carry no reasons") }
        }
    }

    @Test func accessibilityLabelUsesThePlayerTime() throws {
        let p = OverlayFormatter.present(timeline(analysis([Fixtures.rep(.fail, bottom: 1.5)]), offset: 0.25), topOfKneeOffset: 0)
        let m = try #require(p.markers.first)
        #expect(m.accessibilityLabel == "Rep 1, Above parallel, Bottom at 0:01.8")
    }

    @Test func frontViewHasNoVerdictWordingReasonOrSymbolAnywhere() throws {
        let a = analysis(mixedReps, warnings: [.frontViewSuspected])
        let p = OverlayFormatter.present(timeline(a, offset: 0.25), topOfKneeOffset: 0)
        try #require(p.markers.count == mixedReps.count)
        for m in p.markers {
            #expect(m.kind == .notJudged)
            #expect(m.symbol == Copy.symbolNotJudged)
            #expect(m.accessibilityLabel == [Copy.repLabel(m.repNumber), Copy.depthNotJudged,
                                             Copy.bottomTime(ResultsFormatter.formatTime(m.bottomTime))].joined(separator: ", "))
        }
        // Every string the overlay can show or speak.
        let strings = p.markers.flatMap { [$0.label, $0.accessibilityLabel, $0.symbol] }
            + [p.kneeLineLabel, p.hipLineLabel, p.legend, p.noMeasurementText].compactMap { $0 }
        for s in strings {
            for v in verdictTexts { #expect(!s.contains(v), "'\(s)' leaks '\(v)'") }
            for r in uncertainReasons { #expect(!s.contains(r), "'\(s)' leaks a reason") }
            #expect(!verdictSymbols.contains(s), "'\(s)' is a verdict symbol")
        }
        #expect(p.kneeLineLabel == nil && p.hipLineLabel == nil && p.legend == nil, "lines hidden in front view (D6)")
        #expect(p.noMeasurementText == Copy.noMeasurementChip)
    }

    @Test func suppressedTimelineWithVerdictKindsByHandStillPresentsNoVerdict() throws {
        // The formatter's own safety net: the markers are built BY HAND with verdict kinds (not through
        // OverlayMarkerPolicy), so only `suppressed ? .notJudged : m.kind` keeps the verdicts out.
        let hand: [RepMarker] = [
            RepMarker(repNumber: 1, bottomTime: 1.5, startTime: 0.9, endTime: 2.2, kind: .depthMet),
            RepMarker(repNumber: 2, bottomTime: 4.25, startTime: nil, endTime: nil, kind: .aboveParallel),
            RepMarker(repNumber: 3, bottomTime: 7.0, startTime: 6.1, endTime: 7.9, kind: .couldntTell),
        ]
        let t = OverlayTimeline(frames: [], markers: hand, timeOffset: 0, verdictsSuppressed: true)
        let p = OverlayFormatter.present(t, topOfKneeOffset: 0)
        try #require(p.markers.count == hand.count)
        for m in p.markers {
            #expect(m.kind == .notJudged, "rep \(m.repNumber)")
            #expect(m.symbol == Copy.symbolNotJudged, "rep \(m.repNumber)")
            for s in [m.label, m.accessibilityLabel] {
                for v in verdictTexts { #expect(!s.contains(v), "'\(s)' leaks '\(v)'") }
                for r in uncertainReasons { #expect(!s.contains(r), "'\(s)' leaks a reason") }
                for sym in verdictSymbols { #expect(!s.contains(sym), "'\(s)' carries a verdict symbol") }
            }
            #expect(!verdictSymbols.contains(m.symbol))
            #expect(m.accessibilityLabel.contains(Copy.depthNotJudged))
        }
        #expect(p.markers.map(\.repNumber) == [1, 2, 3])
        #expect(p.markers.map(\.bottomTime) == [1.5, 4.25, 7.0])
        #expect(p.kneeLineLabel == nil && p.hipLineLabel == nil && p.legend == nil)
    }

    @Test func kneeLineLabelFollowsTopOfKneeOffset() {
        #expect(OverlayFormatter.kneeLineLabel(topOfKneeOffset: 0) == Copy.kneeLineJointLabel)
        for o in [0.1, -0.05, 1e-6] {
            #expect(OverlayFormatter.kneeLineLabel(topOfKneeOffset: o) == Copy.kneeLineGenericLabel, "offset \(o)")
        }
        let t = timeline(analysis([Fixtures.rep()]))
        let zero = OverlayFormatter.present(t, topOfKneeOffset: 0)
        #expect(zero.kneeLineLabel == Copy.kneeLineJointLabel)
        #expect(zero.hipLineLabel == Copy.hipLineLabel)
        #expect(zero.legend == Copy.overlayLegend)
        let shifted = OverlayFormatter.present(t, topOfKneeOffset: 0.1)
        #expect(shifted.kneeLineLabel == Copy.kneeLineGenericLabel)
        #expect(shifted.hipLineLabel == Copy.hipLineLabel)
        #expect(shifted.legend == nil, "the joint-centre legend is only true when the offset is 0")
    }

    @Test func approvedWordingLivesInCopy() {
        // D7 / D8 final wording.
        #expect(Copy.noMeasurementChip == "No measurement")
        #expect(Copy.kneeLineJointLabel == "Knee joint (model)")
        #expect(Copy.kneeLineGenericLabel == "Knee reference line")
        #expect(Copy.hipLineLabel == "Hip (approx. crease)")
        #expect(Copy.overlayLegend
            == "The line marks the centre of the knee joint as the model sees it, not the top of the knee. Depth counts as met when the hip point drops below it.")
        #expect(!Copy.overlayLegend.contains(Copy.verdictPass), "the legend does not read as a verdict")
        let p = OverlayFormatter.present(timeline(analysis([])), topOfKneeOffset: 0)
        #expect(p.noMeasurementText == Copy.noMeasurementChip)
    }
}
