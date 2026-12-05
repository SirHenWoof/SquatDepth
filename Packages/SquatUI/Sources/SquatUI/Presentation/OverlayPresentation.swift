import Foundation

/// Display-ready overlay strings and symbols; built only by `OverlayFormatter`. Views render this verbatim.
struct OverlayPresentation: Sendable, Equatable {
    /// One per `OverlayTimeline.markers` entry, same order.
    var markers: [Marker]
    /// Knee (depth) line label; nil when the lines are hidden (verdicts suppressed).
    /// `Copy.kneeLineJointLabel` when `topOfKneeOffset == 0`, else `Copy.kneeLineGenericLabel`.
    var kneeLineLabel: String?
    /// `Copy.hipLineLabel`; nil when the lines are hidden.
    var hipLineLabel: String?
    /// `Copy.overlayLegend` only when the lines are shown AND `topOfKneeOffset == 0` (its wording is about
    /// the joint centre); nil otherwise.
    var legend: String?
    /// `Copy.noMeasurementChip`, shown on hole frames.
    var noMeasurementText: String

    struct Marker: Sendable, Equatable, Identifiable {
        var repNumber: Int
        var id: Int { repNumber }
        var kind: RepMarker.Kind
        /// Player-timeline bottom (seek target), == `RepMarker.bottomTime`.
        var bottomTime: TimeInterval
        /// SF Symbol name, distinct per kind: `Copy.symbolPass` / `symbolFail` / `symbolUncertain` /
        /// `symbolNotJudged` (shape differs, not only colour).
        var symbol: String
        /// Short visible text: `Copy.repLabel(repNumber)` ("Rep 3").
        var label: String
        /// "Rep N, <verdict text or Copy.depthNotJudged>, Bottom at m:ss.s" (time = `bottomTime`, i.e. the
        /// PLAYER timeline, formatted by `ResultsFormatter.formatTime`).
        var accessibilityLabel: String

        init(repNumber: Int, kind: RepMarker.Kind, bottomTime: TimeInterval, symbol: String, label: String,
             accessibilityLabel: String) {
            self.repNumber = repNumber
            self.kind = kind
            self.bottomTime = bottomTime
            self.symbol = symbol
            self.label = label
            self.accessibilityLabel = accessibilityLabel
        }
    }

    init(markers: [Marker], kneeLineLabel: String?, hipLineLabel: String?, legend: String?, noMeasurementText: String) {
        self.markers = markers
        self.kneeLineLabel = kneeLineLabel
        self.hipLineLabel = hipLineLabel
        self.legend = legend
        self.noMeasurementText = noMeasurementText
    }
}
