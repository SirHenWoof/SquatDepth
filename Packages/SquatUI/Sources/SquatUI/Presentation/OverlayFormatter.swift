import Foundation

// All wording comes from `Copy`.

/// Pure mapping from `OverlayTimeline` to `OverlayPresentation`.
enum OverlayFormatter {
    /// - Parameters:
    ///   - timeline: The built overlay (markers, `viewCaveat`).
    ///   - topOfKneeOffset: `session.analyzerConfiguration.topOfKneeOffset` (chooses the knee-line label).
    /// Marker kinds are presented unchanged. When `timeline.viewCaveat` (front/rear view): every marker's
    /// accessibility label ends with `Copy.viewCaveat` and `viewCaveat` is `Copy.viewCaveat` (whatever the
    /// offset); the lines, labels and legend follow the same rules as a side view.
    static func present(_ timeline: OverlayTimeline, topOfKneeOffset: Double) -> OverlayPresentation {
        let caveat = timeline.viewCaveat ? Copy.viewCaveat : nil
        let markers = timeline.markers.map { m in
            let accessibility = [
                Copy.repLabel(m.repNumber), verdictText(for: m.kind),
                Copy.bottomTime(ResultsFormatter.formatTime(m.bottomTime)), caveat,
            ].compactMap { $0 }.joined(separator: ", ")
            return OverlayPresentation.Marker(
                repNumber: m.repNumber, kind: m.kind, bottomTime: m.bottomTime, symbol: symbol(for: m.kind),
                label: Copy.repLabel(m.repNumber), accessibilityLabel: accessibility)
        }
        return OverlayPresentation(
            markers: markers,
            kneeLineLabel: kneeLineLabel(topOfKneeOffset: topOfKneeOffset),
            hipLineLabel: Copy.hipLineLabel,
            legend: topOfKneeOffset == 0 ? Copy.overlayLegend : nil,
            noMeasurementText: Copy.noMeasurementChip,
            notAnalysedText: Copy.notAnalysedChip,
            viewCaveat: caveat)
    }

    /// `.depthMet -> Copy.symbolPass`, `.aboveParallel -> Copy.symbolFail`, `.couldntTell -> Copy.symbolUncertain`.
    static func symbol(for kind: RepMarker.Kind) -> String {
        switch kind {
        case .depthMet: Copy.symbolPass
        case .aboveParallel: Copy.symbolFail
        case .couldntTell: Copy.symbolUncertain
        }
    }

    /// `Copy.verdictPass` / `verdictFail` / `verdictUncertain`.
    static func verdictText(for kind: RepMarker.Kind) -> String {
        switch kind {
        case .depthMet: Copy.verdictPass
        case .aboveParallel: Copy.verdictFail
        case .couldntTell: Copy.verdictUncertain
        }
    }

    /// `Copy.kneeLineJointLabel` exactly when `topOfKneeOffset == 0`, else `Copy.kneeLineGenericLabel`.
    static func kneeLineLabel(topOfKneeOffset: Double) -> String {
        topOfKneeOffset == 0 ? Copy.kneeLineJointLabel : Copy.kneeLineGenericLabel
    }
}
