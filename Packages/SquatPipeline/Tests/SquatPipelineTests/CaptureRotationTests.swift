import CoreGraphics
import Foundation
import Testing
@testable import SquatPipeline

// C11: CaptureRotation.
// - writerRotation(rotationAngleDegrees:): RotationCoordinator's videoRotationAngleForHorizonLevelCapture (clockwise
//   degrees) -> ClipWriter.Rotation. Normalised into [0, 360), snapped with (deg / 90).rounded() (ties away from
//   zero: 45 -> 90, 135 -> 180, 225 -> 270, 315 -> 0). NaN/infinite -> .none.
// - transform(for:width:height:) == ClipWriter.displayTransform exactly (the live pipeline and the file agree).

@Suite("CaptureRotation")
struct CaptureRotationTests {

    @Test("exact quarter turns", arguments: [(0.0, ClipWriter.Rotation.none), (90.0, .clockwise90),
                                             (180.0, .clockwise180), (270.0, .clockwise270)])
    func exact(degrees: Double, expected: ClipWriter.Rotation) {
        #expect(CaptureRotation.writerRotation(rotationAngleDegrees: degrees) == expected)
    }

    @Test("float noise lands on the intended quarter turn",
          arguments: [(89.9999, ClipWriter.Rotation.clockwise90), (90.0001, .clockwise90), (90.0.nextDown, .clockwise90),
                      (179.99999, .clockwise180), (180.00001, .clockwise180), (269.9999, .clockwise270),
                      (270.0001, .clockwise270), (0.0001, .none), (-0.0001, .none), (359.9999, .none),
                      (360.0001, .none)])
    func floatNoise(degrees: Double, expected: ClipWriter.Rotation) {
        #expect(CaptureRotation.writerRotation(rotationAngleDegrees: degrees) == expected)
    }

    @Test("other angles snap to the nearest quarter turn (ties away from zero)",
          arguments: [(10.0, ClipWriter.Rotation.none), (44.9, .none), (45.0, .clockwise90), (60.0, .clockwise90),
                      (134.9, .clockwise90), (135.0, .clockwise180), (200.0, .clockwise180), (224.9, .clockwise180),
                      (225.0, .clockwise270), (314.9, .clockwise270), (315.0, .none), (350.0, .none)])
    func snapping(degrees: Double, expected: ClipWriter.Rotation) {
        #expect(CaptureRotation.writerRotation(rotationAngleDegrees: degrees) == expected)
    }

    @Test("angles outside [0, 360) are normalised first",
          arguments: [(-90.0, ClipWriter.Rotation.clockwise270), (-180.0, .clockwise180), (-270.0, .clockwise90),
                      (-360.0, .none), (360.0, .none), (450.0, .clockwise90), (540.0, .clockwise180),
                      (720.0, .none), (-450.0, .clockwise270), (-89.9999, .clockwise270)])
    func normalised(degrees: Double, expected: ClipWriter.Rotation) {
        #expect(CaptureRotation.writerRotation(rotationAngleDegrees: degrees) == expected)
    }

    @Test("non-finite angles -> .none", arguments: [Double.nan, .infinity, -.infinity, .signalingNaN])
    func nonFinite(degrees: Double) {
        #expect(CaptureRotation.writerRotation(rotationAngleDegrees: degrees) == .none)
    }

    @Test("transform equals ClipWriter.displayTransform for every rotation and size",
          arguments: ClipWriter.Rotation.allCases)
    func transformMatchesWriter(rotation: ClipWriter.Rotation) {
        for (w, h) in [(1920, 1080), (1080, 1920), (1280, 720), (3840, 2160), (3, 2), (1, 1)] {
            let live = CaptureRotation.transform(for: rotation, width: w, height: h)
            let file = ClipWriter.displayTransform(width: w, height: h, rotation: rotation)
            #expect(live == file, "rotation \(rotation) size \(w)x\(h)")
        }
    }

    @Test("portrait capture: a 1920x1080 sensor buffer becomes an upright 1080x1920 frame at the origin")
    func portraitUpright() {
        let t = CaptureRotation.transform(for: .clockwise90, width: 1920, height: 1080)
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(t)
        #expect(rect.origin.x == 0 && rect.origin.y == 0)
        #expect(rect.width == 1080 && rect.height == 1920)
        #expect(t != .identity)
    }

    @Test("the RotationCoordinator's portrait angle (90) feeds the writer and the pipeline the same matrix")
    func endToEndPortrait() {
        let rotation = CaptureRotation.writerRotation(rotationAngleDegrees: 90.000001)
        #expect(rotation == .clockwise90)
        #expect(CaptureRotation.transform(for: rotation, width: 1920, height: 1080)
                == ClipWriter.displayTransform(width: 1920, height: 1080, rotation: .clockwise90))
    }
}
