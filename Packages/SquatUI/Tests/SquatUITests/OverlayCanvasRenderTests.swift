import CoreGraphics
import SquatCore
import SwiftUI
import Testing
@testable import SquatUI

// Milestone 4 (T11 -> T12): pixel tests of OverlayCanvas rendered with ImageRenderer on macOS (scale 1, so
// 1 pt = 1 px). Colours and sizes come from OverlayCanvas.Palette / Metrics; geometry from OverlayGeometry.

/// A layout: canvas size + the aspect-fit video rect for a content aspect.
struct CanvasLayout: Sendable, CustomTestStringConvertible {
    var name: String
    var size: CGSize
    var aspect: Double
    var videoRect: CGRect { OverlayGeometry.videoRect(contentAspect: aspect, in: size)! }
    var testDescription: String { name }

    /// 16:9 video in a portrait 390x844 view: full width, bars above and below.
    static let landscapeInPortrait = CanvasLayout(name: "16:9 in 390x844", size: CGSize(width: 390, height: 844), aspect: 16.0 / 9.0)
    /// 9:16 video in a landscape 844x390 view: full height, bars left and right.
    static let portraitInLandscape = CanvasLayout(name: "9:16 in 844x390", size: CGSize(width: 844, height: 390), aspect: 9.0 / 16.0)
    static let all = [landscapeInPortrait, portraitInLandscape]
}

@MainActor
@Suite("Overlay canvas pixels")
struct OverlayCanvasRenderTests {
    typealias Palette = OverlayCanvas.Palette

    func render(_ frame: OverlayFrame?, _ layout: CanvasLayout, presentation: OverlayPresentation = PlaybackScenarios.presentation(),
                sourceLocation: SourceLocation = #_sourceLocation) throws -> Bitmap {
        let view = OverlayCanvas(frame: frame, presentation: presentation, videoRect: layout.videoRect)
        return try #require(renderBitmap(view, size: layout.size), "render \(layout.name)", sourceLocation: sourceLocation)
    }

    func viewY(_ y: Double, _ layout: CanvasLayout) throws -> CGFloat {
        try #require(OverlayGeometry.viewY(normalizedY: y, in: layout.videoRect))
    }

    // MARK: Harness self-check (must pass against any implementation: proves failures are the view's)

    @Test func harnessReadsColoursOrientationAndTransparencyCorrectly() throws {
        let probe = Canvas { ctx, _ in
            ctx.fill(Path(CGRect(x: 10, y: 20, width: 30, height: 40)), with: .color(Palette.kneeLine.color))
            ctx.fill(Path(CGRect(x: 60, y: 5, width: 10, height: 10)), with: .color(Palette.segment.color.opacity(0.4)))
        }
        let bitmap = try #require(renderBitmap(probe, size: CGSize(width: 100, height: 80)))
        #expect(bitmap.pixel(25, 30).matches(Palette.kneeLine), "inside the filled rect: \(bitmap.pixel(25, 30))")
        #expect(bitmap.pixel(25, 21).matches(Palette.kneeLine), "y is measured from the TOP: \(bitmap.pixel(25, 21))")
        #expect(bitmap.pixel(25, 5).a == 0, "above the rect is transparent")
        #expect(bitmap.pixel(25, 70).a == 0, "below the rect is transparent")
        #expect(bitmap.pixel(5, 30).a == 0)
        let faint = bitmap.pixel(65, 10)
        #expect(faint.hasHue(Palette.segment) && (90...115).contains(Int(faint.a)), "40% opacity reads back as ~102 alpha: \(faint)")
        #expect(bitmap.nonTransparentOutside(CGRect(x: 10, y: 5, width: 60, height: 55)) == 0)
    }

