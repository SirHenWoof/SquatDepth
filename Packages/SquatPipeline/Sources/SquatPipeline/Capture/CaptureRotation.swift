import CoreGraphics
import Foundation

// C11: capture rotation, pure (macOS and iOS). Pinned by CaptureRotationTests.
// The controller keeps capture buffers in sensor orientation (connection rotation untouched, D9 one data path) and
// carries the upright rotation in the file's track transform and in the live pipeline's transform.
//
// writerRotation(rotationAngleDegrees:) maps `AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelCapture`
// (clockwise degrees) to a `ClipWriter.Rotation`:
// - normalise into [0, 360) (so -90 -> 270, 450 -> 90, 360 -> 0), then snap to the nearest quarter turn with
//   `(degrees / 90).rounded()` (ties away from zero: 45 -> 90, 135 -> 180, 225 -> 270, 315 -> 0);
// - float noise (89.9999, 90.0001, 359.9999) lands on the intended quarter turn;
// - NaN / infinite -> .none.
// transform(for:width:height:) is EXACTLY `ClipWriter.displayTransform` (same matrix), so the live pipeline and the
// written file agree. The controller computes it once per camera/connection setup.

public enum CaptureRotation {
    public static func writerRotation(rotationAngleDegrees: Double) -> ClipWriter.Rotation {
        guard rotationAngleDegrees.isFinite else { return .none }
        var degrees = rotationAngleDegrees.truncatingRemainder(dividingBy: 360)
        if degrees < 0 { degrees += 360 }
        switch Int((degrees / 90).rounded()) % 4 {
        case 1: return .clockwise90
        case 2: return .clockwise180
        case 3: return .clockwise270
        default: return .none
        }
    }

    public static func transform(for rotation: ClipWriter.Rotation, width: Int, height: Int) -> CGAffineTransform {
        ClipWriter.displayTransform(width: width, height: height, rotation: rotation)
    }
}
