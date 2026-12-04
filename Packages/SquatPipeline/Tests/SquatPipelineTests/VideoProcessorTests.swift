import AVFoundation
import CoreVideo
import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

// All tests use a stub per-frame closure (no Vision). Videos are generated on the fly.

private let processor = VideoProcessor()
private let noKeypoints: VideoProcessor.FrameHandler = { _ in [:] }

private struct FrameInfo: Sendable {
    var width: Int
    var height: Int
    var pixelFormat: OSType
    var quadrants: [UInt32]
    var time: Double
}

private func info(_ f: VideoFrame) -> FrameInfo {
    FrameInfo(
        width: CVPixelBufferGetWidth(f.pixelBuffer), height: CVPixelBufferGetHeight(f.pixelBuffer),
        pixelFormat: CVPixelBufferGetPixelFormatType(f.pixelBuffer),
        quadrants: TestVideoWriter.displayQuadrantPixels(f.pixelBuffer), time: f.time)
}

/// Independent reader pass: presentation timestamps (seconds) of every frame in the file.
private func referencePTS(_ url: URL) async throws -> [Double] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    reader.add(out)
    #expect(reader.startReading())
    var pts: [Double] = []
    while let sb = out.copyNextSampleBuffer() { pts.append(CMSampleBufferGetPresentationTimeStamp(sb).seconds) }
    return pts
}

private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

// MARK: - Orientation

@Suite("VideoProcessor orientation", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorOrientationTests {
    @Test func portraitVideoIsDeliveredPostRotationAndUpright() async throws {
        let url = try await TestVideoWriter.portrait()  // stored 640x360, rotated 90 degrees
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        let result = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        #expect(seen.count == 10)
        #expect(result.imageAspectRatio < 1)
        #expect(abs(result.imageAspectRatio - 360.0 / 640.0) < 0.01)
        for f in seen.all {
            #expect(f.width == 360 && f.height == 640, "frame must be post-rotation 360x640, got \(f.width)x\(f.height)")
            #expect(f.pixelFormat == kCVPixelFormatType_32BGRA)
            for (got, want) in zip(f.quadrants, TestVideoWriter.expectedDisplayQuadrants) {
                #expect(TestVideoWriter.isClose(got, want), "frame is not upright (quadrant color mismatch)")
            }
        }
    }

    @Test(arguments: [0, 90, 180, 270])
    func everyRotationIsNormalizedToUpright(degrees: Int) async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 4, rotationDegrees: degrees)
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        let result = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        let portrait = degrees % 180 != 0
        #expect(seen.count == 4)
        #expect(portrait ? result.imageAspectRatio < 1 : result.imageAspectRatio > 1)
        for f in seen.all {
            #expect(portrait ? (f.width == 360 && f.height == 640) : (f.width == 640 && f.height == 360))
            for (got, want) in zip(f.quadrants, TestVideoWriter.expectedDisplayQuadrants) {
                #expect(TestVideoWriter.isClose(got, want), "rotation \(degrees): frame is not upright")
            }
        }
    }

    @Test func aspectRatioMatchesDeliveredFrames() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 3, width: 480, height: 320)
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        let result = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        let f = try #require(seen.all.first)
        #expect(abs(result.imageAspectRatio - Double(f.width) / Double(f.height)) < 1e-9)
        #expect(abs(result.imageAspectRatio - 1.5) < 0.01)
    }
}

// MARK: - Timing

