import Foundation
import Testing
@testable import SquatCore

/// T1: coverage and mean confidence are measured over PRESENT frames (non-empty keypoints), so a person who is
/// only in part of a long clip is not penalised for the frames where they are absent. Run with
/// `trimToSquats = false` to isolate the denominator change from the trimming.
@Suite("Present-frame denominators")
struct PresentFrameCoverageTests {
    private func analyzer() -> SquatAnalyzer {
        var a = SquatAnalyzer()
        a.configuration.trimToSquats = false
        return a
    }

    /// 20 s of person (8.5 s hold, one 3 s rep at the given depth, 8.5 s hold) inside `total` seconds.
    private func clip(total: TimeInterval = 140, offset: TimeInterval = 80, confidence: Double = 0.9,
                      dropouts: [SyntheticSquat.Dropout] = []) -> (frames: [PoseFrame], aspect: Double) {
        var s = SyntheticSquat()
        s.depths = [0.3]
        s.holdBefore = 8.5
        s.holdAfter = 8.5
        s.confidence = confidence
        s.dropouts = dropouts
        return (s.embedded(duration: total, offset: offset), s.aspectRatio)
    }

    @Test func personPresentFor14PercentIsAnalysed() throws {
        let (frames, aspect) = clip()
        let present = frames.filter { !$0.keypoints.isEmpty }.count
        #expect(Double(present) / Double(frames.count) < 0.15)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: aspect)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(r.sideUsed != nil)
        #expect(r.reps.count == 1)
        #expect(r.reps.first?.verdict == .pass)
    }

    @Test func highConfidencePresentFramesDoNotRaiseLowOverallConfidence() {
        let (frames, aspect) = clip(confidence: 0.9)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: aspect)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(!r.warnings.contains(.lowOverallConfidence))
    }

    @Test func lowConfidencePresentFramesStillRaiseLowOverallConfidence() {
        let (frames, aspect) = clip(confidence: 0.4)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: aspect)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(r.sideUsed != nil)
        #expect(r.warnings.contains(.lowOverallConfidence))
    }

    /// Guard: fewer than `minFrames` present frames out of thousands must not count as 100% coverage.
    @Test func fewerThanMinFramesPresentIsInsufficient() {
        let c = SquatAnalyzer().configuration
        var s = SyntheticSquat()
        s.depths = []
        let four = Array(s.frames().prefix(c.minFrames - 1))
        let frames = SyntheticSquat.embedded(in: four, duration: 140, offset: 60)
        #expect(frames.count >= 4000)
        #expect(frames.filter { !$0.keypoints.isEmpty }.count == c.minFrames - 1)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(r.warnings.contains(.insufficientData))
        #expect(r.sideUsed == nil)
        #expect(r.reps.isEmpty)
    }

    @Test func exactlyMinFramesPresentIsNotInsufficientByTheGuard() {
        let c = SquatAnalyzer().configuration
        var s = SyntheticSquat()
        s.depths = []
        let five = Array(s.frames().prefix(c.minFrames))
        let frames = SyntheticSquat.embedded(in: five, duration: 140, offset: 60)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(r.sideUsed != nil)
        #expect(r.reps.isEmpty)
    }

    /// Present for half the clip, but the leg is detected below `validConfidence` for half of that time:
    /// coverage 0.5 < 0.6. Low-confidence detections are present, so they still count against coverage.
    @Test func lowConfidencePresentFramesCountAsPresentButInvalid() {
        var s = SyntheticSquat()
        s.depths = [0.3]
        s.holdBefore = 8.5
        s.holdAfter = 8.5
        s.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 10...20, mode: .lowConfidence(0.1))]
        let total = s.totalDuration
        let frames = s.embedded(duration: total * 2, offset: total / 2)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(r.warnings.contains(.insufficientData))
        #expect(r.sideUsed == nil)
    }

    /// Counterpart: the leg is invalid for only a fifth of the present time, so coverage 0.8 passes. Over ALL
    /// frames it would be 0.4 (below 0.6), so this also needs the present-frame denominator.
    @Test func coverageIsMeasuredOverPresentFramesNotAllFrames() {
        var s = SyntheticSquat()
        s.depths = [0.3]
        s.holdBefore = 8.5
        s.holdAfter = 8.5
        s.dropouts = [.init(joints: SyntheticSquat.kneeJoints, range: 1...5, mode: .lowConfidence(0.1))]
        let total = s.totalDuration
        let frames = s.embedded(duration: total * 2, offset: total / 2)
        let r = analyzer().analyze(frames: frames, imageAspectRatio: s.aspectRatio)
        #expect(!r.warnings.contains(.insufficientData))
        #expect(r.sideUsed != nil)
    }
}
