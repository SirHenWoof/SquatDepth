import SwiftUI

/// Draws the overlay for ONE analysed frame (D6, D7, D8) into `videoRect`, inside whatever size the view is
/// given. A SwiftUI `Canvas` (so `ImageRenderer` can render it in pixel tests), no AVFoundation.
///
/// Contract (pinned by OverlayCanvasRenderTests):
/// - Coordinates: `videoRect` is in the canvas's own space (top-left origin, y down). Points map with
///   `OverlayGeometry.viewPoint(normalized:in:)`, line heights with `OverlayGeometry.viewY(normalizedY:in:)`.
///   NOTHING is drawn outside `videoRect` (clip to it): the letterbox/pillarbox bars stay fully transparent.
/// - `frame == nil` (no analysed frame within the tolerance): nothing at all is drawn.
/// - Trimmed frame (`isTrimmed`, outside every analysis window; only reachable in the full video): ONLY the chip
///   with `presentation.notAnalysedText` ("Not analysed"), whatever the frame carries. Checked FIRST, so a
///   trimmed frame never shows "No measurement".
/// - Hole frame (`isHole`) or no detection (`!hasDetection`): ONLY the "No measurement" chip
///   (`presentation.noMeasurementText`), whatever segments/joints/lines the frame carries.
/// - Otherwise, in this order (later on top):
///   1. Knee (depth) line at `kneeLineY`, `Palette.kneeLine`, solid, `Metrics.kneeLineWidth`, spanning the
///      FULL width of `videoRect`; drawn only when `frame.kneeLineY != nil` AND `presentation.kneeLineLabel
///      != nil` (the formatter always sets the labels, front/rear view included).
///   2. Hip line at `hipLineY`, `Palette.hipLine`, solid, `Metrics.hipLineWidth`, full width; same rule with
///      `presentation.hipLineLabel`.
///   3. Other-side segments (`!isMeasuredSide`): `Palette.segment` at `Metrics.otherSideOpacity` (0.4),
///      `Metrics.otherSideSegmentWidth`.
///   4. Measured-side segments: `Palette.segment`, opaque, `Metrics.measuredSegmentWidth`.
///   5. Joint dots: filled circles centred EXACTLY on `viewPoint` (tests allow +/-2 px), `Palette.jointDot`;
///      measured side opaque with `Metrics.measuredDotRadius`, other side `Metrics.otherSideDotRadius` at
///      `Metrics.otherSideOpacity`. Joints/segment ends outside 0...1 (viewPoint nil) are skipped.
///   6. Line labels (`presentation.kneeLineLabel` / `hipLineLabel`) in their line's colour, at the LEADING
///      edge of `videoRect` (x >= minX + 8), ABOVE their line with the text's bottom at least 3 pt above the
///      line's top edge, inside `videoRect`.
/// - The chip: an opaque rounded rect filled with `Palette.chipBackground` (at least 60 x 20 pt) containing
///   `noMeasurementText` (or `notAnalysedText`) in `Palette.chipText`, at the top-leading corner of `videoRect` inset by 8 pt.
/// - The chip text colour never equals `Palette.jointDot` or `Palette.segment`, so "no skeleton pixels" is
///   checkable by colour.
struct OverlayCanvas: View {
    let frame: OverlayFrame?
    let presentation: OverlayPresentation
    /// Where the video is drawn inside this view (from `PlayerSurface` / `OverlayGeometry.videoRect`).
    let videoRect: CGRect

    /// "Leading" for labels and the chip follows the layout direction (right edge in right-to-left).
    @Environment(\.layoutDirection) private var layoutDirection

    init(frame: OverlayFrame?, presentation: OverlayPresentation, videoRect: CGRect) {
        self.frame = frame
        self.presentation = presentation
        self.videoRect = videoRect
    }

