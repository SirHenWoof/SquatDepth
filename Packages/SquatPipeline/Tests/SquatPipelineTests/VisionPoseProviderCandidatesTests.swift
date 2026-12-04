import CoreVideo
import Foundation
import SquatCore
import Testing
import Vision
@testable import SquatPipeline

// NOTE: imports Vision, so SquatCore's joint type is written `SquatCore.Joint`.

/// Task 4 (provider part): `detectCandidates(in:)` next to the unchanged `detect(in:)` / `SubjectSelector`.
@Suite("VisionPoseProvider.detectCandidates", .avExclusive, .timeLimit(.minutes(2)))
struct VisionPoseProviderCandidatesTests {
    private func blankFrame(index: Int = 0) throws -> VideoFrame {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pb = try #require(status == kCVReturnSuccess ? buffer : nil)
        return VideoFrame(pixelBuffer: pb, time: Double(index) / 30, index: index)
    }

    @Test func frameWithoutPersonGivesNoCandidates() async throws {
        let provider = VisionPoseProvider()
        let people: [[SquatCore.Joint: Keypoint]] = try await provider.detectCandidates(in: try blankFrame())
        #expect(people.isEmpty)
    }

    @Test func detectCandidatesDoesNotDisturbDetect() async throws {
        let provider = VisionPoseProvider()
        _ = try await provider.detectCandidates(in: try blankFrame())
        let single = try await provider.detect(in: try blankFrame(index: 1))
        #expect(single.isEmpty)
    }

    @Test func cancelledTaskThrowsCancellationError() async throws {
        let provider = VisionPoseProvider()
        let frame = try blankFrame()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await provider.detectCandidates(in: frame)
        }
        task.cancel()
        switch await task.result {
        case .success: Issue.record("expected CancellationError")
        case let .failure(error): #expect(error is CancellationError, "got \(error)")
        }
    }

    @Test func realVideoCandidatesAreFlooredNormalizedAndOneDictionaryPerPerson() async throws {
        guard let url = FixturePaths.firstVideo else { return }  // local-only fixture; skipped silently without one
        let provider = VisionPoseProvider()
        let seen = Recorder<[[SquatCore.Joint: Keypoint]]>()
        _ = try await VideoProcessor().process(url: url) { frame in
            seen.append(try await provider.detectCandidates(in: frame))
            return [:]
        }
        #expect(seen.count > 10)
        let all = seen.all.flatMap { $0 }
        #expect(!all.isEmpty, "the real clip must contain at least one person")
        for person in all {
            #expect(!person.isEmpty)
            for (_, k) in person {
                #expect((0.0...1.0).contains(k.x) && (0.0...1.0).contains(k.y))
                #expect(k.confidence >= VisionJointMapping.confidenceFloor && k.confidence <= 1)
            }
        }
    }
}
