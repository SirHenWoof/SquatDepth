import Foundation

/// The per-frame front-view rule, shared by `SquatAnalyzer` (clip warning) and the live framing guide,
/// so both use exactly the same test. Only the per-frame test is shared; the clip-level aggregate
/// (`minFrames`, `frontViewFrameFraction`) stays in the analyzer, and the live guide has its own hysteresis.
/// A pair whose scaled separation overflows is invalid, and a mean that overflows gives nil, so the result is
/// never non-finite. Contract: FrontViewRuleTests.
public enum FrontViewRule {
    /// Left/right shoulder and hip separation, with x scaled by `aspect` (width / height), in thigh lengths.
    /// - Parameters:
    ///   - keypoints: One frame's raw keypoints (normalized, y-up).
    ///   - aspect: Image width / height.
    ///   - thigh: The aspect-corrected hip-knee distance in image-height units (x scaled by `aspect`, as
    ///     `Geometry.distance` on `JointTrack` coordinates). The analyzer uses the clip median on the chosen
    ///     side; a live caller must use the same definition (never a raw normalized distance).
    ///   - validConfidence: Minimum keypoint confidence (use `SquatAnalyzer.Configuration.validConfidence`).
    /// - Returns: The mean over the valid pairs (both keypoints present, confidence >= `validConfidence`,
    ///   finite x); nil when no pair is valid or `aspect`/`thigh` is not finite and positive.
    public static func separationRatio(keypoints: [Joint: Keypoint], aspect: Double, thigh: Double,
                                       validConfidence: Double) -> Double? {
        guard aspect.isFinite, aspect > 0, thigh.isFinite, thigh > 0 else { return nil }
        var seps: [Double] = []
        for (l, r) in [(Joint.leftShoulder, Joint.rightShoulder), (.leftHip, .rightHip)] {
            if let a = keypoints[l], let b = keypoints[r],
               a.confidence >= validConfidence, b.confidence >= validConfidence,
               a.x.isFinite, b.x.isFinite {
                let v = abs(a.x - b.x) * aspect / thigh
                if v.isFinite { seps.append(v) }
            }
        }
        guard !seps.isEmpty else { return nil }
        let mean = seps.reduce(0, +) / Double(seps.count)
        return mean.isFinite ? mean : nil
    }

    /// `separationRatio` with the analyzer configuration's `validConfidence`.
    public static func separationRatio(keypoints: [Joint: Keypoint], aspect: Double, thigh: Double,
                                       configuration: SquatAnalyzer.Configuration) -> Double? {
        separationRatio(keypoints: keypoints, aspect: aspect, thigh: thigh,
                        validConfidence: configuration.validConfidence)
    }

    /// Whether a frame's separation ratio reads as front-on: strictly above `frontViewRatio`.
    public static func isFrontOn(ratio: Double, configuration: SquatAnalyzer.Configuration) -> Bool {
        ratio > configuration.frontViewRatio
    }
}
