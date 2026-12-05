import Foundation
import SquatCore
import SquatPipeline
@testable import SquatUI

/// Deterministic synthetic people for overlay tests (no video, no Vision). The kinematics mirror SquatCore's
/// test-only SyntheticSquat (that target is not importable here): physical units are fractions of image
/// HEIGHT, y up; ankle fixed; the thigh angle goes from 88 degrees above horizontal (standing) to the angle
/// giving the requested depth `d = (kneeY - hipY) / thigh = -sin(angle)`; cosine rep profile.
struct SyntheticLifter: Sendable {
    struct Dropout: Sendable {
        var joints: Set<Joint>
        var range: ClosedRange<TimeInterval>
        /// nil = the joints are missing; a value = they are reported with this confidence.
        var confidence: Double? = nil
    }

    var depths: [Double] = [0.4]
    var repDuration: TimeInterval = 3.0
    var holdBefore: TimeInterval = 1.0
    var holdAfter: TimeInterval = 1.0
    var rest: TimeInterval = 0.6
    /// Stands still the whole clip (ignores `depths`).
    var stationary = false
    /// Normalized x of the ankles.
    var cx = 0.5
    var confidence = 0.9
    /// Left/right separation in thigh lengths (0.05 = side view; >= 1 with `forward` < 1 reads as front-on).
    var lateral = 0.05
    /// Scale of the forward (sagittal) x offsets: 1 = side view.
    var forward = 1.0
    var dropouts: [Dropout] = []
    /// Times at which this person is absent from the candidate list entirely.
    var absent: [ClosedRange<TimeInterval>] = []

    static let thigh = 0.24, shin = 0.22, torso = 0.30, ankleY = 0.05
    static let chainJoints: [Joint] = [
        .leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
    ]

    var totalDuration: TimeInterval {
        holdBefore + Double(depths.count) * repDuration + Double(max(depths.count - 1, 0)) * rest + holdAfter
    }

    /// Nominal bottom time of rep `i` (middle of its cosine profile).
    func bottomTime(ofRep i: Int) -> TimeInterval { holdBefore + Double(i) * (repDuration + rest) + repDuration / 2 }

    private func phase(at t: TimeInterval) -> (p: Double, depth: Double) {
        guard !stationary else { return (0, 0) }
        for (i, d) in depths.enumerated() {
            let s = holdBefore + Double(i) * (repDuration + rest)
            if t >= s && t <= s + repDuration {
                let u = (t - s) / repDuration
                return (0.5 * (1 - cos(2 * .pi * u)), min(1, max(-0.99, d)))
            }
        }
        return (0, 0)
    }

    /// Keypoints at `t`, or nil when the person is absent.
    func keypoints(at t: TimeInterval, aspect: Double) -> [Joint: Keypoint]? {
        if absent.contains(where: { $0.contains(t) }) { return nil }
        let (p, depth) = phase(at: t)
        let rad = Double.pi / 180
        let standing = 88 * rad
        let theta = standing + (asin(-depth) - standing) * p
        let phi = (3 + 25 * p) * rad, psi = (3 + 32 * p) * rad
        let ankle = (x: 0.0, y: Self.ankleY)
        let knee = (x: ankle.x + Self.shin * sin(phi), y: ankle.y + Self.shin * cos(phi))
        let hip = (x: knee.x - Self.thigh * cos(theta), y: knee.y + Self.thigh * sin(theta))
        let shoulder = (x: hip.x + Self.torso * sin(psi), y: hip.y + Self.torso * cos(psi))
        let sep = lateral * Self.thigh
        func place(_ pt: (x: Double, y: Double), left: Bool, scale: Double = 1) -> (Double, Double) {
            let physical = pt.x * forward + (left ? -1 : 1) * scale * sep / 2
            return (cx + physical / aspect, pt.y)
        }
        let positions: [Joint: (Double, Double)] = [
            .leftShoulder: place(shoulder, left: true), .rightShoulder: place(shoulder, left: false),
            .leftHip: place(hip, left: true), .rightHip: place(hip, left: false),
            .leftKnee: place(knee, left: true), .rightKnee: place(knee, left: false),
            .leftAnkle: place(ankle, left: true, scale: 0.8), .rightAnkle: place(ankle, left: false, scale: 0.8),
        ]
        var out: [Joint: Keypoint] = [:]
        for joint in Self.chainJoints {
            guard let (x, y) = positions[joint] else { continue }
            var conf: Double? = confidence
            for d in dropouts where d.joints.contains(joint) && d.range.contains(t) { conf = d.confidence }
            if let conf { out[joint] = Keypoint(x: x, y: y, confidence: conf) }
        }
        return out
    }
}

enum SyntheticScene {
    static let wide = 16.0 / 9.0

    /// Candidate set at constant `fps` from 0 to the longest person's duration.
    static func candidates(
        _ people: [SyntheticLifter], fps: Double = 30, aspect: Double = wide, originalStart: TimeInterval = 0
    ) -> CandidateSet {
        let end = people.map(\.totalDuration).max() ?? 0
        var times: [TimeInterval] = []
        var k = 0
        while Double(k) / fps <= end { times.append(Double(k) / fps); k += 1 }
        let candidates = times.map { t in
            people.compactMap { $0.keypoints(at: t, aspect: aspect) }.filter { !$0.isEmpty }.map(PersonDetection.init(joints:))
        }
        return CandidateSet(times: times, candidates: candidates, imageAspectRatio: aspect, originalStartTime: originalStart)
    }

    /// A self-consistent session: report and selection come from the real pipeline for `choice`.
    static func session(
        _ set: CandidateSet, choice: SubjectChoice = .automatic,
        configuration: SquatAnalyzer.Configuration = SquatAnalyzer.Configuration()
    ) -> AnalysisSession {
        let r = PosePipeline.reportWithSelection(from: set, choice: choice, analyzer: SquatAnalyzer(configuration: configuration))
        return AnalysisSession(
            videoURL: URL(fileURLWithPath: "/fake/imports/synthetic.mov"), candidates: set, selection: r.selection,
            choice: choice, report: r.report, analyzerConfiguration: configuration)
    }

    /// The reference recomputation the builder must agree with (same calls as its contract).
    static func reference(_ session: AnalysisSession) -> (frames: [PoseFrame], analysis: AnalysisResult, trace: AnalysisTrace) {
        let frames = session.selection.poseFrames(for: session.choice, in: session.candidates)
        let r = SquatAnalyzer(configuration: session.analyzerConfiguration)
            .analyzeWithTrace(frames: frames, imageAspectRatio: session.candidates.imageAspectRatio)
        return (frames, r.result, r.trace)
    }
}