@Suite("VideoProcessor timing", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorTimingTests {
    @Test func variableFrameRateTimesEqualNormalizedPTSAndAreMonotonic() async throws {
        // Every gap >= 0.04 s so the 30 fps cap keeps every frame.
        let ts: [Double] = [0, 0.04, 0.10, 0.25, 0.29, 0.50, 0.90, 1.00, 1.40, 1.45, 2.30]
        let url = try await TestVideoWriter.variableFPS(timestamps: ts)
        defer { remove(url) }
        let handlerTimes = Recorder<Double>()
        let result = try await processor.process(url: url) { f in
            handlerTimes.append(f.time)
            return [:]
        }
        let times = result.poseFrames.map(\.time)
        #expect(times.count == ts.count)
        for (t, expected) in zip(times, ts) { #expect(abs(t - expected) < 0.002, "time \(t) != PTS \(expected)") }
        for (a, b) in zip(times, times.dropFirst()) { #expect(b > a, "times must be strictly increasing") }
        #expect(handlerTimes.all == times, "handler must see the same normalized times as the result")
    }

    @Test func firstPTSIsNormalizedToZeroAndOriginalStartIsKept() async throws {
        // A clip whose container timeline starts with a gap (first real frame at 1.5 s). Expectations come
        // from an independent reader pass, since AVAssetReader decides what the first PTS is.
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 30, startTime: 1.5)
        defer { remove(url) }
        let ref = try await referencePTS(url)
        let first = try #require(ref.first)
        let result = try await processor.process(url: url, handler: noKeypoints)
        #expect(abs(try #require(result.poseFrames.first).time) < 1e-9, "first kept frame must be at exactly 0")
        #expect(abs(result.originalStartTime - first) < 0.002)
        // Last kept frame's normalized time == its source PTS minus the original start.
        let last = try #require(result.poseFrames.last)
        #expect(abs(last.time - ((ref.last ?? 0) - first)) < 0.002)
    }

    @Test func sixtyFPSSourceIsThinnedToAboutThirty() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 60, frameCount: 120)  // 2 s
        defer { remove(url) }
        let result = try await processor.process(url: url, handler: noKeypoints)
        let times = result.poseFrames.map(\.time)
        #expect((57...63).contains(times.count), "expected ~60 frames from 2 s at <=30 fps, got \(times.count)")
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        #expect((gaps.min() ?? 0) >= 0.030, "no two kept frames closer than ~1/30 s")
        #expect((gaps.max() ?? 1) <= 0.045, "thinning must be by time, not leave large holes")
        // Thinned frames keep their true PTS (not renumbered).
        for t in times {
            let k = (t * 60).rounded()
            #expect(abs(t * 60 - k) < 0.1, "time \(t) is not a source PTS")
        }
    }

    @Test(arguments: [30.0, 24.0])
    func sourceAtOrBelowCapIsNotThinned(fps: Double) async throws {
        let url = try await TestVideoWriter.constantFPS(fps: fps, frameCount: Int(fps * 2))
        defer { remove(url) }
        let result = try await processor.process(url: url, handler: noKeypoints)
        #expect(result.poseFrames.count == Int(fps * 2), "a \(fps) fps source must keep every frame")
    }

    @Test func resultHasOnePoseFramePerHandlerCallWithHandlerKeypoints() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 6)
        defer { remove(url) }
        let result = try await processor.process(url: url) { f in
            [.nose: Keypoint(x: 0.5, y: Double(f.index) / 10, confidence: 0.9)]
        }
        #expect(result.poseFrames.count == 6)
        for (i, pf) in result.poseFrames.enumerated() {
            #expect(pf.keypoints[.nose]?.y == Double(i) / 10)
        }
    }

    @Test func handlerErrorPropagates() async throws {
        struct Boom: Error {}
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 5)
        defer { remove(url) }
        await #expect(throws: Boom.self) {
            _ = try await processor.process(url: url) { _ in throw Boom() }
        }
    }
}

// MARK: - Size

@Suite("VideoProcessor downsampling", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorDownsampleTests {
    @Test func ultraHDLandscapeIsDownsampledToAtMost1280() async throws {
        let url = try await TestVideoWriter.ultraHD()
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        let result = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        #expect(seen.count == 6)
        for f in seen.all {
            #expect(max(f.width, f.height) <= 1280, "got \(f.width)x\(f.height)")
            #expect(max(f.width, f.height) >= 1000, "should be downsampled to ~1280, not tiny")
            #expect(abs(Double(f.width) / Double(f.height) - 16.0 / 9.0) < 0.02, "aspect ratio preserved")
            for (got, want) in zip(f.quadrants, TestVideoWriter.expectedDisplayQuadrants) {
                #expect(TestVideoWriter.isClose(got, want))
            }
        }
        #expect(abs(result.imageAspectRatio - 16.0 / 9.0) < 0.02)
    }

    @Test func ultraHDPortraitIsDownsampledAfterRotation() async throws {
        let url = try await TestVideoWriter.ultraHD(frameCount: 4, rotationDegrees: 90)
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        let result = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        for f in seen.all {
            #expect(f.height <= 1280 && f.height >= 1000 && f.width < f.height, "got \(f.width)x\(f.height)")
        }
        #expect(abs(result.imageAspectRatio - 9.0 / 16.0) < 0.02)
    }

    @Test func smallVideoIsNotUpscaled() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 3, width: 320, height: 180)
        defer { remove(url) }
        let seen = Recorder<FrameInfo>()
        _ = try await processor.process(url: url) { f in
            seen.append(info(f))
            return [:]
        }
        let f = try #require(seen.all.first)
        #expect(f.width == 320 && f.height == 180)
    }
}

// MARK: - Progress

