import Foundation

/// Display-ready overlay strings and symbols; built only by `OverlayFormatter`. Views render this verbatim.
struct OverlayPresentation: Sendable, Equatable {
    /// One per `OverlayTimeline.markers` entry, same order.
    var markers: [Marker]
    /// Knee (depth) line label: `Copy.kneeLineJointLabel` when `topOfKneeOffset == 0`, else
    /// `Copy.kneeLineGenericLabel` (front view too). The canvas draws a line only when its label is non-nil.
    var kneeLineLabel: String?
    /// `Copy.hipLineLabel` (front view too).
    var hipLineLabel: String?
    /// `Copy.overlayLegend` only when `topOfKneeOffset == 0` (its wording is about the joint centre); nil
    /// otherwise.
    var legend: String?
    /// `Copy.noMeasurementChip`, shown on hole frames.
    var noMeasurementText: String
    /// `Copy.notAnalysedChip`, shown on trimmed frames (outside every analysis window) in the full video.
    var notAnalysedText: String
    /// `Copy.viewCaveat` when `timeline.viewCaveat` (front/rear view), else nil; independent of the offset.
    var viewCaveat: String?

    struct Marker: Sendable, Equatable, Identifiable {
        var repNumber: Int
        var id: Int { repNumber }
        var kind: RepMarker.Kind
        /// Player-timeline bottom (seek target), == `RepMarker.bottomTime`.
        var bottomTime: TimeInterval
        /// SF Symbol name, distinct per kind: `Copy.symbolPass` / `symbolFail` / `symbolUncertain` (shape
        /// differs, not only colour).
        var symbol: String
        /// Short visible text: `Copy.repLabel(repNumber)` ("Rep 3").
        var label: String
        /// "Rep N, <verdict text>, Bottom at m:ss.s" (time = `bottomTime`, i.e. the PLAYER timeline, formatted
        /// by `ResultsFormatter.formatTime`), with ", <Copy.viewCaveat>" appended on a front/rear view.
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

    init(markers: [Marker], kneeLineLabel: String?, hipLineLabel: String?, legend: String?, noMeasurementText: String,
         notAnalysedText: String = "", viewCaveat: String? = nil) {
        self.notAnalysedText = notAnalysedText
        self.markers = markers
        self.kneeLineLabel = kneeLineLabel
        self.hipLineLabel = hipLineLabel
        self.legend = legend
        self.noMeasurementText = noMeasurementText
        self.viewCaveat = viewCaveat
    }
}
