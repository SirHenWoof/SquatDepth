import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 4 (T7): marker kinds/times (OverlayMarkerPolicy) and overlay wording (OverlayFormatter + Copy),
// including the front-view rule (rear-view-verdicts: real verdicts, lines shown, caveat added) and the D7/D8 labels.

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
private let caveat = "Less reliable from this angle."
private let mixedKinds: [RepMarker.Kind] = [.depthMet, .aboveParallel, .couldntTell, .couldntTell, .couldntTell, .depthMet]

private func timeline(_ a: AnalysisResult, offset: Double = 0) -> OverlayTimeline {
    OverlayTimeline(
        frames: [], markers: OverlayMarkerPolicy.markers(for: a, spans: [:], timeOffset: offset), timeOffset: offset,
        viewCaveat: a.warnings.contains(.frontViewSuspected))
}

// MARK: - Policy

@Suite("Overlay markers: policy")
struct OverlayMarkerPolicyTests {
    @Test func verdictMapsToKind() {
        #expect(OverlayMarkerPolicy.kind(for: .pass) == .depthMet)
        #expect(OverlayMarkerPolicy.kind(for: .fail) == .aboveParallel)
        #expect(OverlayMarkerPolicy.kind(for: .uncertain) == .couldntTell)
    }

    @Test func oneMarkerPerRepInOrderWithKinds() throws {
        let m = OverlayMarkerPolicy.markers(for: analysis(mixedReps), spans: [:], timeOffset: 0)
        try #require(m.count == mixedReps.count)
        #expect(m.map(\.repNumber) == Array(1...mixedReps.count))
        #expect(m.map(\.kind) == [.depthMet, .aboveParallel, .couldntTell, .couldntTell, .couldntTell, .depthMet])
        #expect(m.map(\.id) == m.map(\.repNumber))
    }