    @Test func paletteColoursAreDistinct() {
        let all = [Palette.kneeLine, Palette.hipLine, Palette.segment, Palette.jointDot, Palette.chipBackground, Palette.chipText]
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] {
                let d = max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue))
                #expect(d >= 0.15, "\(a) vs \(b) too close for colour-based tests")
            }
        }
        #expect(OverlayCanvas.Metrics.otherSideOpacity == 0.4)
        #expect(OverlayCanvas.Metrics.kneeLineWidth >= 3, "the row containing the line's y is then fully covered")
        #expect(OverlayCanvas.Metrics.hipLineWidth >= 2)
        #expect(OverlayCanvas.Metrics.measuredSegmentWidth > OverlayCanvas.Metrics.otherSideSegmentWidth)
        #expect(OverlayCanvas.Metrics.measuredDotRadius > OverlayCanvas.Metrics.otherSideDotRadius)
    }

    // MARK: Lines

    @Test(arguments: CanvasLayout.all)
    func kneeLineIsDrawnInItsColourAcrossTheWholeVideoWidth(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        let rect = layout.videoRect
        let y = try viewY(PlaybackScenarios.kneeLineY, layout)
        try #require(rect.contains(CGPoint(x: rect.midX, y: y)), "fixture: the knee line is inside the video rect")
        for x in [rect.maxX - 4, rect.minX + 4] {
            let p = bitmap.pixel(CGPoint(x: x, y: y))
            #expect(p.matches(Palette.kneeLine), "knee line at (\(Int(x)), \(Int(y))) in \(layout.name): got \(p)")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func hipLineIsDrawnInItsColour(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        let rect = layout.videoRect
        let y = try viewY(PlaybackScenarios.hipLineY, layout)
        for x in [rect.maxX - 4, rect.minX + 4] {
            let p = bitmap.pixel(CGPoint(x: x, y: y))
            #expect(p.matches(Palette.hipLine), "hip line at (\(Int(x)), \(Int(y))) in \(layout.name): got \(p)")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func theLineLabelsAreDrawnInTheLineColours(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        let rect = layout.videoRect
        // Labels sit above their line at the leading edge: look in a band just above each line, left half.
        for (lineY, colour, name) in [(PlaybackScenarios.kneeLineY, Palette.kneeLine, "knee"), (PlaybackScenarios.hipLineY, Palette.hipLine, "hip")] {
            let y = try viewY(lineY, layout)
            let band = CGRect(x: rect.minX, y: y - 30, width: rect.width / 2, height: 30 - 2)
            #expect(bitmap.count(in: band, where: { $0.hasHue(colour, tolerance: 40) }) >= 10,
                    "\(name) label pixels above the line in \(layout.name)")
        }
    }

    // MARK: Bars

    @Test(arguments: CanvasLayout.all)
    func nothingIsDrawnInTheLetterboxBars(layout: CanvasLayout) throws {
        let rect = layout.videoRect
        for (name, frame) in [("normal", PlaybackScenarios.normalFrame()), ("hole", PlaybackScenarios.holeFrame()),
                              ("no detection", PlaybackScenarios.noDetectionFrame())] {
            let bitmap = try render(frame, layout)
            #expect(bitmap.nonTransparentOutside(rect) == 0, "\(name) frame draws outside the video rect in \(layout.name)")
        }
        // A specific bar pixel, for a readable failure.
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        let bar = layout.aspect > Double(layout.size.width / layout.size.height)
            ? CGPoint(x: rect.midX, y: rect.minY / 2)   // letterbox: above the video
            : CGPoint(x: rect.minX / 2, y: rect.midY)   // pillarbox: left of the video
        #expect(bitmap.pixel(bar).a == 0, "bar pixel \(bar) in \(layout.name) must be transparent")
    }

    @Test(arguments: CanvasLayout.all)
    func lineEndsAndPointsOutsideTheUnitRangeStayInsideTheVideoRect(layout: CanvasLayout) throws {
        var frame = PlaybackScenarios.normalFrame()
        frame.joints.append(OverlayJoint(joint: .leftShoulder, point: NormalizedPoint(x: 1.2, y: 0.5), isMeasuredSide: true))
        frame.segments.append(OverlaySegment(
            from: .leftKnee, to: .leftAnkle, a: NormalizedPoint(x: 0.8, y: 0.4), b: NormalizedPoint(x: -0.3, y: 1.4), isMeasuredSide: true))
        let bitmap = try render(frame, layout)
        #expect(bitmap.nonTransparentOutside(layout.videoRect) == 0)
    }

    // MARK: Skeleton

    /// Centroid of the joint-dot-coloured pixels within 9 px of `expected`.
    func dotCentroid(_ bitmap: Bitmap, near expected: CGPoint) -> (CGPoint, Int)? {
        let window = CGRect(x: expected.x - 9, y: expected.y - 9, width: 18, height: 18)
        let hits = bitmap.positions(in: window) { $0.matches(Palette.jointDot, tolerance: 20) }
        guard !hits.isEmpty else { return nil }
        let sx = hits.reduce(0.0) { $0 + Double($1.x) + 0.5 }, sy = hits.reduce(0.0) { $0 + Double($1.y) + 0.5 }
        return (CGPoint(x: sx / Double(hits.count), y: sy / Double(hits.count)), hits.count)
    }

    @Test(arguments: CanvasLayout.all)
    func measuredJointDotsAreCentredOnTheirViewPoints(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        for (joint, point) in PlaybackScenarios.measured.sorted(by: { "\($0.key)" < "\($1.key)" }) {
            let expected = try #require(OverlayGeometry.viewPoint(normalized: point, in: layout.videoRect))
            guard let (centre, n) = dotCentroid(bitmap, near: expected) else {
                Issue.record("no \(joint) dot near \(expected) in \(layout.name)"); continue
            }
            #expect(n >= 20, "\(joint) dot too small (\(n) px) in \(layout.name)")
            #expect(abs(centre.x - expected.x) <= 2 && abs(centre.y - expected.y) <= 2,
                    "\(joint) dot centre \(centre) vs viewPoint \(expected) in \(layout.name)")
        }
    }

    /// Max-alpha pixel of the segment hue in a 3x3 window around `p`.
    func strongestSegmentPixel(_ bitmap: Bitmap, at p: CGPoint) -> RGBA? {
        bitmap.positions(in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)) { $0.hasHue(Palette.segment) }
            .map { bitmap.pixel($0.x, $0.y) }.max { $0.a < $1.a }
    }

    @Test(arguments: CanvasLayout.all)
    func measuredChainIsOpaqueAndTheOtherSideFaint(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        func mid(_ a: NormalizedPoint, _ b: NormalizedPoint) throws -> CGPoint {
            try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), in: layout.videoRect))
        }
        let m = PlaybackScenarios.measured, o = PlaybackScenarios.other
        let measuredMid = try mid(m[.leftHip]!, m[.leftKnee]!)
        let otherMid = try mid(o[.rightHip]!, o[.rightKnee]!)

        let strong = strongestSegmentPixel(bitmap, at: measuredMid)
        #expect(strong?.matches(Palette.segment) == true, "measured thigh at \(measuredMid) in \(layout.name): \(String(describing: strong))")
        let faint = strongestSegmentPixel(bitmap, at: otherMid)
        let alpha = Double(faint?.a ?? 0) / 255
        #expect(faint != nil && alpha >= 0.28 && alpha <= 0.52,
                "other-side thigh at \(otherMid) should be ~40% opacity in \(layout.name): \(String(describing: faint))")
    }

    // MARK: Hole / no detection / front view / nil

    func chipPixels(_ bitmap: Bitmap, _ layout: CanvasLayout) -> Int {
        bitmap.count(in: layout.videoRect) { $0.matches(Palette.chipBackground, tolerance: 10) }
    }

    func skeletonPixels(_ bitmap: Bitmap) -> Int {
        bitmap.count { $0.hasHue(Palette.segment) || $0.matches(Palette.jointDot, tolerance: 20) }
    }

    func linePixels(_ bitmap: Bitmap) -> Int {
        bitmap.count { $0.hasHue(Palette.kneeLine) || $0.hasHue(Palette.hipLine) }
    }

    @Test(arguments: CanvasLayout.all)
    func holeFrameDrawsOnlyTheNoMeasurementChip(layout: CanvasLayout) throws {
        for (name, frame) in [("builder hole", PlaybackScenarios.holeFrame()),
                              ("hole still carrying a skeleton", PlaybackScenarios.holeFrameCarryingSkeleton())] {
            let bitmap = try render(frame, layout)
            #expect(skeletonPixels(bitmap) == 0, "\(name): no skeleton pixels in \(layout.name)")
            #expect(linePixels(bitmap) == 0, "\(name): no knee/hip line pixels in \(layout.name)")
            #expect(chipPixels(bitmap, layout) >= 60 * 20 / 2, "\(name): the 'No measurement' chip is drawn in \(layout.name)")
            #expect(bitmap.nonTransparentOutside(layout.videoRect) == 0)
        }
    }

    @Test(arguments: CanvasLayout.all)
    func theChipSitsAtTheTopLeadingCornerOfTheVideo(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.holeFrame(), layout)
        let rect = layout.videoRect
        let corner = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: min(rect.height / 2, 60))
        let inCorner = bitmap.count(in: corner) { $0.matches(Palette.chipBackground, tolerance: 10) }
        #expect(inCorner >= 60 * 20 / 2, "chip pixels in the top-leading corner of \(layout.name): \(inCorner)")
        #expect(bitmap.pixel(CGPoint(x: rect.minX + 2, y: rect.minY + 2)).a == 0, "inset by 8 pt, not flush to the corner")
    }

    @Test(arguments: CanvasLayout.all)
    func noDetectionFrameDrawsOnlyTheChip(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.noDetectionFrame(), layout)
        #expect(skeletonPixels(bitmap) == 0)
        #expect(linePixels(bitmap) == 0)
        #expect(chipPixels(bitmap, layout) >= 60 * 20 / 2, "the chip is drawn in \(layout.name)")
    }

    @Test(arguments: CanvasLayout.all)
    func frontViewDrawsTheKneeAndHipLinesAndTheSkeleton(layout: CanvasLayout) throws {
        let front = PlaybackScenarios.presentation(frontView: true)
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout, presentation: front)
        let rect = layout.videoRect
        let kneeY = try viewY(PlaybackScenarios.kneeLineY, layout)
        let hipY = try viewY(PlaybackScenarios.hipLineY, layout)
        for x in [rect.maxX - 4, rect.minX + 4] {
            let k = bitmap.pixel(CGPoint(x: x, y: kneeY))
            #expect(k.matches(Palette.kneeLine), "front view: knee line at (\(Int(x)), \(Int(kneeY))) in \(layout.name): got \(k)")
            let h = bitmap.pixel(CGPoint(x: x, y: hipY))
            #expect(h.matches(Palette.hipLine), "front view: hip line at (\(Int(x)), \(Int(hipY))) in \(layout.name): got \(h)")
        }
        #expect(skeletonPixels(bitmap) > 100, "front view: the skeleton is drawn in \(layout.name)")
        #expect(chipPixels(bitmap, layout) == 0, "not a hole: no chip")
        #expect(bitmap.nonTransparentOutside(rect) == 0)
    }

    @Test(arguments: CanvasLayout.all)
    func frontViewFrameWithoutLineValuesDrawsNoLines(layout: CanvasLayout) throws {
        // Same validity rule as a side view: the builder leaves the lines nil (weak/missing raw joint).
        let bitmap = try render(PlaybackScenarios.normalFrame(lines: false), layout, presentation: PlaybackScenarios.presentation(frontView: true))
        #expect(linePixels(bitmap) == 0)
        #expect(skeletonPixels(bitmap) > 100)
    }

    @Test(arguments: CanvasLayout.all)
    func frontViewHoleAndNoDetectionFramesDrawOnlyTheChip(layout: CanvasLayout) throws {
        let front = PlaybackScenarios.presentation(frontView: true)
        for (name, frame) in [("hole carrying a skeleton", PlaybackScenarios.holeFrameCarryingSkeleton()),
                              ("no detection", PlaybackScenarios.noDetectionFrame())] {
            let bitmap = try render(frame, layout, presentation: front)
            #expect(skeletonPixels(bitmap) == 0, "\(name): no skeleton in \(layout.name)")
            #expect(linePixels(bitmap) == 0, "\(name): no lines in \(layout.name)")
            #expect(chipPixels(bitmap, layout) >= 60 * 20 / 2, "\(name): chip drawn in \(layout.name)")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func aNormalFrameDrawsNoChip(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        #expect(chipPixels(bitmap, layout) == 0)
        #expect(skeletonPixels(bitmap) > 100, "skeleton drawn in \(layout.name)")
    }

    @Test(arguments: CanvasLayout.all)
    func noFrameDrawsNothingAtAll(layout: CanvasLayout) throws {
        let bitmap = try render(nil, layout)
        #expect(bitmap.count { $0.a != 0 } == 0)
    }

    @Test(arguments: CanvasLayout.all)
    func aFrameWithoutLineValuesDrawsNoLines(layout: CanvasLayout) throws {
        // e.g. an interpolated frame whose raw knee is missing (builder leaves the lines nil).
        let bitmap = try render(PlaybackScenarios.normalFrame(lines: false), layout)
        #expect(linePixels(bitmap) == 0)
    }

    @Test func degenerateVideoRectsDoNotCrash() {
        for rect in [CGRect.zero, CGRect(x: 0, y: 0, width: -10, height: 50), CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
                     CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10)] {
            let view = OverlayCanvas(frame: PlaybackScenarios.normalFrame(), presentation: PlaybackScenarios.presentation(), videoRect: rect)
            let bitmap = renderBitmap(view, size: CGSize(width: 100, height: 100))
            #expect(bitmap != nil, "\(rect)")
            // An unusable rect has no video area: nothing may be drawn.
            #expect((bitmap?.count { $0.a != 0 } ?? 0) == 0, "\(rect) must draw nothing")
        }
    }
}
