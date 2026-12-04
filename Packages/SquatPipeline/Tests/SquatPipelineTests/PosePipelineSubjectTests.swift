import CoreVideo
import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Task 4: the three-stage pipeline with an injected candidate source and generated clips.
/// FAILING FIRST: the stubs ignore the source and return empty values.
@Suite("PosePipeline subject selection", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct PosePipelineSubjectTests {
    private let fps = 30.0
    private let frames = 330
    private let aspect = 320.0 / 180.0
    private struct SourceFailure: Error, Equatable {}

    /// Candidate source replaying a scripted crowd by frame index.
    private func source(_ crowd: SyntheticCrowd) -> CandidateSource {
        let perFrame = crowd.frames
        return { frame in frame.index < perFrame.count ? perFrame[frame.index] : [] }
    }

    private func crowd(_ people: [SyntheticCrowd.Person], order: SyntheticCrowd.Order = .natural, frameCount: Int? = nil) -> SyntheticCrowd {
        SyntheticCrowd(people: people, frameCount: frameCount ?? frames, fps: fps, aspect: aspect, order: order)
    }

    private func clip(_ frameCount: Int? = nil) async throws -> URL {
        try await TestVideoWriter.constantFPS(fps: fps, frameCount: frameCount ?? frames, width: 320, height: 180)
    }

    private func direct(_ crowd: SyntheticCrowd, person: Int) -> AnalysisResult {
        SquatAnalyzer().analyze(frames: crowd.expectedPoseFrames(person: person), imageAspectRatio: crowd.aspect)
    }

    private func expectSame(_ a: AnalysisResult, _ b: AnalysisResult, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(a.reps.count == b.reps.count, "rep count", sourceLocation: sourceLocation)
        #expect(Set(a.warnings.map { "\($0)" }) == Set(b.warnings.map { "\($0)" }), "warnings", sourceLocation: sourceLocation)
        #expect(a.sideUsed == b.sideUsed, sourceLocation: sourceLocation)
        for (x, y) in zip(a.reps, b.reps) {
            #expect(x.verdict == y.verdict, sourceLocation: sourceLocation)
            #expect(abs(x.bottomTime - y.bottomTime) < 0.02, sourceLocation: sourceLocation)
            #expect(abs(x.confidence - y.confidence) < 0.05, sourceLocation: sourceLocation)
        }
    }

    // MARK: generator sanity (guards the reps the pipeline tests expect)

    @Test func theSyntheticLifterAloneIsAnalyzedAsThreePassingReps() {
        let c = crowd([.squatter(hipKneeConfidence: nil)])
        let result = direct(c, person: 0)
        #expect(result.reps.count == 3)
        #expect(result.reps.allSatisfy { $0.verdict == .pass })
        #expect(direct(crowd([.bystander()]), person: 0).reps.isEmpty)
    }

    // MARK: report(videoAt:) picks the lifter, not the bystander

    @Test func reportReturnsTheSquattersRepsNotTheBystanders() async throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)], order: .shuffled(seed: 6))
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        #expect(report.analysis.reps.count == 3)
        #expect(report.analysis.reps.allSatisfy { $0.verdict == .pass })
        expectSame(report.analysis, direct(c, person: 1))
        #expect(report.diagnostics.frameCount == frames)
        #expect(report.diagnostics.detectionRate > 0.5)
    }

    @Test func reportIsDeterministicAcrossRuns() async throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        let second = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        #expect(first.analysis.reps.count == 3)
        #expect(first.analysis == second.analysis)
    }

    @Test func singleNonSquattingPersonIsNotRegressed() async throws {
        let c = crowd([.bystander(cx: 0.5)])
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        #expect(report.diagnostics.framesWithLegDetected == frames, "the single person must be chosen")
        expectSame(report.analysis, direct(c, person: 0))
    }

    @Test func bystanderOnlyWithAmbiguousCompanionYieldsInsufficientDataNotAGuess() async throws {
        // Two non-squatters (bending bystander + a static lifter): nothing may be guessed.
        let lifter = SyntheticCrowd.Person.bystander(cx: 0.6, scale: 0.9, confidence: 0.6)
        let c = crowd([.bendingBystander(), lifter])
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let debug = try await PosePipeline.debugReport(videoAt: url, candidateSource: source(c))
        #expect(debug.selection.tracks.count == 2)
        #expect(debug.selection.status == .ambiguous || debug.selection.status == .none)
        #expect(debug.poseFrames.count == frames && debug.poseFrames.allSatisfy { $0.keypoints.isEmpty })
        #expect(debug.report.analysis.reps.isEmpty)
        #expect(debug.report.analysis.warnings.contains(.insufficientData))
        #expect(debug.report.diagnostics.framesWithLegDetected == 0)
    }

    // MARK: debugReport

    @Test func debugReportPoseFramesAreTheChosenTracksFrames() async throws {
        var squatter = SyntheticCrowd.Person.squatter(hipKneeConfidence: nil)
        squatter.dropouts = [100...130]
        let c = crowd([.bystander(), squatter], order: .reversed)
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let debug = try await PosePipeline.debugReport(videoAt: url, candidateSource: source(c))
        let expected = c.expectedPoseFrames(person: 1)
        try #require(debug.poseFrames.count == frames)
        #expect(debug.poseFrames.map(\.keypoints) == expected.map(\.keypoints))
        for (a, b) in zip(debug.poseFrames, expected) { #expect(abs(a.time - b.time) < 1e-3) }
        #expect(abs(debug.imageAspectRatio - aspect) < 1e-6)
        #expect(debug.selection.status == .chosen)
        #expect(debug.selection.tracks.count >= 2)
        #expect(debug.selection.autoChoice != nil)
        #expect(debug.report.analysis.reps.count == 3)
    }

    @Test func debugReportAnalysisEqualsReportAnalysis() async throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        let debug = try await PosePipeline.debugReport(videoAt: url, candidateSource: source(c))
        #expect(report.analysis.reps.count == 3)
        #expect(debug.report.analysis == report.analysis)
    }

    @Test func debugReportInitStaysSourceCompatibleWithEmptySelection() {
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: [], imageAspectRatio: 1)
        let d = DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: 0, framesWithLegDetected: 0, detectionRate: 0, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: [], imageAspectRatio: 1, configuration: analyzer.configuration)
        #expect(d.selection == .empty)
        #expect(d.selection.status == .none && d.selection.tracks.isEmpty)
    }

    // MARK: stage 1 / stage 3

    @Test func detectCandidatesKeepsEveryCandidateWithTimesAndAspect() async throws {
        let c = crowd([.bystander(), .squatter(), .bendingBystander(cx: 0.35)], order: .shuffled(seed: 2), frameCount: 60)
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: 60, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        try #require(set.candidates.count == 60)
        #expect(set.times.count == 60)
        #expect(abs((set.times.first ?? 9) - 0) < 1e-6)
        #expect(abs((set.times.last ?? 0) - 59.0 / 30.0) < 1e-3)
        #expect(abs(set.originalStartTime - 0) < 1e-3)
        #expect(abs(set.imageAspectRatio - aspect) < 1e-6)
        let expected = c.candidateSet()
        for f in 0..<60 {
            #expect(set.candidates[f].count == expected.candidates[f].count)
            for det in expected.candidates[f] { #expect(set.candidates[f].contains(det), "frame \(f)") }
        }
    }

    @Test func detectCandidatesTimesFollowVideoProcessorPolicyForOffsetClip() async throws {
        // A clip whose first PTS is nonzero: VideoProcessor keeps AVAssetReader's extra leading frame at
        // PTS 0 (60 frames -> 61). Expectations come from an independent VideoProcessor pass, not constants.
        let c = crowd([.bystander(), .squatter()], frameCount: 70)
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: 60, width: 320, height: 180, startTime: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let ref = try await VideoProcessor().process(url: url) { _ in [:] }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        try #require(ref.poseFrames.count >= 60)
        #expect(set.candidates.count == ref.poseFrames.count)
        #expect(set.times.count == ref.poseFrames.count)
        for (t, f) in zip(set.times, ref.poseFrames) { #expect(abs(t - f.time) < 1e-6) }
        #expect(abs(set.originalStartTime - ref.originalStartTime) < 1e-6)
        #expect(abs((set.times.first ?? 9) - 0) < 1e-9)
        // Candidates are still passed through per frame index.
        let expected = c.candidateSet()
        for f in 0..<set.candidates.count {
            #expect(set.candidates[f].count == expected.candidates[f].count, "frame \(f)")
        }
    }

    @Test func detectCandidatesReportsPortraitAspect() async throws {
        let c = crowd([.bystander()], frameCount: 10)
        let url = try await TestVideoWriter.portrait(frameCount: 10, fps: fps, width: 640, height: 360)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        #expect(set.candidates.count == 10)
        #expect(abs(set.imageAspectRatio - 360.0 / 640.0) < 0.01)
    }

    @Test func candidateSetHoldsNoPixelBuffers() async throws {
        func holdsBuffer(_ value: Any, depth: Int = 0) -> Bool {
            let name = String(reflecting: type(of: value))
            if name.contains("CVPixelBuffer") || name.contains("CVBuffer") || name.contains("CVImageBuffer") || name.contains("VideoFrame") {
                return true
            }
            guard depth < 8 else { return false }
            return Mirror(reflecting: value).children.prefix(3).contains { holdsBuffer($0.value, depth: depth + 1) }
        }
        let c = crowd([.bystander(), .squatter()], frameCount: 40)
        let url = try await clip(40)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        try #require(set.candidates.count == 40, "must have run the source")
        #expect(!holdsBuffer(set))
        #expect(!String(reflecting: CandidateSet.self).contains("CVPixelBuffer"))
    }

    @Test func reportFromCandidateSetReanalyzesWithoutAVideo() async throws {
        // Two lifters with different rep counts: automatic is ambiguous; each override picks its own reps.
        let a = SyntheticCrowd.Person.squatter(cx: 0.3, depths: [0.4, 0.4, 0.4], scale: 0.9, hipKneeConfidence: nil)
        let b = SyntheticCrowd.Person.squatter(cx: 0.7, depths: [0.4, 0.4], scale: 0.9, hipKneeConfidence: nil)
        let c = crowd([a, b])
        let set = c.candidateSet()
        let auto = PosePipeline.report(from: set)
        #expect(auto.analysis.reps.isEmpty)
        #expect(auto.analysis.warnings.contains(.insufficientData))
        #expect(auto.diagnostics.frameCount == frames)

        func point(_ person: Int, frame: Int) throws -> SubjectChoice {
            let kp = try #require(c.truth(person: person, frame: frame))
            let hip = try #require(kp[.leftHip])
            return .point(x: hip.x, y: hip.y, frameIndex: frame)
        }
        let onA = PosePipeline.report(from: set, choice: try point(0, frame: 100))
        let onB = PosePipeline.report(from: set, choice: try point(1, frame: 100))
        #expect(onA.analysis.reps.count == 3)
        #expect(onB.analysis.reps.count == 2)
        expectSame(onA.analysis, direct(c, person: 0))
        expectSame(onB.analysis, direct(c, person: 1))

        let sel = SubjectSelection.select(from: set)
        let idB = try #require(CrowdCheck.trackID(for: 1, in: sel.tracks, crowd: c))
        #expect(PosePipeline.report(from: set, choice: .track(idB)).analysis.reps.count == 2)
        #expect(PosePipeline.report(from: set, choice: .track(424_242)).analysis.reps.isEmpty)
    }

    @Test func reportFromCandidatesMatchesReportFromVideo() async throws {
        let c = crowd([.bystander(), .squatter(hipKneeConfidence: nil)])
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: source(c))
        let staged = PosePipeline.report(from: set)
        let full = try await PosePipeline.report(videoAt: url, candidateSource: source(c))
        #expect(staged.analysis.reps.count == 3)
        #expect(staged.analysis == full.analysis)
        #expect(staged.diagnostics.frameCount == full.diagnostics.frameCount)
        #expect(staged.diagnostics.framesWithLegDetected == full.diagnostics.framesWithLegDetected)
        #expect(abs(staged.diagnostics.originalStartTime - full.diagnostics.originalStartTime) < 1e-9)
    }

    // MARK: cancellation, errors, progress

    private func waitUntil(timeout: Double = 5, _ condition: @Sendable () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func cancellationStillPropagatesThroughDetectCandidates() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = Recorder<Int>()
        let slow: CandidateSource = { frame in
            calls.append(frame.index)
            try await Task.sleep(for: .milliseconds(20))
            return []
        }
        let task = Task { try await PosePipeline.detectCandidates(videoAt: url, candidateSource: slow) }
        #expect(await waitUntil { calls.count >= 3 }, "the injected source must be called")
        task.cancel()
        let result = await task.result
        switch result {
        case .success: Issue.record("expected CancellationError, got a result")
        case let .failure(error): #expect(error is CancellationError, "got \(error)")
        }
        #expect(calls.count < frames, "must stop early")
    }

    @Test func cancellationStillPropagatesThroughReportAndDebugReport() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        for debug in [false, true] {
            let calls = Recorder<Int>()
            let slow: CandidateSource = { frame in
                calls.append(frame.index)
                try await Task.sleep(for: .milliseconds(20))
                return []
            }
            let task = Task {
                if debug { _ = try await PosePipeline.debugReport(videoAt: url, candidateSource: slow) }
                else { _ = try await PosePipeline.report(videoAt: url, candidateSource: slow) }
            }
            #expect(await waitUntil { calls.count >= 3 }, "source must be called (debug \(debug))")
            task.cancel()
            let result = await task.result
            switch result {
            case .success: Issue.record("expected CancellationError (debug \(debug))")
            case let .failure(error): #expect(error is CancellationError, "got \(error)")
            }
        }
    }

    @Test func sourceErrorsPropagateUnchanged() async throws {
        let url = try await clip(10)
        defer { try? FileManager.default.removeItem(at: url) }
        let failing: CandidateSource = { _ in throw SourceFailure() }
        await #expect(throws: SourceFailure.self) {
            _ = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: failing)
        }
        await #expect(throws: SourceFailure.self) {
            _ = try await PosePipeline.report(videoAt: url, candidateSource: failing)
        }
    }

    @Test func missingFileStillThrowsFileNotFound() async {
        let missing = TestVideoWriter.missingURL()
        let src: CandidateSource = { _ in [] }
        await #expect(throws: VideoProcessorError.fileNotFound) {
            _ = try await PosePipeline.detectCandidates(videoAt: missing, candidateSource: src)
        }
    }

    @Test func progressIsReportedAndFinished() async throws {
        let c = crowd([.bystander()], frameCount: 30)
        let url = try await clip(30)
        defer { try? FileManager.default.removeItem(at: url) }
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        let set = try await PosePipeline.detectCandidates(videoAt: url, progress: continuation, candidateSource: source(c))
        #expect(set.candidates.count == 30)
        let values = await collect(stream, timeout: 2)
        #expect(values != nil, "progress stream must be finished")
        #expect(values?.last == 1.0)
    }

    @Test func noCandidatesAnywhereGivesEmptyFramesAndInsufficientData() async throws {
        let url = try await clip(30)
        defer { try? FileManager.default.removeItem(at: url) }
        let none: CandidateSource = { _ in [] }
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: none)
        #expect(set.candidates.count == 30)
        #expect(set.candidates.allSatisfy { $0.isEmpty })
        let report = PosePipeline.report(from: set)
        #expect(report.analysis.warnings.contains(.insufficientData))
        #expect(report.diagnostics.framesWithLegDetected == 0 && report.diagnostics.frameCount == 30)
    }
}
