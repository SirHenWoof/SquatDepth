import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

// P1: bounded producer/consumer between decode and the per-frame handler. Stub handler, no Vision.

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var decodedCount = 0
    private var enteredCount = 0
    private var maxAhead = 0
    private var orderIndexes: [Int] = []
    var decoded: Int { lock.withLock { decodedCount } }
    var entered: Int { lock.withLock { enteredCount } }
    var peakAhead: Int { lock.withLock { maxAhead } }
    var indexes: [Int] { lock.withLock { orderIndexes } }
    func didDecode() { lock.withLock { decodedCount += 1 } }
    /// Called at handler entry: frames decoded but not yet handed to the handler (excluding this one).
    func didEnter(_ index: Int) {
        lock.withLock {
            enteredCount += 1
            orderIndexes.append(index)
            maxAhead = max(maxAhead, decodedCount - enteredCount)
        }
    }
}

private func make(lookahead: Int, counter: Counter) -> VideoProcessor {
    var p = VideoProcessor()
    p.lookahead = lookahead
    p.decodeObserver = { _ in counter.didDecode() }
    return p
}

@Suite("VideoProcessor prefetch", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorPrefetchTests {
    @Test func orderAndTimesPreserved() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 40)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        let times = Recorder<Double>()
        let result = try await make(lookahead: 3, counter: counter).process(url: url) { f in
            counter.didEnter(f.index)
            times.append(f.time)
            return [:]
        }
        #expect(counter.indexes == Array(0..<40))
        #expect(result.poseFrames.map(\.time) == times.all)
        #expect(zip(times.all, times.all.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func slowHandlerLetsDecodeRunAheadButNeverBeyondTheBound() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        for n in [2, 3] {
            let counter = Counter()
            _ = try await make(lookahead: n, counter: counter).process(url: url) { f in
                counter.didEnter(f.index)
                try await Task.sleep(for: .milliseconds(40))
                return [:]
            }
            #expect(counter.peakAhead >= 1, "decode must overlap the handler (lookahead \(n))")
            // +1: the frame being converted when the queue is full has fired the observer already.
            #expect(counter.peakAhead <= n + 1, "never more than \(n) undelivered frames (saw \(counter.peakAhead))")
        }
    }

    @Test func lookaheadZeroIsSynchronous() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 15)
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        _ = try await make(lookahead: 0, counter: counter).process(url: url) { f in
            counter.didEnter(f.index)
            try await Task.sleep(for: .milliseconds(10))
            return [:]
        }
        #expect(counter.peakAhead == 0)
        #expect(counter.indexes == Array(0..<15))
    }

    @Test func cancelMidStreamStopsDecodeAndThrows() async throws {
        let url = try await TestVideoWriter.longLowRes(durationSeconds: 20)  // 600 frames
        defer { try? FileManager.default.removeItem(at: url) }
        let counter = Counter()
        let processor = make(lookahead: 3, counter: counter)
        let task = Task {
            try await processor.process(url: url) { f in
                counter.didEnter(f.index)
                try await Task.sleep(for: .milliseconds(20))
                return [:]
            }
        }
        while counter.entered < 5 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("must throw after cancel")
        } catch is CancellationError {
        }
        let enteredAtThrow = counter.entered
        let decodedAtThrow = counter.decoded
        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.entered == enteredAtThrow, "nothing delivered after cancel")
        #expect(counter.decoded == decodedAtThrow, "decoder stopped (no leaked reader)")
        #expect(counter.decoded < 100)
    }

    @Test func closedGateBlocksConsumerAndBoundsDecode() async throws {
        let url = try await TestVideoWriter.longLowRes(durationSeconds: 20)
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = PauseGate()
        let counter = Counter()
        let processor = make(lookahead: 2, counter: counter)
        let task = Task {
            try await processor.process(url: url) { f in
                try await gate.waitUntilOpen()  // as PosePipeline does before each Vision call
                counter.didEnter(f.index)
                return [:]
            }
        }
        while counter.entered < 3 { try await Task.sleep(for: .milliseconds(5)) }
        gate.close()
        try await Task.sleep(for: .milliseconds(200))
        let stalled = counter.entered
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.entered == stalled, "paused consumer delivers nothing")
        // delivered (incl. one blocked in the handler) + lookahead + one in conversion
        #expect(counter.decoded <= stalled + 1 + 2 + 1, "decode stays bounded while paused (\(counter.decoded))")
        task.cancel()  // cancel while paused throws promptly
        let start = ContinuousClock.now
        do {
            _ = try await task.value
            Issue.record("must throw")
        } catch is CancellationError {
        }
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func progressIsMonotonicAndEndsAtOne() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let (stream, cont) = AsyncStream<Double>.makeStream()
        let counter = Counter()
        let processor = make(lookahead: 3, counter: counter)
        async let values = collect(stream)
        _ = try await processor.process(url: url, progress: cont) { _ in
            try await Task.sleep(for: .milliseconds(5))
            return [:]
        }
        let got = try #require(await values)
        #expect(zip(got, got.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(got.last == 1.0)
    }

    @Test func fixtureResultIdenticalWithAndWithoutLookahead() async throws {
        guard let dir = ProcessInfo.processInfo.environment["SQUAT_FIXTURE_VIDEOS"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("IMG_7510.mov")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var sync = VideoProcessor(); sync.lookahead = 0
        var ahead = VideoProcessor(); ahead.lookahead = 3
        let a = try await sync.process(url: url) { f in [.nose: Keypoint(x: Double(f.index), y: f.time, confidence: 1)] }
        let b = try await ahead.process(url: url) { f in [.nose: Keypoint(x: Double(f.index), y: f.time, confidence: 1)] }
        #expect(a == b)
    }
}
