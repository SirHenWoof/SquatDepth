import Foundation
import Testing
@testable import SquatUI

/// A `TrimmedVideoExporting` for history tests (T4a): records every call, writes `payload` to the destination,
/// can fail (optionally leaving a partial file behind, like a killed export) and can be held until `release()`.
/// A held call waits at most 5 s, so a wrong implementation fails by assertion instead of hanging.
final class FakeTrimmedVideoExporter: TrimmedVideoExporting, @unchecked Sendable {
    struct Call: Equatable, @unchecked Sendable {
        var source: URL
        var segments: [Range<TimeInterval>]
        var destination: URL
        /// Whether `source` existed when the call arrived.
        var sourceExisted: Bool
    }
    struct Boom: Error, Equatable {}

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _payload: Data
    private var _failure: (any Error)?
    private var _leavePartial = false
    private var _createsParents = false
    private var held: OneShot?
    private var _sourceExistedAfterHold: [Bool] = []
    private var callWaiters: [(count: Int, shot: OneShot)] = []

    init(payload: Data = Data("trimmed-video".utf8)) { _payload = payload }

    var calls: [Call] { lock.withLock { _calls } }
    /// For each call, whether the source still existed once the hold ended (right before the file was written).
    var sourceExistedAfterHold: [Bool] { lock.withLock { _sourceExistedAfterHold } }

    /// The bytes written to the destination by later successful calls.
    func setPayload(_ data: Data) { lock.withLock { _payload = data } }
    /// Later calls throw `error`; with `leavePartialFile` a half-written file is left at the destination first.
    func fail(with error: any Error = Boom(), leavePartialFile: Bool = false) {
        lock.withLock { _failure = error; _leavePartial = leavePartialFile }
    }
    func succeed() { lock.withLock { _failure = nil } }
    /// Later calls recreate the destination's parent directories before writing, like a writer that does not
    /// care that its staging directory was removed meanwhile (so a store cannot rely on the write failing).
    func createParentDirectories() { lock.withLock { _createsParents = true } }
    /// Later calls suspend until `release()`.
    func hold() { lock.withLock { held = OneShot() } }
    func release() { lock.withLock { held }?.fire(true) }

    func waitForCalls(_ count: Int) async {
        await awaitSignal("exporter call #\(count)") { shot in
            let already = lock.withLock { () -> Bool in
                if _calls.count >= count { return true }
                callWaiters.append((count, shot)); return false
            }
            if already { shot.fire(true) }
        }
    }

    func export(source: URL, segments: [Range<TimeInterval>], to destination: URL) async throws {
        let existed = FileManager.default.fileExists(atPath: source.path)
        let (gate, ready): (OneShot?, [OneShot]) = lock.withLock {
            _calls.append(Call(source: source, segments: segments, destination: destination, sourceExisted: existed))
            let ready = callWaiters.filter { $0.count <= _calls.count }.map(\.shot)
            callWaiters.removeAll { $0.count <= _calls.count }
            return (held, ready)
        }
        ready.forEach { $0.fire(true) }
        if let gate {
            let watchdog = Task { try? await Task.sleep(for: .seconds(5)); gate.fire(false) }
            _ = await gate.wait()
            watchdog.cancel()
        }
        let stillThere = FileManager.default.fileExists(atPath: source.path)
        let (failure, partial, payload, parents) = lock.withLock { () -> ((any Error)?, Bool, Data, Bool) in
            _sourceExistedAfterHold.append(stillThere)
            return (_failure, _leavePartial, _payload, _createsParents)
        }
        if parents {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if let failure {
            if partial { try? Data("partial".utf8).write(to: destination) }
            throw failure
        }
        try payload.write(to: destination)
    }
}
