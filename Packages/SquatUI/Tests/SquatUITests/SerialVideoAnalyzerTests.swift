import Foundation
import Testing
@testable import SquatUI

private struct SerialInnerError: Error, Equatable {}

private func serialURL(_ name: String) -> URL { URL(fileURLWithPath: "/serial/\(name).mov") }

/// One call to an analyzer, with its progress stream drained in the background.
private struct SerialRun {
    let task: Task<AnalysisSession, Error>
    let progress: Task<[Double], Never>

    init(_ analyzer: any VideoAnalyzing, _ name: String) {
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        progress = Task {
            var values: [Double] = []
            for await v in stream { values.append(v) }
            return values
        }
        task = Task { try await analyzer.analyze(videoAt: serialURL(name), progress: continuation) }
    }

    /// The call's result, or nil (with an issue) when it does not end in time.
    func outcome(_ what: String, sourceLocation: SourceLocation = #_sourceLocation)
        async -> Result<AnalysisSession, Error>? {
        let shot = OneShot()
        Task { _ = await task.result; shot.fire(true) }
        guard await awaitShot(shot, "\(what) to end", sourceLocation: sourceLocation) else { return nil }
        return await task.result
    }

    /// Every progress value, or nil (with an issue) when the stream is never finished.
    func progressValues(sourceLocation: SourceLocation = #_sourceLocation) async -> [Double]? {
        let shot = OneShot()
        Task { _ = await progress.value; shot.fire(true) }
        guard await awaitShot(shot, "progress stream to finish", sourceLocation: sourceLocation) else { return nil }
        return await progress.value
    }
}

private extension Result {
    var serialSucceeded: Bool { if case .success = self { true } else { false } }
    var serialError: Error? { if case let .failure(e) = self { e } else { nil } }
}

/// Records the waiting callbacks of several callers, in delivery order.
private final class SerialWaitLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    private var waiters: [(entry: String, shot: OneShot)] = []

    var all: [String] { lock.withLock { entries } }

    func callback(_ tag: String) -> @MainActor @Sendable (Bool) -> Void {
        { waiting in self.add("\(tag):\(waiting)") }
    }

    private func add(_ entry: String) {
        let ready: [OneShot] = lock.withLock {
            entries.append(entry)
            let ready = waiters.filter { $0.entry == entry }.map(\.shot)
            waiters.removeAll { $0.entry == entry }
            return ready
        }
        ready.forEach { $0.fire(true) }
    }

