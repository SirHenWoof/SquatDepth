import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import SquatCore
import Synchronization
import Testing
@testable import SquatPipeline

/// M5 C5: `LiveFramingPipeline` with fake detectors. FAILING FIRST: the stub drops every frame and `finish()`
/// does not end the stream (every wait below is bounded, so the stub fails instead of hanging).
@Suite("LiveFramingPipeline", .serialized, .timeLimit(.minutes(2)))
struct LiveFramingPipelineTests {
    // MARK: helpers

    struct DetectorError: Error {}

    /// A standing side-view lifter, all joints confident.
    static let lifter: [Joint: Keypoint] = [
        .nose: Keypoint(x: 0.50, y: 0.88, confidence: 0.9), .neck: Keypoint(x: 0.50, y: 0.80, confidence: 0.9),
        .leftShoulder: Keypoint(x: 0.49, y: 0.78, confidence: 0.9), .rightShoulder: Keypoint(x: 0.51, y: 0.78, confidence: 0.9),
        .leftHip: Keypoint(x: 0.49, y: 0.55, confidence: 0.9), .rightHip: Keypoint(x: 0.51, y: 0.55, confidence: 0.9),
        .leftKnee: Keypoint(x: 0.52, y: 0.33, confidence: 0.9), .rightKnee: Keypoint(x: 0.53, y: 0.33, confidence: 0.9),
        .leftAnkle: Keypoint(x: 0.50, y: 0.12, confidence: 0.9), .rightAnkle: Keypoint(x: 0.51, y: 0.12, confidence: 0.9),
    ]

    /// Detector double: records the frames it sees, sleeps `delay`, throws on the listed call numbers (1-based).
    final class FakeDetector: Sendable {
        struct Call: Sendable { var time: TimeInterval; var width: Int; var height: Int; var format: OSType }
        private let calls = Mutex<[Call]>([])
        private let inFlight = Atomic<Int>(0)
        private let maxInFlight = Atomic<Int>(0)
        private let identities = Mutex<[ObjectIdentifier]>([])
        let delay: Duration
        let failOn: Set<Int>
        let people: [[Joint: Keypoint]]

        init(delay: Duration = .milliseconds(5), failOn: Set<Int> = [], people: [[Joint: Keypoint]] = [LiveFramingPipelineTests.lifter]) {
            self.delay = delay
            self.failOn = failOn
            self.people = people
        }

        var all: [Call] { calls.withLock { $0 } }
        var count: Int { calls.withLock { $0.count } }
        var peakConcurrency: Int { maxInFlight.load(ordering: .sequentiallyConsistent) }
        var seenBuffers: [ObjectIdentifier] { identities.withLock { $0 } }

        var detector: LiveFramingPipeline.Detector {
            { [self] frame in try await self.detect(frame) }
        }

