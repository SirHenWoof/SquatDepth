import Foundation
import Testing

@testable import SquatPipeline

@Suite("VideoProbe")
struct VideoProbeTests {
    @Test func limitsConstants() {
        #expect(VideoProbe.minDuration == RecordingLimits.defaultMinClipDuration)
        #expect(VideoProbe.minDuration == 2)
        #expect(VideoProbe.maxDuration == 600)
    }

    @Test func oneSecondClipReportsOneSecond() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 10, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try await VideoProbe.probe(url)
        #expect(r.hasVideo)
        #expect(abs(r.duration - 1.0) < 0.15)
    }

    @Test func twoSecondClipReportsTwoSeconds() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 10, frameCount: 20)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try await VideoProbe.probe(url)
        #expect(r.hasVideo)
        #expect(abs(r.duration - 2.0) < 0.15)
    }

    @Test func zeroByteFileIsUnreadable() async throws {
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data()))
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoProcessorError.unreadable) { try await VideoProbe.probe(url) }
    }

    @Test func renamedTextFileIsUnreadable() async throws {
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        try Data("this is not a movie".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoProcessorError.unreadable) { try await VideoProbe.probe(url) }
    }

    @Test func truncatedFileIsUnreadable() async throws {
        let good = try await TestVideoWriter.constantFPS(fps: 10, frameCount: 20)
        defer { try? FileManager.default.removeItem(at: good) }
        let data = try Data(contentsOf: good)
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        try data.prefix(min(512, data.count / 4)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoProcessorError.unreadable) { try await VideoProbe.probe(url) }
    }

    @Test func missingFileThrowsFileNotFound() async {
        await #expect(throws: VideoProcessorError.fileNotFound) {
            try await VideoProbe.probe(TestVideoWriter.missingURL())
        }
    }

    @Test func audioOnlyHasNoVideoTrack() async throws {
        let url = try await TestVideoWriter.audioOnly(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoProcessorError.noVideoTrack) { try await VideoProbe.probe(url) }
    }

    @Test func injectedDurationOverridesAssetDuration() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 10, frameCount: 10)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try await VideoProbe.probe(url, durationProvider: { _ in 601 })
        #expect(r.duration == 601)
        #expect(r.duration > VideoProbe.maxDuration)
        #expect(r.hasVideo)
    }

    @Test func injectedDurationDoesNotMaskUnreadable() async throws {
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        try Data("nope".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VideoProcessorError.unreadable) {
            try await VideoProbe.probe(url, durationProvider: { _ in 5 })
        }
    }
}
