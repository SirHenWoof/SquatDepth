import Foundation
import SquatCore
import SquatPipeline

/// Outcome of building the overlay for a session.
enum OverlayBuildResult: Sendable, Equatable {
    /// The overlay model (possibly with every frame empty, e.g. ambiguous / no subject).
    case ready(OverlayTimeline)
    /// The recomputed analysis differs from `session.report.analysis`, or the trace frame times differ
    /// from `session.candidates.times`: draw NO overlay (plain video).
    case mismatch
}

/// Pure, nonisolated, synchronous builder (D2). Callers run it off the main actor.
enum OverlayTimelineBuilder {
    /// Rebuilds the trace for the session's subject and turns it into an `OverlayTimeline`:
    /// 1. `frames = session.selection.poseFrames(for: session.choice, in: session.candidates)`;
    ///    `(analysis, trace) = SquatAnalyzer(configuration: session.analyzerConfiguration)
    ///    .analyzeWithTrace(frames:imageAspectRatio: session.candidates.imageAspectRatio)`.
    /// 2. `analysis != session.report.analysis` -> `.mismatch`; `trace.frames.map(\.time) !=
    ///    session.candidates.times` -> `.mismatch`.
    /// 3. One `OverlayFrame` per trace frame (same order and ANALYSED time):
    ///    - joints: the chosen subject's RAW keypoints (`frames[i].keypoints`, not interpolated) of the two
    ///      `SkeletonTopology.chain(side:)` chains with `confidence >= configuration.validConfidence`
    ///      (inclusive); `isMeasuredSide` = side == `trace.sideUsed` (false for both when sideUsed is nil);
    ///    - segments: consecutive chain pairs (shoulder-hip, hip-knee, knee-ankle) whose two joints both
    ///      pass, `from`/`to` in chain order; a weak joint leaves a gap;
    ///    - hole frames (`trace.frames[i].isHole`): no joints, no segments, no lines;
    ///    - `hasDetection` = the subject's raw keypoints on that frame are non-empty;
    ///    - lines only when NOT verdict-suppressed, NOT a hole, and the RAW measured-side hip and knee
    ///      (`trace.frames[i].hip/knee`) are both present with confidence >= validConfidence:
    ///      `kneeLineY = trace.depthLineY(at: i, configuration:)`, `hipLineY = trace.frames[i].smoothedHipY`;
    ///    - `phase` and `repIndex` copied from the trace.
    /// 4. `timeOffset = session.candidates.originalStartTime`; `verdictsSuppressed` = frontViewSuspected;
    ///    `markers = OverlayMarkerPolicy.markers(for: analysis, spans: trace.repSpans(), timeOffset:)`.
    /// Ambiguous / no subject (`poseFrames` all empty): `.ready` with every frame empty and no markers.
    static func build(session: AnalysisSession) -> OverlayBuildResult {
        let configuration = session.analyzerConfiguration
        let poseFrames = session.selection.poseFrames(for: session.choice, in: session.candidates)
        let (analysis, trace) = SquatAnalyzer(configuration: configuration)
            .analyzeWithTrace(frames: poseFrames, imageAspectRatio: session.candidates.imageAspectRatio)
        guard analysis == session.report.analysis else { return .mismatch }
        guard trace.frames.map(\.time) == session.candidates.times, trace.frames.count == poseFrames.count else {
            return .mismatch
        }

        let suppressed = analysis.warnings.contains(.frontViewSuspected)
        let offset = session.candidates.originalStartTime

        // Ambiguous / no subject: plain video. Frames still exist (one per analysed time) so lookups and
        // frame stepping work; nothing is drawn and there are no markers.
        if poseFrames.allSatisfy({ $0.keypoints.isEmpty }) {
            let empty = session.candidates.times.map { OverlayFrame(time: $0) }
            return .ready(OverlayTimeline(frames: empty, markers: [], timeOffset: offset, verdictsSuppressed: suppressed))
        }

        let valid = configuration.validConfidence
        let frames = trace.frames.enumerated().map { i, f in
            overlayFrame(
                f, index: i, raw: poseFrames[i].keypoints, trace: trace, configuration: configuration,
                validConfidence: valid, linesAllowed: !suppressed)
        }
        let markers = OverlayMarkerPolicy.markers(for: analysis, spans: trace.repSpans(), timeOffset: offset)
        return .ready(OverlayTimeline(frames: frames, markers: markers, timeOffset: offset, verdictsSuppressed: suppressed))
    }

    // MARK: - One frame

    private static func overlayFrame(
        _ f: FrameTrace, index: Int, raw: [Joint: Keypoint], trace: AnalysisTrace,
        configuration: SquatAnalyzer.Configuration, validConfidence: Double, linesAllowed: Bool
    ) -> OverlayFrame {
        var out = OverlayFrame(time: f.time, isHole: f.isHole, hasDetection: !raw.isEmpty, phase: f.phase, repIndex: f.repIndex)
        guard !f.isHole else { return out }

        func passes(_ k: Keypoint?) -> Bool { (k?.confidence ?? -1) >= validConfidence }

        // The other side first, the measured side last so it draws on top.
        let sides: [Side] = trace.sideUsed == .left ? [.right, .left] : [.left, .right]
        for side in sides {
            let measured = side == trace.sideUsed
            let chain = SkeletonTopology.chain(side: side)
            for joint in chain {
                guard let k = raw[joint], passes(k) else { continue }
                out.joints.append(OverlayJoint(joint: joint, point: NormalizedPoint(x: k.x, y: k.y), isMeasuredSide: measured))
            }
            for (a, b) in zip(chain, chain.dropFirst()) {
                guard let ka = raw[a], let kb = raw[b], passes(ka), passes(kb) else { continue }
                out.segments.append(OverlaySegment(
                    from: a, to: b, a: NormalizedPoint(x: ka.x, y: ka.y), b: NormalizedPoint(x: kb.x, y: kb.y),
                    isMeasuredSide: measured))
            }
        }

        // Lines only where the analyzer actually measured this frame from raw (not interpolated) joints.
        if linesAllowed, passes(f.hip), passes(f.knee) {
            out.kneeLineY = trace.depthLineY(at: index, configuration: configuration)
            out.hipLineY = f.smoothedHipY
        }
        return out
    }
}
