import Foundation
import Testing
@testable import SquatCore

/// Test-side replay of the analyzer's segmentation, so a test can check that a rep really is truncated
/// (not just that its verdict came out uncertain).
///
/// The trace carries exactly the analyzer's segmentation inputs: the compacted series is the frames whose
/// smoothed hip is finite (`smoothedHipY != nil`), the baseline is `baselineY` and the thigh is
/// `thighLength`. Re-running `Segmentation.segment` on them yields the analyzer's own segments; each
/// reported rep is matched to the segment whose bottom frame time equals the rep's `bottomTime`.
enum SegmentationReplay {
    /// All segments (before the knee-bend rule) the analyzer saw for this trace.
    static func segments(_ trace: AnalysisTrace, _ c: SquatAnalyzer.Configuration) -> (segments: [RepSegment], times: [Double]) {
        let usable = trace.frames.compactMap { f in f.smoothedHipY.map { (f.time, $0) } }
        let times = usable.map(\.0), hipY = usable.map(\.1)
        return (Segmentation.segment(times: times, hipY: hipY, baseline: trace.baselineY,
                                     thigh: trace.thighLength, configuration: c), times)
    }

    /// The `truncated` flag of each reported rep, in rep order; nil where no segment matches (a bug in the replay).
    static func truncatedFlags(_ result: AnalysisResult, _ trace: AnalysisTrace, _ c: SquatAnalyzer.Configuration,
                               sourceLocation: SourceLocation = #_sourceLocation) -> [Bool?] {
        let (segs, times) = segments(trace, c)
        let usable = trace.frames.compactMap(\.smoothedHipY)
        #expect(Segmentation.baseline(usable) == trace.baselineY, "replay: baseline must match the analyzer's",
                sourceLocation: sourceLocation)
        return result.reps.map { rep in segs.first { times[$0.bottom] == rep.bottomTime }?.truncated }
    }

    /// Convenience: analyzes with a trace and returns the result, trace and per-rep truncated flags.
    static func analyze(_ frames: [PoseFrame], aspect: Double, _ c: SquatAnalyzer.Configuration = .init(),
                        sourceLocation: SourceLocation = #_sourceLocation)
        -> (result: AnalysisResult, trace: AnalysisTrace, truncated: [Bool?]) {
        let traced = SquatAnalyzer(configuration: c).analyzeWithTrace(frames: frames, imageAspectRatio: aspect)
        return (traced.result, traced.trace,
                truncatedFlags(traced.result, traced.trace, c, sourceLocation: sourceLocation))
    }
}

extension SyntheticSquat {
    /// Late whole-body rise (lifter walking toward the camera, camera tilting): every joint moves up by
    /// `height` thigh lengths, ramping linearly from 0 at `start` to full at `start + ramp`, and stays up.
    /// Hip-vs-knee depth is unchanged (both move together); only the global standing baseline is inflated.
    struct Rise: Sendable {
        var start: TimeInterval
        var ramp: TimeInterval
        var height: Double
    }

    /// The frames with `rise` applied to every keypoint's y (noise, dropouts and timing unchanged).
    func frames(rise: Rise) -> [PoseFrame] {
        frames().map { f in
            let u = rise.ramp > 0 ? min(1, max(0, (f.time - rise.start) / rise.ramp)) : (f.time >= rise.start ? 1 : 0)
            let dy = u * rise.height * Self.thigh
            var kps = f.keypoints
            for (j, k) in kps { kps[j] = Keypoint(x: k.x, y: k.y + dy, confidence: k.confidence) }
            return PoseFrame(time: f.time, keypoints: kps)
        }
    }
}
