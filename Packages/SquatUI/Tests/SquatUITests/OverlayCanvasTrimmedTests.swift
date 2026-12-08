import CoreGraphics
import SquatCore
import SwiftUI
import Testing
@testable import SquatUI

// T5: a trimmed frame (outside every analysis window, shown in the full video) draws ONLY the "Not analysed"
// chip: no skeleton, no lines. The isTrimmed check comes BEFORE the "No measurement" condition
// (`frame.isHole || !frame.hasDetection`), so a trimmed frame never says "No measurement".

@MainActor
@Suite("Overlay canvas: trimmed frames")
struct OverlayCanvasTrimmedTests {
    typealias Palette = OverlayCanvas.Palette

    func render(_ frame: OverlayFrame?, _ layout: CanvasLayout, presentation: OverlayPresentation = PlaybackScenarios.presentation(),
                sourceLocation: SourceLocation = #_sourceLocation) throws -> Bitmap {
        let view = OverlayCanvas(frame: frame, presentation: presentation, videoRect: layout.videoRect)
        return try #require(renderBitmap(view, size: layout.size), "render \(layout.name)", sourceLocation: sourceLocation)
    }

    func chipPixels(_ bitmap: Bitmap, _ layout: CanvasLayout) -> Int {
        bitmap.count(in: layout.videoRect) { $0.matches(Palette.chipBackground, tolerance: 10) }
    }
    func skeletonPixels(_ bitmap: Bitmap) -> Int { bitmap.count { $0.hasHue(Palette.segment) || $0.matches(Palette.jointDot, tolerance: 20) } }
    func linePixels(_ bitmap: Bitmap) -> Int { bitmap.count { $0.hasHue(Palette.kneeLine) || $0.hasHue(Palette.hipLine) } }
    /// Every non-transparent pixel as one comparable list.
    func ink(_ bitmap: Bitmap) -> [Int] { bitmap.positions { $0.a != 0 }.map { $0.y * 100_000 + $0.x } }

    /// What the builder makes of a trimmed frame, and what a defensive caller might still hand the canvas.
    var trimmedFrames: [(String, OverlayFrame)] {
        var carrying = PlaybackScenarios.normalFrame()
        carrying.isTrimmed = true
        var carryingWithDetectionOff = carrying
        carryingWithDetectionOff.hasDetection = false
        var carryingHole = carrying
        carryingHole.isHole = true
        return [("builder trimmed frame", PlaybackScenarios.trimmedFrame()),
                ("trimmed frame carrying a skeleton and lines", carrying),
                ("trimmed, no detection", carryingWithDetectionOff),
                ("trimmed and a hole", carryingHole)]
    }

    @Test(arguments: CanvasLayout.all)
    func aTrimmedFrameDrawsOnlyTheChip(layout: CanvasLayout) throws {
        for (name, frame) in trimmedFrames {
            let bitmap = try render(frame, layout)
            #expect(skeletonPixels(bitmap) == 0, "\(name): no skeleton in \(layout.name)")
            #expect(linePixels(bitmap) == 0, "\(name): no knee/hip lines in \(layout.name)")
            #expect(chipPixels(bitmap, layout) >= 60 * 20 / 2, "\(name): the chip is drawn in \(layout.name)")
            #expect(bitmap.nonTransparentOutside(layout.videoRect) == 0, "\(name)")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func theChipSitsAtTheTopLeadingCorner(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.trimmedFrame(), layout)
        let rect = layout.videoRect
        let corner = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: min(rect.height / 2, 60))
        #expect(bitmap.count(in: corner) { $0.matches(Palette.chipBackground, tolerance: 10) } >= 60 * 20 / 2)
    }

    @Test(arguments: CanvasLayout.all)
    func theChipSaysNotAnalysedNeverNoMeasurement(layout: CanvasLayout) throws {
        var base = PlaybackScenarios.presentation()
        base.noMeasurementText = "No measurement"
        base.notAnalysedText = "Not analysed"
        var otherNoMeasurement = base
        otherNoMeasurement.noMeasurementText = "Wxyz wxyz wxyz wxyz"
        var otherNotAnalysed = base
        otherNotAnalysed.notAnalysedText = "Wxyz wxyz wxyz wxyz"
        for (name, frame) in trimmedFrames {
            let reference = ink(try render(frame, layout, presentation: base))
            #expect(!reference.isEmpty, "\(name): something is drawn")
            #expect(ink(try render(frame, layout, presentation: otherNoMeasurement)) == reference,
                    "\(name): the 'No measurement' text is not used on a trimmed frame")
            #expect(ink(try render(frame, layout, presentation: otherNotAnalysed)) != reference,
                    "\(name): the chip shows the notAnalysedText")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func holeAndNoDetectionFramesStillSayNoMeasurement(layout: CanvasLayout) throws {
        var base = PlaybackScenarios.presentation()
        base.noMeasurementText = "No measurement"
        var other = base
        other.noMeasurementText = "Wxyz wxyz wxyz wxyz"
        var notAnalysed = base
        notAnalysed.notAnalysedText = "Wxyz wxyz wxyz wxyz"
        for (name, frame) in [("hole", PlaybackScenarios.holeFrame()), ("no detection", PlaybackScenarios.noDetectionFrame())] {
            let reference = ink(try render(frame, layout, presentation: base))
            #expect(ink(try render(frame, layout, presentation: other)) != reference, "\(name): uses the 'No measurement' text")
            #expect(ink(try render(frame, layout, presentation: notAnalysed)) == reference, "\(name): never the 'Not analysed' text")
        }
    }

    @Test(arguments: CanvasLayout.all)
    func anAnalysedFrameInAFullVideoIsUnchanged(layout: CanvasLayout) throws {
        let bitmap = try render(PlaybackScenarios.normalFrame(), layout)
        #expect(chipPixels(bitmap, layout) == 0)
        #expect(skeletonPixels(bitmap) > 100)
    }

    @Test func theBuilderMakesTrimmedFramesWithTheFlagAndNothingElse() throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let trimmed = scene.timeline.frames.filter(\.isTrimmed)
        try #require(!trimmed.isEmpty, "setup: the scene has trimmed frames")
        #expect(trimmed.allSatisfy { $0.segments.isEmpty && $0.joints.isEmpty && $0.kneeLineY == nil && $0.hipLineY == nil })
    }
}
