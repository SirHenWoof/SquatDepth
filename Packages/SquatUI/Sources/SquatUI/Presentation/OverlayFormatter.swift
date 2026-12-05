import Foundation

// All wording comes from `Copy`.

/// Pure mapping from `OverlayTimeline` to `OverlayPresentation`.
enum OverlayFormatter {
    /// - Parameters:
    ///   - timeline: The built overlay (markers, `verdictsSuppressed`).
    ///   - topOfKneeOffset: `session.analyzerConfiguration.topOfKneeOffset` (chooses the knee-line label).
    /// When `timeline.verdictsSuppressed`: every marker uses `Copy.symbolNotJudged` and `Copy.depthNotJudged`,
    /// no verdict text, uncertain reason or verdict symbol appears in any string, and the line labels and
    /// legend are nil (the lines are hidden).
    static func present(_ timeline: OverlayTimeline, topOfKneeOffset: Double) -> OverlayPresentation {
        let suppressed = timeline.verdictsSuppressed
        let markers = timeline.markers.map { m in
            // Belt and braces: a suppressed timeline never shows a verdict, whatever the marker kind says.
            let kind: RepMarker.Kind = suppressed ? .notJudged : m.kind
            let accessibility = [
                Copy.repLabel(m.repNumber), verdictText(for: kind), Copy.bottomTime(ResultsFormatter.formatTime(m.bottomTime)),
            ].joined(separator: ", ")
            return OverlayPresentation.Marker(
                repNumber: m.repNumber, kind: kind, bottomTime: m.bottomTime, symbol: symbol(for: kind),
                label: Copy.repLabel(m.repNumber), accessibilityLabel: accessibility)
        }
        return OverlayPresentation(
            markers: markers,
            kneeLineLabel: suppressed ? nil : kneeLineLabel(topOfKneeOffset: topOfKneeOffset),
            hipLineLabel: suppressed ? nil : Copy.hipLineLabel,
            legend: !suppressed && topOfKneeOffset == 0 ? Copy.overlayLegend : nil,
            noMeasurementText: Copy.noMeasurementChip)
    }

    /// `.depthMet -> Copy.symbolPass`, `.aboveParallel -> Copy.symbolFail`, `.couldntTell -> Copy.symbolUncertain`,
    /// `.notJudged -> Copy.symbolNotJudged`.
    static func symbol(for kind: RepMarker.Kind) -> String {
        switch kind {
        case .depthMet: Copy.symbolPass
        case .aboveParallel: Copy.symbolFail
        case .couldntTell: Copy.symbolUncertain
        case .notJudged: Copy.symbolNotJudged
        }
    }

    /// `Copy.verdictPass` / `verdictFail` / `verdictUncertain` / `depthNotJudged`.
    static func verdictText(for kind: RepMarker.Kind) -> String {
        switch kind {
        case .depthMet: Copy.verdictPass
        case .aboveParallel: Copy.verdictFail
        case .couldntTell: Copy.verdictUncertain
        case .notJudged: Copy.depthNotJudged
        }
    }

    /// `Copy.kneeLineJointLabel` exactly when `topOfKneeOffset == 0`, else `Copy.kneeLineGenericLabel`.
    static func kneeLineLabel(topOfKneeOffset: Double) -> String {
        topOfKneeOffset == 0 ? Copy.kneeLineJointLabel : Copy.kneeLineGenericLabel
    }
}
