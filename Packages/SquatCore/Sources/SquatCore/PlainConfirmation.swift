import Foundation

/// Reconciles a mirrored-pass analysis against the plain-pass analysis of the same person.
///
/// Why this exists: on some clips Vision tracks the lifter far better on a horizontally
/// mirrored frame, so the pipeline may analyze the mirrored pass. But the mirrored pass can
/// also place the hip too high when the hip is hidden at the bottom (by a hand, the bar,
/// clothing or the near leg), which reads as "hip above the knee", a false fail. A fail is a
/// strong claim to make to a lifter, so a fail from the mirrored pass is confirmed only when
/// the plain pass also saw the hip above the knee for the same rep (a plain `.fail`). When the
/// plain pass passed, was uncertain or found no matching rep, the rep becomes `.uncertain`
/// with `RepUncertaintyReason.hipMayBeHidden` rather than guessing either way.
///
/// Passes and uncertain reps are never changed: the plain pass is the weaker detector on these
/// clips, so it may only veto a fail, never create one.
public enum PlainConfirmation {
    /// Minimum match tolerance between rep bottoms, in seconds.
    public static let minMatchToleranceSeconds: TimeInterval = 0.5
    /// Match tolerance as a fraction of the chosen rep's duration, when that is larger.
    public static let matchToleranceDurationFraction: Double = 0.25

    /// Returns `chosen` with each unconfirmed `.fail` rep turned into `.uncertain`
    /// (`hipMayBeHidden`). Every other field, the warnings and `sideUsed` are copied unchanged.
    ///
    /// Each chosen fail is matched to the plain rep with the closest `bottomTime`, within an
    /// inclusive tolerance of `max(0.5 s, 0.25 x chosen rep duration)`. Plain reps are not
    /// consumed, so two chosen reps may match the same plain rep; on an exact distance tie
    /// the earlier plain rep wins.
    public static func reconcile(chosen: AnalysisResult, plain: AnalysisResult) -> AnalysisResult {
        var out = chosen
        for index in out.reps.indices where out.reps[index].verdict == .fail {
            let rep = out.reps[index]
            let tolerance = max(minMatchToleranceSeconds, matchToleranceDurationFraction * rep.duration)
            let match = closestPlainRep(to: rep.bottomTime, in: plain.reps, tolerance: tolerance)
            if match?.verdict == .fail { continue }
            out.reps[index].verdict = .uncertain
            out.reps[index].uncertaintyReason = .hipMayBeHidden
        }
        return out
    }

    private static func closestPlainRep(
        to bottomTime: TimeInterval, in reps: [RepResult], tolerance: TimeInterval
    ) -> RepResult? {
        var best: RepResult?
        var bestDistance = TimeInterval.infinity
        for candidate in reps {
            let distance = abs(candidate.bottomTime - bottomTime)
            if distance <= tolerance && distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}