@Suite("VideoProcessor progress", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorProgressTests {
    @Test func progressIsMonotonicWithinUnitIntervalEndsAtOneAndFinishes() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 90)
        defer { remove(url) }
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        async let collected = collect(stream)
        _ = try await processor.process(url: url, progress: continuation, handler: noKeypoints)
        let values = try #require(await collected, "progress stream was never finished")
        #expect(!values.isEmpty)
        for v in values { #expect((0.0...1.0).contains(v), "progress \(v) outside 0...1") }
        for (a, b) in zip(values, values.dropFirst()) { #expect(b >= a, "progress went backwards: \(a) -> \(b)") }
        #expect(values.last == 1.0)
        #expect(values.count >= 3, "progress should be reported incrementally, not just at the end")
    }

    @Test func progressStreamFinishesWhenProcessingFails() async throws {
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        async let collected = collect(stream)
        _ = try? await processor.process(url: TestVideoWriter.missingURL(), progress: continuation, handler: noKeypoints)
        let values = await collected
        #expect(values != nil, "progress stream must finish on error")
        for v in values ?? [] { #expect((0.0...1.0).contains(v)) }
    }
}

// MARK: - Cancellation

@Suite("VideoProcessor cancellation", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorCancellationTests {
    @Test func cancellingStopsReadingPromptlyAndThrowsCancellationError() async throws {
        let totalFrames = 300
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: totalFrames, width: 320, height: 180)
        defer { remove(url) }
        let processed = Recorder<Int>()
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        async let collected = collect(stream)

        let finished = Recorder<Bool>()
        let task = Task {
            defer { finished.append(true) }
            return try await processor.process(url: url, progress: continuation) { f in
                processed.append(f.index)
                // Deliberately NOT cancellation-aware: after cancel this returns immediately, so the
                // processor itself must notice the cancellation and stop.
                try? await Task.sleep(for: .milliseconds(5))
                return [:]
            }
        }
        while processed.count < 5 && finished.count == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        task.cancel()
        let atCancel = processed.count

        do {
            _ = try await task.value
            Issue.record("process must throw after cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        let final = processed.count
        #expect(final < totalFrames, "processing continued to the end (\(final)/\(totalFrames))")
        #expect(final - atCancel <= 5, "kept processing \(final - atCancel) frames after cancel")
        #expect(await collected != nil, "progress stream must finish on cancellation")
    }

    @Test func alreadyCancelledTaskDoesNoWork() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 60, width: 320, height: 180)
        defer { remove(url) }
        let processed = Recorder<Int>()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await processor.process(url: url) { f in
                processed.append(f.index)
                return [:]
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(processed.count <= 1)
    }
}

// MARK: - Errors

@Suite("VideoProcessor errors", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorErrorTests {
    @Test func audioOnlyFileThrowsNoVideoTrack() async throws {
        let url = try await TestVideoWriter.audioOnly()
        defer { remove(url) }
        await #expect(throws: VideoProcessorError.noVideoTrack) {
            _ = try await processor.process(url: url, handler: noKeypoints)
        }
    }

    @Test func corruptFileThrowsUnreadable() async throws {
        let url = try TestVideoWriter.corrupt()
        defer { remove(url) }
        await #expect(throws: VideoProcessorError.unreadable) {
            _ = try await processor.process(url: url, handler: noKeypoints)
        }
    }

    @Test func missingFileThrowsFileNotFound() async {
        await #expect(throws: VideoProcessorError.fileNotFound) {
            _ = try await processor.process(url: TestVideoWriter.missingURL(), handler: noKeypoints)
        }
    }

    @Test func handlerIsNeverCalledOnError() async throws {
        let called = Recorder<Int>()
        _ = try? await processor.process(url: TestVideoWriter.missingURL()) { f in
            called.append(f.index)
            return [:]
        }
        #expect(called.count == 0)
    }
}

// MARK: - Streaming / memory

private final class WeakBuffer: @unchecked Sendable {
    weak var buffer: CVPixelBuffer?
    init(_ b: CVPixelBuffer) { buffer = b }
}

private final class BufferTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var tracked: [WeakBuffer] = []
    private var maxSeen = 0

    func record(_ buffer: CVPixelBuffer) {
        lock.withLock {
            tracked.append(WeakBuffer(buffer))
            let alive = Set(tracked.compactMap { $0.buffer }.map { ObjectIdentifier($0) }).count
            maxSeen = max(maxSeen, alive)
        }
    }

    var maxAlive: Int { lock.withLock { maxSeen } }
}

@Suite("VideoProcessor streaming", .avExclusive, .timeLimit(.minutes(20)))
struct VideoProcessorStreamingTests {
    @Test func liveDeliveredPixelBuffersStayBounded() async throws {
        let url = try await TestVideoWriter.longLowRes(durationSeconds: 10)  // 300 frames
        defer { remove(url) }
        let tracker = BufferTracker()
        let result = try await processor.process(url: url) { f in
            tracker.record(f.pixelBuffer)
            return [:]
        }
        let maxAlive = tracker.maxAlive
        #expect(result.poseFrames.count == 300)
        #expect(maxAlive >= 1)
        #expect(maxAlive <= 8, "up to \(maxAlive) delivered pixel buffers alive at once; processor is retaining frames")
    }

    /// ~5 minute clip (9000 frames). Opt-in: set SQUAT_SLOW_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SQUAT_SLOW_TESTS"] != nil,
                   "slow: set SQUAT_SLOW_TESTS=1 to run the 5 minute streaming memory test"))
    func fiveMinuteClipMemoryGrowthIsBounded() async throws {
        let url = try await TestVideoWriter.longLowRes(durationSeconds: 300)
        defer { remove(url) }
        let baseline = currentFootprintBytes()
        let peak = Recorder<Int>()
        let result = try await processor.process(url: url) { f in
            if f.index % 250 == 0 { peak.append(currentFootprintBytes()) }
            return [:]
        }
        #expect(result.poseFrames.count >= 8900)
        let growthMB = Double((peak.all.max() ?? baseline) - baseline) / 1_048_576
        // Buffering all 9000 frames of 320x180 BGRA alone would be ~2 GB.
        #expect(growthMB < 150, "memory grew by \(Int(growthMB)) MB while streaming; frames are being buffered")
    }
}