        func detect(_ frame: VideoFrame) async throws -> [[Joint: Keypoint]] {
            let b = frame.pixelBuffer
            let n = calls.withLock {
                $0.append(Call(time: frame.time, width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b),
                               format: CVPixelBufferGetPixelFormatType(b)))
                return $0.count
            }
            identities.withLock { $0.append(ObjectIdentifier(b)) }
            let now = inFlight.add(1, ordering: .sequentiallyConsistent).newValue
            _ = maxInFlight.max(now, ordering: .sequentiallyConsistent)
            defer { inFlight.subtract(1, ordering: .sequentiallyConsistent) }
            try? await Task.sleep(for: delay)
            if failOn.contains(n) { throw DetectorError() }
            return people
        }
    }

    /// Drains `observations` in the background; `finished` flips when the stream ends.
    final class Collector: Sendable {
        private let items = Mutex<[FramingObservation]>([])
        private let done = Atomic<Bool>(false)
        private let task = Mutex<Task<Void, Never>?>(nil)

        init(_ stream: AsyncStream<FramingObservation>) {
            let t = Task { [self] in
                for await o in stream { self.items.withLock { $0.append(o) } }
                self.done.store(true, ordering: .sequentiallyConsistent)
            }
            task.withLock { $0 = t }
        }

        var all: [FramingObservation] { items.withLock { $0 } }
        var count: Int { items.withLock { $0.count } }
        var finished: Bool { done.load(ordering: .sequentiallyConsistent) }
        func cancel() { task.withLock { $0?.cancel() } }
    }

    /// Polls `condition` every 5 ms; false on timeout.
    @discardableResult
    static func wait(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    static let landscape90 = TestVideoWriter.transform(width: 1920, height: 1080, rotationDegrees: 90)

    // MARK: order and content

    @Test func observationsArriveInTimestampOrder() async throws {
        let fake = FakeDetector(delay: .milliseconds(15))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        var fed: [TimeInterval] = []
        for i in 0..<40 {
            let time = 10 + Double(i) * 0.2  // every frame clears the 1/8 s interval; in-flight ones are dropped
            let buffer = try TestPixelBuffers.solidBGRA(width: 1920, height: 1080)
            if pipeline.process(pixelBuffer: buffer, transform: Self.landscape90, time: time) { fed.append(time) }
            try await Task.sleep(for: .milliseconds(8))
        }
        await Self.wait { fake.count == fed.count && collector.count == fed.count }
        pipeline.finish()
        #expect(await Self.wait { collector.finished }, "finish() must end the stream")

        let times = collector.all.map(\.time)
        #expect(fed.count >= 10, "accepted \(fed.count) of 40")
        #expect(times.count >= 10, "observations \(times.count)")
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 }, "not strictly increasing: \(times)")
        #expect(Set(times).isSubset(of: Set(fed)), "observation times must be fed timestamps")
        #expect(fake.all.allSatisfy { $0.width == 360 && $0.height == 640 && $0.format == kCVPixelFormatType_32BGRA },
                "detector must get upright 360x640 BGRA: \(fake.all.prefix(3))")
    }

    /// The observation is exactly FramingAssessor's output for the detected people, the DOWNSCALED frame's aspect
    /// (portrait 360/640), the frame time and the gravity provider's vector.
    @Test func observationIsTheAssessorOutputWithAspectTimeAndGravity() async throws {
        let gravity = GravityVector(x: 0.1, y: -0.98, z: -0.15)
        let other: [Joint: Keypoint] = Self.lifter.mapValues { Keypoint(x: $0.x - 0.3, y: $0.y, confidence: $0.confidence) }
        let fake = FakeDetector(people: [Self.lifter, other])
        let pipeline = LiveFramingPipeline(gravity: { gravity }, detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        #expect(pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 1920, height: 1080),
                                 transform: Self.landscape90, time: 3.25))
        #expect(await Self.wait { collector.count == 1 })
        let expected = FramingAssessor.assess(people: [Self.lifter, other], aspect: 360.0 / 640.0, time: 3.25,
                                              gravity: gravity)
        #expect(collector.all.first == expected)
        #expect(collector.all.first?.personCount == 2)
        #expect(collector.all.first?.rollDegrees != nil, "gravity must be merged")
        pipeline.finish()
    }

    @Test func withoutGravityProviderTiltIsUnknown() async throws {
        let fake = FakeDetector()
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: 1)
        #expect(await Self.wait { collector.count == 1 })
        #expect(collector.all.first?.rollDegrees == nil)
        #expect(collector.all.first?.pitchDegrees == nil)
        #expect(collector.all.first == FramingAssessor.assess(people: [Self.lifter], aspect: 640.0 / 360.0, time: 1))
        pipeline.finish()
    }

    /// A custom FramingConfiguration is passed through to the assessor.
    @Test func configurationIsPassedToTheAssessor() async throws {
        var config = FramingConfiguration()
        config.topMargin = 0.2  // nose at 0.88 is now "cut off"
        let fake = FakeDetector()
        let pipeline = LiveFramingPipeline(configuration: config, detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: 1)
        #expect(await Self.wait { collector.count == 1 })
        #expect(collector.all.first?.headInFrame == false)
        pipeline.finish()
    }

    // MARK: throttling and buffer ownership

    /// 200 ms detector fed at 30 fps for 2 s: single flight caps it at ~5 calls/s, never two at once, and no
    /// capture buffer outlives its `process` call (counter of live buffers via their release callback).
    @Test func slowDetectorAtThirtyFPSIsThrottledAndHoldsNoCaptureBuffer() async throws {
        let fake = FakeDetector(delay: .milliseconds(200))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        let counter = CaptureBufferCounter()
        let clock = ContinuousClock()
        let start = clock.now
        var accepted = 0
        var heldAfterProcess: [Int] = []
        for i in 0..<60 {
            let elapsed = clock.now - start
            let t = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let ok = try autoreleasepool { () throws -> Bool in
                let buffer = try counter.make(width: 1920, height: 1080)
                return pipeline.process(pixelBuffer: buffer, transform: Self.landscape90, time: t)
            }
            if ok { accepted += 1 }
            heldAfterProcess.append(counter.alive)
            let next = start + .microseconds(33_333 * (i + 1))
            if next > clock.now { try await Task.sleep(until: next, clock: clock) }
        }
        let seconds = Double((clock.now - start).components.seconds) + 0.0001
            + Double((clock.now - start).components.attoseconds) / 1e18
        await Self.wait { collector.count == accepted }

        let calls = fake.count
        print("live throttle: \(calls) detector calls, \(accepted) accepted in \(seconds) s; held after process: \(Set(heldAfterProcess))")
        #expect(calls >= 4, "detector starved: \(calls) calls in \(seconds) s")
        #expect(Double(calls) <= 5 * seconds + 2, "\(calls) calls in \(seconds) s exceeds ~5/s")
        #expect(fake.peakConcurrency == 1, "at most one detection in flight")
        #expect(accepted == calls, "every accepted frame reaches the detector exactly once")
        #expect(counter.maxAliveIncludingNew <= 1, "more than one capture buffer alive at once")
        #expect(heldAfterProcess.allSatisfy { $0 == 0 }, "capture buffer still held after process returned: \(heldAfterProcess)")
        #expect(counter.made == 60)
        pipeline.finish()
    }

    /// The live path must never hand the capture buffer itself to the detector, even when no rotation or
    /// downscale is needed (identity 320x240): it is copied, then released.
    @Test func detectorNeverReceivesTheCaptureBufferItself() async throws {
        let fake = FakeDetector(delay: .milliseconds(100))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        let counter = CaptureBufferCounter()
        var inputID: ObjectIdentifier?
        let ok = try autoreleasepool { () throws -> Bool in
            let buffer = try counter.make(width: 320, height: 240)
            inputID = ObjectIdentifier(buffer)
            return pipeline.process(pixelBuffer: buffer, transform: .identity, time: 0)
        }
        #expect(ok)
        #expect(counter.alive == 0, "capture buffer held during inference")
        #expect(await Self.wait { collector.count == 1 })
        #expect(fake.all.first.map { [$0.width, $0.height] } == [320, 240], "never upscaled")
        #expect(!fake.seenBuffers.contains { $0 == inputID }, "detector got the capture buffer")
        pipeline.finish()
    }

    /// Proves the pipeline's OWN autoreleasepool: camera-like IOSurface pool with allocation threshold 2, NO outer
    /// autoreleasepool, slow (100 ms) detector, ~30 frames at 30 fps. Frames are paced with a blocking sleep and the
    /// next buffer is allocated right after `process` returns, with no `await` in between, so no Swift-concurrency
    /// job boundary can drain an autorelease pool on the pipeline's behalf. Any capture buffer kept alive past
    /// `process` makes an allocation fail with kCVReturnWouldExceedAllocationThreshold.
    @Test func tinyCapturePoolStaysAllocatableWithoutAnOuterAutoreleasepool() async throws {
        let fake = FakeDetector(delay: .milliseconds(100))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        let pool = try ThresholdedCapturePool(width: 1920, height: 1080, threshold: 2)
        let accepted = Self.feedFromPoolSynchronously(pipeline, pool: pool, frames: 30)
        print("tiny pool: accepted \(accepted.accepted) of \(accepted.statuses.count); statuses \(Set(accepted.statuses))")
        #expect(accepted.statuses.count == 30, "stopped early: allocation failed at frame \(accepted.statuses.count - 1)")
        #expect(accepted.statuses.allSatisfy { $0 == kCVReturnSuccess },
                "pool statuses \(accepted.statuses) (kCVReturnWouldExceedAllocationThreshold = \(kCVReturnWouldExceedAllocationThreshold))")
        #expect(accepted.accepted >= 3, "too few frames accepted (\(accepted.accepted)) to exercise the downscale path")
        await Self.wait { collector.count == accepted.accepted }
        pipeline.finish()
    }

    /// Synchronous feeding loop (no awaits): allocate from `pool`, `process`, drop, block ~33 ms, repeat.
    /// Stops at the first failed allocation. Returns every allocation status and the accepted count.
    static func feedFromPoolSynchronously(_ pipeline: LiveFramingPipeline, pool: ThresholdedCapturePool,
                                          frames: Int) -> (statuses: [CVReturn], accepted: Int) {
        let start = Date()
        var statuses: [CVReturn] = []
        var accepted = 0
        for i in 0..<frames {
            let (status, buffer) = pool.make()
            statuses.append(status)
            guard let buffer else { break }
            if pipeline.process(pixelBuffer: buffer, transform: landscape90, time: Date().timeIntervalSince(start)) {
                accepted += 1
            }
            let next = start.addingTimeInterval(Double(i + 1) / 30)
            let wait = next.timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
        return (statuses, accepted)
    }

    /// `process` must not block the capture queue on inference: with a 200 ms detector one call (rotation + downscale
    /// of a 1080p frame included) returns in under 50 ms. Measured on a fresh pipeline (first call also builds the
    /// downscaler) and on a later accepted call; bound 50 ms, generous next to a typical render of a few ms.
    @Test func processReturnsQuicklyWhileTheDetectorIsSlow() async throws {
        let fake = FakeDetector(delay: .milliseconds(200))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        let clock = ContinuousClock()
        var durations: [Duration] = []
        for (i, t) in [0.0, 1.0].enumerated() {
            let buffer = try TestPixelBuffers.solidBGRA(width: 1920, height: 1080)
            var ok = false
            durations.append(clock.measure {
                ok = pipeline.process(pixelBuffer: buffer, transform: Self.landscape90, time: t)
            })
            #expect(ok, "frame \(i) refused")
            let target = i + 1
            #expect(await Self.wait { collector.count == target }, "observation \(i)")
        }
        print("process durations with a 200 ms detector: \(durations)")
        for (i, d) in durations.enumerated() {
            #expect(d < .milliseconds(50), "process call \(i) took \(d) (bound 50 ms): it must not wait for the detector")
        }
        pipeline.finish()
    }

    @Test func minIntervalIsAdjustableAndApplied() async throws {
        let fake = FakeDetector(delay: .milliseconds(1))
        let pipeline = LiveFramingPipeline(minInterval: LiveFrameGate.previewInterval, detector: fake.detector)
        #expect(pipeline.minInterval == LiveFrameGate.previewInterval)
        pipeline.minInterval = LiveFrameGate.recordingInterval
        #expect(pipeline.minInterval == LiveFrameGate.recordingInterval)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        var accepted: [TimeInterval] = []
        for i in 0...10 {
            let t = Double(i) / 10
            if pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: t) {
                accepted.append(t)
                let target = accepted.count
                #expect(await Self.wait { collector.count == target }, "observation for \(t)")
            }
        }
        #expect(accepted == [0, 0.3, 0.6, 0.9], "1/4 s interval by frame timestamp")
        pipeline.finish()
    }

    // MARK: errors, finish, buffering

    @Test func detectorErrorDropsThatFrameAndTheStreamContinues() async throws {
        let fake = FakeDetector(failOn: [1, 3])
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        var accepted: [TimeInterval] = []
        for i in 0..<5 {
            let t = Double(i)
            #expect(pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: t),
                    "frame \(i) refused: a detector error must still release the gate")
            accepted.append(t)
            let target = i + 1
            #expect(await Self.wait { fake.count == target })
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await Self.wait { collector.count == 3 })
        #expect(collector.all.map(\.time) == [1, 3, 4], "calls 1 and 3 (t = 0, 2) failed and were dropped")
        #expect(!collector.finished)
        pipeline.finish()
    }

    @Test func finishEndsTheStreamAndRefusesLaterFrames() async throws {
        let fake = FakeDetector()
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        pipeline.finish()
        #expect(await Self.wait { collector.finished }, "finish() must end the stream")
        #expect(!pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: 0))
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.count == 0)
    }

    /// finish() during a detection: the stream ends, and the late result is not yielded.
    @Test func finishDuringDetectionDoesNotYieldTheLateResult() async throws {
        let fake = FakeDetector(delay: .milliseconds(200))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        #expect(pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: 0))
        #expect(await Self.wait { fake.count == 1 })
        pipeline.finish()
        #expect(await Self.wait { collector.finished })
        try await Task.sleep(for: .milliseconds(300))
        #expect(collector.count == 0)
    }

    /// `.bufferingNewest(1)`: a slow consumer gets the latest observation, not a backlog.
    @Test func streamKeepsOnlyTheNewestObservation() async throws {
        let fake = FakeDetector(delay: .milliseconds(1))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        for i in 0..<4 {
            #expect(pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 640, height: 360), transform: .identity, time: Double(i)))
            let target = i + 1
            await Self.wait { fake.count == target }
            try await Task.sleep(for: .milliseconds(50))  // let the result be yielded and the gate released
        }
        pipeline.finish()
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        #expect(await Self.wait { collector.finished })
        #expect(collector.all.map(\.time) == [3])
    }

    // MARK: inputs

    /// Switching camera (or rotation) mid-session: a new transform/size rebuilds the downscaler.
    @Test func transformChangeRebuildsTheDownscaler() async throws {
        let fake = FakeDetector(delay: .milliseconds(1))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 1920, height: 1080), transform: Self.landscape90, time: 0)
        #expect(await Self.wait { collector.count == 1 })
        pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 1920, height: 1080), transform: .identity, time: 1)
        #expect(await Self.wait { collector.count == 2 })
        pipeline.process(pixelBuffer: try TestPixelBuffers.solidBGRA(width: 1280, height: 720), transform: .identity, time: 2)
        #expect(await Self.wait { collector.count == 3 })
        #expect(fake.all.map { [$0.width, $0.height] } == [[360, 640], [640, 360], [640, 360]])
        pipeline.finish()
    }

    @Test func sampleBufferInputUsesItsPresentationTime() async throws {
        let fake = FakeDetector(delay: .milliseconds(1))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let collector = Collector(pipeline.observations)
        defer { collector.cancel() }
        let sample = try Self.sampleBuffer(try TestPixelBuffers.solidBGRA(width: 1920, height: 1080),
                                           time: CMTime(value: 5, timescale: 2))
        #expect(pipeline.process(sampleBuffer: sample, transform: Self.landscape90))
        #expect(await Self.wait { collector.count == 1 })
        #expect(collector.all.first?.time == 2.5)
        #expect(fake.all.first.map { [$0.width, $0.height] } == [360, 640])
        pipeline.finish()
    }

    @Test func sampleBufferWithInvalidTimeIsDropped() async throws {
        let fake = FakeDetector(delay: .milliseconds(1))
        let pipeline = LiveFramingPipeline(detector: fake.detector)
        let sample = try Self.sampleBuffer(try TestPixelBuffers.solidBGRA(width: 640, height: 360), time: .invalid)
        #expect(!pipeline.process(sampleBuffer: sample, transform: .identity))
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.count == 0)
        pipeline.finish()
    }

    static func sampleBuffer(_ pixelBuffer: CVPixelBuffer, time: CMTime) throws -> CMSampleBuffer {
        let format = try CMVideoFormatDescription(imageBuffer: pixelBuffer)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: timing)
    }
}

