import Foundation
import SquatCore
@testable import SquatPipeline

/// Scripted scenes for the mirror-pass tests (T3). 330 frames at 30 fps; the lifter's three reps end near frame 291.
enum MirrorScene {
    static let frames = 330
    static let fps = 30.0
    static let aspect = 320.0 / 180.0
    /// Hip clearly above the knee line at the bottom: a definite `.fail`.
    static let failDepth = -0.25
    /// Hip clearly below the knee line: a definite `.pass`.
    static let passDepth = 0.4

    static func lifter(depth: Double, cx: Double = 0.6, dropouts: [ClosedRange<Int>] = []) -> SyntheticCrowd.Person {
        var p = SyntheticCrowd.Person.squatter(cx: cx, depths: [depth, depth, depth], hipKneeConfidence: nil)
        p.dropouts = dropouts
        return p
    }

    static func crowd(_ people: [SyntheticCrowd.Person]) -> SyntheticCrowd {
        SyntheticCrowd(people: people, frameCount: frames, fps: fps, aspect: aspect)
    }

    static func set(_ people: [SyntheticCrowd.Person]) -> CandidateSet { crowd(people).candidateSet() }

    /// Candidate source replaying the crowd by frame index.
    static func source(_ people: [SyntheticCrowd.Person]) -> CandidateSource {
        let perFrame = crowd(people).frames
        return { frame in frame.index < perFrame.count ? perFrame[frame.index] : [] }
    }

    /// `chosen`'s detections marked as the mirrored pass, with `plain` as the companion.
    static func mirrored(_ chosen: CandidateSet, plain: [[PersonDetection]]) -> CandidateSet {
        var s = chosen
        s.pass = .mirrored
        s.plainCandidates = plain
        return s
    }

    static func nobody(_ count: Int = frames) -> [[PersonDetection]] { Array(repeating: [], count: count) }

    static func clip() async throws -> URL {
        try await TestVideoWriter.constantFPS(fps: fps, frameCount: frames, width: 320, height: 180)
    }

    static func verdicts(_ a: AnalysisResult) -> [DepthVerdict] { a.reps.map(\.verdict) }

    static func person(_ hipX: Double, hipY: Double = 0.5, joints: [SquatCore.Joint] = [.leftHip, .rightHip]) -> PersonDetection {
        PersonDetection(joints: Dictionary(uniqueKeysWithValues: joints.map { ($0, Keypoint(x: hipX, y: hipY, confidence: 0.9)) }))
    }
}
