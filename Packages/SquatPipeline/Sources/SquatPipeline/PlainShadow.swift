import Foundation
import SquatCore

/// "Plain shadow frames" for reconciling a mirrored subject (mirror pass, plan Finding 3).
///
/// The plain pass is never linked into tracks (it fragments exactly where it is weak). Instead, frame by frame,
/// the chosen (mirrored) subject's anchor picks the plain detection of the same person: the nearest one within
/// the same aspect-corrected tolerance `.point` resolution uses. Works for any picked track, needs no plain
/// tracking, and is conservative: a frame where the chosen subject has no anchor gets an empty plain frame.
///
/// CONTRACT (Tests/SquatPipelineTests/PlainShadowTests.swift): one `PoseFrame` per entry of `chosen`, with
/// `time` from `times` (the chosen frame's own time if `times` is shorter). For frame i the keypoints are the
/// joints of the detection in `plain[i]` whose anchor (`PersonDetection.anchor`) is nearest, aspect-corrected
/// (`hypot(dx * aspect, dy)`), to the anchor of `chosen[i].keypoints`, provided that distance is <= `tolerance`
/// (inclusive). Empty keypoints when the chosen frame has no anchor, `plain[i]` is missing/empty, or nothing is
/// within tolerance. Ties go to the earlier detection. The joints are one detection's, verbatim (never merged).
/// A non-positive or non-finite aspect counts as 1 (as in `SubjectSelection.select`); non-finite anchors never
/// match. Pure; O(total plain detections).
public enum PlainShadow {
    public static func poseFrames(
        chosen: [PoseFrame], plain: [[PersonDetection]], times: [TimeInterval],
        imageAspectRatio: Double, tolerance: Double = SubjectSelection.Config().pointTolerance
    ) -> [PoseFrame] {
        let aspect = imageAspectRatio > 0 && imageAspectRatio.isFinite ? imageAspectRatio : 1
        return chosen.indices.map { i in
            let time = i < times.count ? times[i] : chosen[i].time
            guard i < plain.count,
                  let match = nearest(to: chosen[i].keypoints, in: plain[i], aspect: aspect, tolerance: tolerance)
            else { return PoseFrame(time: time, keypoints: [:]) }
            return PoseFrame(time: time, keypoints: match.joints)
        }
    }

    private static func nearest(
        to keypoints: [SquatCore.Joint: Keypoint], in detections: [PersonDetection], aspect: Double, tolerance: Double
    ) -> PersonDetection? {
        guard !detections.isEmpty, let a = SubjectTracking.anchor(of: keypoints) else { return nil }
        var best: (detection: PersonDetection, distance: Double)?
        for d in detections {
            guard let b = d.anchor else { continue }
            let distance = hypot((b.x - a.x) * aspect, b.y - a.y)
            // NaN fails both comparisons, so a non-finite anchor never matches; `<` keeps the earlier on ties.
            guard distance <= tolerance else { continue }
            if let current = best, !(distance < current.distance) { continue }
            best = (d, distance)
        }
        return best?.detection
    }
}