/// Real Vision through the live pipeline (default detector).
@Suite("LiveFramingPipeline with Vision", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct LiveFramingPipelineVisionTests {
    @Test func blankFrameGivesNoPerson() async throws {
        let pipeline = LiveFramingPipeline()  // default detector = Vision detectCandidates
        let collector = LiveFramingPipelineTests.Collector(pipeline.observations)
        defer { collector.cancel() }
        let buffer = try TestPixelBuffers.solidBGRA(width: 1920, height: 1080)
        #expect(pipeline.process(pixelBuffer: buffer, transform: LiveFramingPipelineTests.landscape90, time: 0))
        #expect(await LiveFramingPipelineTests.wait(timeout: .seconds(20)) { collector.count == 1 })
        let obs = try #require(collector.all.first)
        #expect(obs.personCount == 0)
        #expect(obs.headInFrame == nil && obs.feetInFrame == nil, "nobody: unknown, never good")
        pipeline.finish()
    }

    /// LOCAL-ONLY: raw (un-rotated) frames of the first fixture clip with its preferredTransform, as the camera
    /// would deliver them. Skipped (message printed) when Fixtures/videos is missing.
    @Test func fixtureFramesFindTheLifter() async throws {
        guard let url = FixturePaths.firstVideo else {
            print("SKIPPED: no local fixture video in \(FixturePaths.videos.path)")
            return
        }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let transform = try await track.load(.preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        #expect(reader.startReading())
        defer { reader.cancelReading() }

        let pipeline = LiveFramingPipeline()
        let collector = LiveFramingPipelineTests.Collector(pipeline.observations)
        defer { collector.cancel() }
        var fed = 0
        var index = 0
        while fed < 6, let sample = output.copyNextSampleBuffer() {
            defer { index += 1 }
            guard index % 15 == 0 else { continue }
            #expect(pipeline.process(sampleBuffer: sample, transform: transform))
            fed += 1
            let target = fed
            #expect(await LiveFramingPipelineTests.wait(timeout: .seconds(20)) { collector.count == target })
        }
        let counts = collector.all.map(\.personCount)
        print("live fixture \(url.lastPathComponent): personCount per sampled frame \(counts)")
        #expect(fed >= 1)
        #expect(counts.contains { $0 >= 1 }, "\(url.lastPathComponent): nobody found in \(counts)")
        pipeline.finish()
    }
}