    @discardableResult
    func wait(_ entry: String, sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        await awaitSignal("waiting callback \(entry)", sourceLocation: sourceLocation) { shot in
            let already = lock.withLock { () -> Bool in
                if entries.contains(entry) { return true }
                waiters.append((entry, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }
}

/// Inner analyzer for the race test: counts overlapping runs; the URL named "hold" waits for `release()`.
private final class SerialProbeAnalyzer: VideoAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    private var gate = OneShot()
    private var entered = OneShot()

    var maxConcurrent: Int { lock.withLock { peak } }
    func arm() { lock.withLock { gate = OneShot(); entered = OneShot() } }
    /// Suspends until the "hold" run is inside the inner analyzer.
    func waitForHolder() async -> Bool { await awaitShot(lock.withLock { entered }, "the holding run to start") }
    func release() { lock.withLock { gate }.fire(true) }

    func analyze(videoAt url: URL, progress: AsyncStream<Double>.Continuation) async throws -> AnalysisSession {
        defer { progress.finish() }
        let gate = lock.withLock { () -> OneShot in
            active += 1
            peak = max(peak, active)
            return self.gate
        }
        defer { lock.withLock { active -= 1 } }
        if url.lastPathComponent == "hold.mov" {
            lock.withLock { entered }.fire(true)
            _ = await gate.wait()
        }
        await Task.yield()
        return Fixtures.session()
    }
}

/// Long enough for a wrongly started inner call to show up; correct code does not depend on it.
private func serialSettle() async { try? await Task.sleep(for: .milliseconds(100)) }

@Suite("SerialVideoAnalyzer")
struct SerialVideoAnalyzerTests {
    @Test func singleCallPassesThroughSessionAndProgress() async throws {
        let fake = FakeAnalyzer()
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        let run = SerialRun(serial.reportingWaiting(log.callback("a")), "a")
        await fake.waitForCalls(1)
        fake.send(0.25)
        fake.send(0.75)
        let session = Fixtures.session()
        fake.complete(session)
        let result = await run.outcome("a")
        #expect(try result?.get() == session)
        #expect(await run.progressValues() == [0.25, 0.75])
        #expect(fake.urls == [serialURL("a")])
        #expect(log.all.isEmpty, "a free slot reports no waiting")
    }

    @Test func directCallsNeverRunTwoInnerCallsAtOnce() async {
        let fake = FakeAnalyzer()
        let serial = SerialVideoAnalyzer(fake)
        let runs = [SerialRun(serial, "a"), SerialRun(serial, "b")]
        await fake.waitForCalls(1)
        await serialSettle()
        #expect(fake.callCount == 1)
        fake.complete(Fixtures.session(), call: 0)
        await fake.waitForCalls(2)
        fake.complete(Fixtures.session(), call: 1)
        for run in runs { #expect(await run.outcome("run")?.serialSucceeded == true) }
    }

    @Test func queuedCallersRunOneAtATimeInArrivalOrder() async {
        let fake = FakeAnalyzer()
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        var runs = [SerialRun(serial, "a")]
        await fake.waitForCalls(1)
        // Separate adapters and the same queue; each is queued before the next one starts.
        for name in ["b", "c", "d"] {
            runs.append(SerialRun(serial.reportingWaiting(log.callback(name)), name))
            guard await log.wait("\(name):true") else { return }
        }
        for i in 0..<4 {
            await fake.waitForCalls(i + 1)
            await serialSettle()
            #expect(fake.callCount == i + 1, "only one inner call at a time")
            fake.complete(Fixtures.session(), call: i)
            #expect(await runs[i].outcome("run \(i)")?.serialSucceeded == true)
        }
        #expect(fake.urls == ["a", "b", "c", "d"].map(serialURL))
    }

    @Test func waitingCallbackIsTrueThenFalseOnceEach() async {
        let fake = FakeAnalyzer()
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        let first = SerialRun(serial.reportingWaiting(log.callback("a")), "a")
        await fake.waitForCalls(1)
        let second = SerialRun(serial.reportingWaiting(log.callback("b")), "b")
        guard await log.wait("b:true") else { return }
        #expect(log.all == ["b:true"])
        fake.complete(Fixtures.session(), call: 0)
        await log.wait("b:false")
        await fake.waitForCalls(2)
        fake.complete(Fixtures.session(), call: 1)
        _ = await first.outcome("a")
        _ = await second.outcome("b")
        await serialSettle()
        #expect(log.all == ["b:true", "b:false"])
    }

    @Test func cancellingAWaitingCallerEndsItWithoutCallingInner() async {
        let fake = FakeAnalyzer()
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        let first = SerialRun(serial, "a")
        await fake.waitForCalls(1)
        let second = SerialRun(serial.reportingWaiting(log.callback("b")), "b")
        guard await log.wait("b:true") else { return }
        let third = SerialRun(serial.reportingWaiting(log.callback("c")), "c")
        guard await log.wait("c:true") else { return }

        second.task.cancel()
        // "a" is still running: the cancelled caller must not wait for the slot.
        let result = await second.outcome("the cancelled waiting call")
        #expect(result?.serialError is CancellationError)
        #expect(await second.progressValues() == [])
        await log.wait("b:false")
        #expect(fake.callCount == 1)

        // The rest of the queue is unaffected.
        fake.complete(Fixtures.session(), call: 0)
        await fake.waitForCalls(2)
        fake.complete(Fixtures.session(), call: 1)
        #expect(await first.outcome("a")?.serialSucceeded == true)
        #expect(await third.outcome("c")?.serialSucceeded == true)
        #expect(fake.urls == [serialURL("a"), serialURL("c")])
    }

    @Test func cancellingTheRunningCallFreesTheSlotOnlyAfterInnerReturns() async {
        let fake = FakeAnalyzer(honorsCancellation: false)
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        let first = SerialRun(serial, "a")
        await fake.waitForCalls(1)
        let second = SerialRun(serial.reportingWaiting(log.callback("b")), "b")
        guard await log.wait("b:true") else { return }

        first.task.cancel()
        await fake.waitForCancellation(call: 0)  // the cancel reaches the inner run
        await serialSettle()
        #expect(fake.callCount == 1, "the inner run has not returned yet")
        #expect(log.all == ["b:true"])

        fake.fail(CancellationError(), call: 0)
        await fake.waitForCalls(2)
        fake.complete(Fixtures.session(), call: 1)
        #expect(await first.outcome("a")?.serialError is CancellationError)
        #expect(await second.outcome("b")?.serialSucceeded == true)
    }

    @Test func innerErrorPassesThroughAndFreesTheSlot() async {
        let fake = FakeAnalyzer()
        let log = SerialWaitLog()
        let serial = SerialVideoAnalyzer(fake)
        let first = SerialRun(serial, "a")
        await fake.waitForCalls(1)
        let second = SerialRun(serial.reportingWaiting(log.callback("b")), "b")
        guard await log.wait("b:true") else { return }
        fake.fail(SerialInnerError(), call: 0)
        #expect(await first.outcome("a")?.serialError as? SerialInnerError == SerialInnerError())
        #expect(await first.progressValues() == [])
        await fake.waitForCalls(2)
        fake.fail(SerialInnerError(), call: 1)
        #expect(await second.outcome("b")?.serialError is SerialInnerError)

        let third = SerialRun(serial, "c")
        await fake.waitForCalls(3)
        fake.complete(Fixtures.session(), call: 2)
        #expect(await third.outcome("c")?.serialSucceeded == true)
    }

    @Test func cancelRacingHandOverNeverHangsOrOverlaps() async {
        let probe = SerialProbeAnalyzer()
        let serial = SerialVideoAnalyzer(probe)
        for i in 0..<300 {
            probe.arm()
            let log = SerialWaitLog()
            let holder = SerialRun(serial, "hold")
            // The holder must own the slot before the waiter arrives.
            guard await probe.waitForHolder() else { return }
            let waiter = SerialRun(serial.reportingWaiting(log.callback("w")), "w")
            let queued = OneShot()
            Task { await log.wait("w:true"); queued.fire(true) }
            guard await awaitShot(queued, "waiter to queue (iteration \(i))") else {
                probe.release()
                return
            }
            if i.isMultiple(of: 2) {
                Task.detached { probe.release() }
                Task.detached { waiter.task.cancel() }
            } else {
                Task.detached { waiter.task.cancel() }
                Task.detached { probe.release() }
            }
            guard await holder.outcome("holder \(i)") != nil,
                  let result = await waiter.outcome("waiter \(i)") else { return }
            if let error = result.serialError { #expect(error is CancellationError) }
            guard await log.wait("w:false") else { return }
            #expect(log.all == ["w:true", "w:false"])
            // The slot was neither leaked nor left with the cancelled waiter.
            guard await SerialRun(serial, "after").outcome("follow-up \(i)")?.serialSucceeded == true else {
                Issue.record("slot unusable after iteration \(i)")
                return
            }
        }
        #expect(probe.maxConcurrent == 1)
    }
}