    var body: some View {
        // Purely visual: the same information reaches VoiceOver through the strip, the rows and the legend.
        Canvas { context, _ in draw(in: &context) }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// The frame to draw and a usable rect, or nil when nothing at all may be drawn.
    private var drawable: (frame: OverlayFrame, rect: CGRect)? {
        guard let frame, Self.isUsable(videoRect) else { return nil }
        return (frame, videoRect)
    }

    private func draw(in context: inout GraphicsContext) {
        guard let (frame, rect) = drawable else { return }
        context.clip(to: Path(rect))

        // T5: a trimmed frame (outside every analysis window, full video) was never measured: only the
        // "Not analysed" chip, checked before the hole / no-detection rule so it never says "No measurement".
        if frame.isTrimmed {
            drawChip(presentation.notAnalysedText, in: &context, rect: rect)
            return
        }
        if frame.isHole || !frame.hasDetection {
            drawChip(presentation.noMeasurementText, in: &context, rect: rect)
            return
        }

        // 1-2. Depth and hip lines (only when the frame has a value and the presentation a label).
        var labels: [(text: String, colour: OverlayRGB, bottom: CGFloat)] = []
        let lines: [(y: Double?, label: String?, colour: OverlayRGB, width: CGFloat)] = [
            (frame.kneeLineY, presentation.kneeLineLabel, Palette.kneeLine, Metrics.kneeLineWidth),
            (frame.hipLineY, presentation.hipLineLabel, Palette.hipLine, Metrics.hipLineWidth),
        ]
        for line in lines {
            guard let normalizedY = line.y, let label = line.label,
                  let y = OverlayGeometry.viewY(normalizedY: normalizedY, in: rect) else { continue }
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
            context.stroke(path, with: .color(line.colour.color), lineWidth: line.width)
            labels.append((label, line.colour, y - line.width / 2 - Self.labelGap))
        }

        // 3-4. Segments: the other side first (faint), the measured chain on top.
        for measured in [false, true] {
            let style = StrokeStyle(
                lineWidth: measured ? Metrics.measuredSegmentWidth : Metrics.otherSideSegmentWidth, lineCap: .round)
            let shading = GraphicsContext.Shading.color(Palette.segment.color.opacity(Self.opacity(measured: measured)))
            var path = Path()
            for segment in frame.segments where segment.isMeasuredSide == measured {
                guard let a = OverlayGeometry.viewPoint(normalized: segment.a, in: rect),
                      let b = OverlayGeometry.viewPoint(normalized: segment.b, in: rect) else { continue }
                path.move(to: a)
                path.addLine(to: b)
            }
            if !path.isEmpty { context.stroke(path, with: shading, style: style) }
        }

        // 5. Joint dots, centred exactly on their view points.
        for measured in [false, true] {
            let radius = measured ? Metrics.measuredDotRadius : Metrics.otherSideDotRadius
            var path = Path()
            for joint in frame.joints where joint.isMeasuredSide == measured {
                guard let c = OverlayGeometry.viewPoint(normalized: joint.point, in: rect) else { continue }
                path.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            }
            if !path.isEmpty {
                context.fill(path, with: .color(Palette.jointDot.color.opacity(Self.opacity(measured: measured))))
            }
        }

        // 6. Labels last, above their lines at the leading edge, kept inside the video.
        for label in labels {
            let text = context.resolve(Text(label.text).font(Self.labelFont).foregroundStyle(label.colour.color))
            let size = text.measure(in: CGSize(width: max(rect.width - Self.inset * 2, 0), height: rect.height))
            let bottom = max(label.bottom, rect.minY + size.height)
            context.draw(text, in: CGRect(
                x: leadingX(width: size.width, in: rect), y: bottom - size.height,
                width: size.width, height: size.height))
        }
    }

    /// "No measurement" / "Not analysed": opaque chip at the top-leading corner of the video, inset by `inset`.
    private func drawChip(_ message: String, in context: inout GraphicsContext, rect: CGRect) {
        let text = context.resolve(
            Text(message).font(Self.labelFont).foregroundStyle(Palette.chipText.color))
        let maxWidth = max(rect.width - Self.inset * 2 - Self.chipPadding.width * 2, 0)
        let size = text.measure(in: CGSize(width: maxWidth, height: rect.height))
        let chipSize = CGSize(
            width: max(Self.chipMinimumSize.width, size.width + Self.chipPadding.width * 2),
            height: max(Self.chipMinimumSize.height, size.height + Self.chipPadding.height * 2))
        let chip = CGRect(
            origin: CGPoint(x: leadingX(width: chipSize.width, in: rect), y: rect.minY + Self.inset),
            size: chipSize)
        context.fill(Path(roundedRect: chip, cornerRadius: 6), with: .color(Palette.chipBackground.color))
        context.draw(text, in: CGRect(
            x: chip.midX - size.width / 2, y: chip.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// x of something `width` wide placed `inset` from the leading edge of `rect`.
    private func leadingX(width: CGFloat, in rect: CGRect) -> CGFloat {
        layoutDirection == .rightToLeft ? rect.maxX - Self.inset - width : rect.minX + Self.inset
    }

    private static func opacity(measured: Bool) -> Double { measured ? 1 : Metrics.otherSideOpacity }

    /// Finite, positive-size rect; anything else has no video area, so nothing is drawn.
    private static func isUsable(_ r: CGRect) -> Bool {
        [r.origin.x, r.origin.y, r.width, r.height].allSatisfy(\.isFinite) && r.width > 0 && r.height > 0
    }

    /// Distance of labels and the chip from the video's edges.
    private static let inset: CGFloat = 8
    /// Space between a label's bottom and its line's top edge (contract: at least 3 pt).
    private static let labelGap: CGFloat = 3
    private static let chipPadding = CGSize(width: 8, height: 4)
    private static let chipMinimumSize = CGSize(width: 60, height: 20)
    /// Scales with Dynamic Type.
    private static let labelFont = Font.caption.weight(.semibold)
}

/// An exact sRGB colour (components 0...1) so pixel tests can compare against it.
struct OverlayRGB: Sendable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

extension OverlayCanvas {
    /// The overlay's colours (sRGB). Chosen to be far apart in RGB so tests can tell them apart.
    enum Palette {
        /// Knee (depth) line and its label: amber.
        static let kneeLine = OverlayRGB(red: 1.0, green: 0.8, blue: 0.0)
        /// Hip line and its label: violet.
        static let hipLine = OverlayRGB(red: 0.7, green: 0.4, blue: 1.0)
        /// Limb segments (both sides; the other side at `Metrics.otherSideOpacity`): cyan.
        static let segment = OverlayRGB(red: 0.0, green: 0.85, blue: 1.0)
        /// Joint dots: white.
        static let jointDot = OverlayRGB(red: 1.0, green: 1.0, blue: 1.0)
        /// "No measurement" chip background (opaque): near black.
        static let chipBackground = OverlayRGB(red: 0.12, green: 0.12, blue: 0.12)
        /// "No measurement" chip text: light grey (deliberately not white = `jointDot`).
        static let chipText = OverlayRGB(red: 0.8, green: 0.8, blue: 0.8)
    }

    /// Sizes in points.
    enum Metrics {
        static let kneeLineWidth: CGFloat = 3
        static let hipLineWidth: CGFloat = 2
        static let measuredSegmentWidth: CGFloat = 4
        static let otherSideSegmentWidth: CGFloat = 2
        static let measuredDotRadius: CGFloat = 5
        static let otherSideDotRadius: CGFloat = 3.5
        /// Opacity of the other (not measured) side's segments and dots (D7: ~40%).
        static let otherSideOpacity: Double = 0.4
    }
}
