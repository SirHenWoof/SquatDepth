import AVFoundation
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

/// T1.4b: `LiveVideoAnalyzer` probes the file before Vision runs.
@Suite("LiveVideoAnalyzer probe (T1.4b)")
struct VideoProbeAnalyzerTests {
    /// Counts candidate-source (Vision stand-in) calls.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private static func run(_ analyzer: LiveVideoAnalyzer, _ url: URL) async throws -> AnalysisSession {
        var continuation: AsyncStream<Double>.Continuation!
        _ = AsyncStream<Double> { continuation = $0 }
        return try await analyzer.analyze(videoAt: url, progress: continuation)
    }

    private static func analyzer(_ counter: Counter, duration: (@Sendable (URL) async throws -> TimeInterval)? = nil)
        -> LiveVideoAnalyzer
    {
        LiveVideoAnalyzer(
            candidateSource: { _ in counter.bump(); return [] }, probeDurationProvider: duration)
    }

    @Test func oneSecondClipIsTooShortAndVisionNeverRuns() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 30, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        await #expect(throws: AnalysisFailure.tooShort) { try await Self.run(Self.analyzer(counter), url) }
        #expect(counter.count == 0)
    }

    @Test func twoSecondClipPasses() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 60, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        let session = try await Self.run(Self.analyzer(counter), url)
        #expect(session.videoURL == url)
        #expect(counter.count > 0)
    }

    @Test func overTenMinutesIsTooLongAndVisionNeverRuns() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 60, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        await #expect(throws: AnalysisFailure.tooLong) {
            try await Self.run(Self.analyzer(counter, duration: { _ in 601 }), url)
        }
        #expect(counter.count == 0)
    }

    @Test func exactlyTenMinutesIsAccepted() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 60, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        _ = try await Self.run(Self.analyzer(counter, duration: { _ in 600 }), url)
        #expect(counter.count > 0)
    }

    @Test func corruptFileIsUnreadable() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("corrupt-\(UUID()).mov")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        await #expect(throws: VideoProcessorError.unreadable) { try await Self.run(Self.analyzer(counter), url) }
        #expect(counter.count == 0)
    }

    /// Writes a 3 s silent AAC .m4a and CLOSES it before returning: an open `AVAudioFile` has not written
    /// its moov atom yet, so analyzing it while the writer lives would race (unreadable instead of noVideoTrack).
    private static func writeAudioOnly() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID()).m4a")
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
        let frames = AVAudioFrameCount(3 * file.processingFormat.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
        file.close()  // explicit; the function scope also ends the writer's lifetime before the caller reads
        return url
    }

    @Test func audioOnlyFileHasNoVideoTrack() async throws {
        let url = try Self.writeAudioOnly()
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        await #expect(throws: VideoProcessorError.noVideoTrack) { try await Self.run(Self.analyzer(counter), url) }
        #expect(counter.count == 0)
    }

    enum BadFile: String, CaseIterable, Sendable { case zeroByte, renamedText, truncated }

    /// Zero-byte, renamed-text and truncated files are rejected by the probe: `.unreadable`, Vision never runs,
    /// so there is no partial verdict.
    @Test(arguments: BadFile.allCases)
    func badFileIsUnreadableWithNoPartialVerdict(kind: BadFile) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(kind.rawValue)-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        switch kind {
        case .zeroByte:
            #expect(FileManager.default.createFile(atPath: url.path, contents: Data()))
        case .renamedText:
            try Data("this is not a movie".utf8).write(to: url)
        case .truncated:
            let good = try await TinyVideoWriter.write(frameCount: 60, fps: 30)
            defer { try? FileManager.default.removeItem(at: good) }
            let data = try Data(contentsOf: good)
            try data.prefix(min(512, data.count / 4)).write(to: url)
        }
        let counter = Counter()
        await #expect(throws: VideoProcessorError.unreadable) { try await Self.run(Self.analyzer(counter), url) }
        #expect(counter.count == 0)
    }

    @Test func missingFileIsFileNotFound() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).mov")
        await #expect(throws: VideoProcessorError.fileNotFound) {
            try await Self.run(Self.analyzer(Counter()), url)
        }
    }

    @Test func progressIsFinishedWhenProbeRejects() async throws {
        let url = try await TinyVideoWriter.write(frameCount: 30, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        var continuation: AsyncStream<Double>.Continuation!
        let stream = AsyncStream<Double> { continuation = $0 }
        let collector = Task { for await _ in stream {}; return true }
        _ = try? await Self.analyzer(Counter()).analyze(videoAt: url, progress: continuation)
        #expect(await collector.value)  // returns only if the stream was finished
    }
}