    @Test func frontViewMarkersKeepTheirRealKinds() throws {
        let m = OverlayMarkerPolicy.markers(for: analysis(mixedReps, warnings: [.lowOverallConfidence, .frontViewSuspected]), spans: [:], timeOffset: 0)
        try #require(m.count == mixedReps.count)
        #expect(m.map(\.kind) == mixedKinds)
        #expect(m == OverlayMarkerPolicy.markers(for: analysis(mixedReps), spans: [:], timeOffset: 0),
                "the front-view warning does not change any marker")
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
        // `.notJudged` is unreachable under the new rule and removed: exactly the three verdict kinds remain.
        let symbols = RepMarker.Kind.allCases.map(OverlayFormatter.symbol(for:))
        #expect(symbols.count == 3, "kinds: \(RepMarker.Kind.allCases)")
        #expect(Set(symbols).count == symbols.count, "one distinct symbol per kind: \(symbols)")
        #expect(symbols.allSatisfy { !$0.isEmpty })
        #expect(Set(symbols) == Set(verdictSymbols))
        #expect(OverlayFormatter.symbol(for: .depthMet) == Copy.symbolPass)
        #expect(OverlayFormatter.symbol(for: .aboveParallel) == Copy.symbolFail)
        #expect(OverlayFormatter.symbol(for: .couldntTell) == Copy.symbolUncertain)
    }

    @Test func verdictTextPerKind() {
        #expect(OverlayFormatter.verdictText(for: .depthMet) == Copy.verdictPass)
        #expect(OverlayFormatter.verdictText(for: .aboveParallel) == Copy.verdictFail)
        #expect(OverlayFormatter.verdictText(for: .couldntTell) == Copy.verdictUncertain)
        #expect(Set(RepMarker.Kind.allCases.map(OverlayFormatter.verdictText(for:))) == Set(verdictTexts))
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
            #expect(!m.accessibilityLabel.contains(caveat), "side view: no caveat")
        }
        #expect(p.viewCaveat == nil, "side view: no caveat")
    }

    @Test func accessibilityLabelUsesThePlayerTime() throws {
        let p = OverlayFormatter.present(timeline(analysis([Fixtures.rep(.fail, bottom: 1.5)]), offset: 0.25), topOfKneeOffset: 0)
        let m = try #require(p.markers.first)
        #expect(m.accessibilityLabel == "Rep 1, Above parallel, Bottom at 0:01.8")
    }

    @Test func frontViewPresentsRealVerdictsTheLinesAndTheCaveat() throws {
        let a = analysis(mixedReps, warnings: [.frontViewSuspected])
        let p = OverlayFormatter.present(timeline(a, offset: 0.25), topOfKneeOffset: 0)
        try #require(p.markers.count == mixedReps.count)
        #expect(p.markers.map(\.kind) == mixedKinds)
        #expect(p.markers.map(\.symbol) == mixedKinds.map(OverlayFormatter.symbol(for:)))
        for m in p.markers {
            #expect(m.label == Copy.repLabel(m.repNumber))
            #expect(m.accessibilityLabel == [Copy.repLabel(m.repNumber), OverlayFormatter.verdictText(for: m.kind),
                                             Copy.bottomTime(ResultsFormatter.formatTime(m.bottomTime)), caveat].joined(separator: ", "))
            for r in uncertainReasons { #expect(!m.accessibilityLabel.contains(r), "marker labels carry no reasons") }
        }
        #expect(p.markers.first?.accessibilityLabel == "Rep 1, Depth met, Bottom at 0:01.8, Less reliable from this angle.")
        #expect(p.kneeLineLabel == Copy.kneeLineJointLabel, "lines shown in front view")
        #expect(p.hipLineLabel == Copy.hipLineLabel, "lines shown in front view")
        #expect(p.legend == Copy.overlayLegend, "offset 0: legend shown")
        #expect(p.viewCaveat == caveat)
        #expect(p.noMeasurementText == Copy.noMeasurementChip)
    }

    @Test func frontViewLegendStillOnlyWhenTheOffsetIsZeroButTheCaveatAlways() {
        let t = timeline(analysis([Fixtures.rep()], warnings: [.frontViewSuspected]))
        let zero = OverlayFormatter.present(t, topOfKneeOffset: 0)
        #expect(zero.legend == Copy.overlayLegend)
        #expect(zero.viewCaveat == caveat)
        let shifted = OverlayFormatter.present(t, topOfKneeOffset: 0.1)
        #expect(shifted.legend == nil, "the joint-centre legend is only true when the offset is 0")
        #expect(shifted.kneeLineLabel == Copy.kneeLineGenericLabel)
        #expect(shifted.hipLineLabel == Copy.hipLineLabel)
        #expect(shifted.viewCaveat == caveat, "the caveat does not depend on the offset")
    }

    @Test func caveatTimelineWithHandBuiltKindsPresentsThemUnchanged() throws {
        // The formatter no longer overrides marker kinds: a caveat timeline built BY HAND keeps every kind.
        let hand: [RepMarker] = [
            RepMarker(repNumber: 1, bottomTime: 1.5, startTime: 0.9, endTime: 2.2, kind: .depthMet),
            RepMarker(repNumber: 2, bottomTime: 4.25, startTime: nil, endTime: nil, kind: .aboveParallel),
            RepMarker(repNumber: 3, bottomTime: 7.0, startTime: 6.1, endTime: 7.9, kind: .couldntTell),
        ]
        let t = OverlayTimeline(frames: [], markers: hand, timeOffset: 0, viewCaveat: true)
        let p = OverlayFormatter.present(t, topOfKneeOffset: 0)
        try #require(p.markers.count == hand.count)
        #expect(p.markers.map(\.kind) == [.depthMet, .aboveParallel, .couldntTell])
        #expect(p.markers.map(\.symbol) == [Copy.symbolPass, Copy.symbolFail, Copy.symbolUncertain])
        #expect(p.markers.map(\.accessibilityLabel) == [
            "Rep 1, Depth met, Bottom at 0:01.5, Less reliable from this angle.",
            "Rep 2, Above parallel, Bottom at 0:04.3, Less reliable from this angle.",
            "Rep 3, Couldn't tell, Bottom at 0:07.0, Less reliable from this angle.",
        ])
        #expect(p.markers.map(\.repNumber) == [1, 2, 3])
        #expect(p.markers.map(\.bottomTime) == [1.5, 4.25, 7.0])
        #expect(p.kneeLineLabel == Copy.kneeLineJointLabel && p.hipLineLabel == Copy.hipLineLabel && p.legend == Copy.overlayLegend)
        #expect(p.viewCaveat == caveat)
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
        #expect(zero.viewCaveat == nil, "side view: no caveat")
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
