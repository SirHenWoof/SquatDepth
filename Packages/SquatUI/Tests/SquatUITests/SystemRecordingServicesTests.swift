import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

// C11: system implementations of the recorder seams that need no UIKit (Services/SystemRecordingServices.swift),
// plus the source-level check that the iOS-only adapter is excluded cleanly from the macOS build.
// Pinned:
// - VolumeStorageChecker: the volume's free space via StorageReader; unreadable -> 0 (fail safe).
// - SystemRecordingClock: monotonic `now`; ticks() every tickInterval (default 0.25 s); ends cleanly when the consumer
//   stops.
// - BackgroundTaskLedger (UIApplication begin/endBackgroundTask logic with the system calls injected):
//   fresh token per begin; system end exactly once per valid task; invalid identifier -> no system end, no
//   expiration; system expiration runs the caller's expiration FIRST, then ends the system task; the caller's later
//   end is a no-op; an expiration after end does nothing; activeCount counts begun-not-ended tasks.

@Suite("VolumeStorageChecker")
struct VolumeStorageCheckerTests {

    @Test("reports the temporary directory's free space")
    func realVolume() throws {
        let dir = FileManager.default.temporaryDirectory
        let free = VolumeStorageChecker(url: dir).freeBytes()
        #expect(free > 0)
        let direct = try #require(StorageReader.freeBytes(forVolumeContaining: dir))
        #expect(abs(free - direct) < 1_000_000_000)
    }

    @Test("an unreadable volume reports 0 (fail safe)")
    func unreadable() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("VolumeStorageCheckerTests-\(UUID().uuidString)/nested", isDirectory: true)
        #expect(VolumeStorageChecker(url: missing).freeBytes() == 0)
    }
}

@Suite("SystemRecordingClock", .timeLimit(.minutes(1)))
struct SystemRecordingClockTests {

    @Test("default tick interval is 0.25 s")
    func defaultInterval() {
        #expect(SystemRecordingClock.defaultTickInterval == 0.25)
        #expect(SystemRecordingClock().tickInterval == 0.25)
    }

    @Test("now never goes backwards")
    func monotonic() {
        let clock = SystemRecordingClock()
        var last = clock.now
        for _ in 0..<10_000 {
            let n = clock.now
            #expect(n >= last)
            last = n
        }
    }

    @Test("now advances with real time")
    func advances() async throws {
        let clock = SystemRecordingClock()
        let start = clock.now
        try await Task.sleep(for: .milliseconds(100))
        let elapsed = clock.now - start
        #expect(elapsed >= 0.09)
        #expect(elapsed < 10)
    }

    @Test("ticks arrive repeatedly and the stream can be abandoned")
    func ticks() async {
        let clock = SystemRecordingClock(tickInterval: 0.02)
        let start = clock.now
        var count = 0
        for await _ in clock.ticks() {
            count += 1
            if count == 3 { break }
        }
        #expect(count == 3)
        #expect(clock.now - start >= 0.03)  // at least ~two intervals passed for three ticks
    }
}

@MainActor
private final class ExpiryLog {
    var count = 0
    var names: [String] = []
}

/// Stand-in for UIApplication's background-task API.
@MainActor
private final class FakeSystemTasks {
    var log: [String] = []
    var handlers: [Int: @Sendable () -> Void] = [:]
    var nextID = 100
    var returnsInvalid = false
    static let invalid = 0

    lazy var ledger = BackgroundTaskLedger(
        invalidIdentifier: Self.invalid,
        begin: { [unowned self] handler in
            if self.returnsInvalid {
                self.log.append("begin->invalid")
                return Self.invalid
            }
            let id = self.nextID
            self.nextID += 1
            self.handlers[id] = handler
            self.log.append("begin->\(id)")
            return id
        },
        end: { [unowned self] id in self.log.append("end(\(id))") })

    var endCalls: [String] { log.filter { $0.hasPrefix("end(") } }
}

@Suite("BackgroundTaskLedger")
@MainActor
struct BackgroundTaskLedgerTests {

    @Test("begin calls the system once and returns distinct tokens")
    func beginDistinct() {
        let sys = FakeSystemTasks()
        let a = sys.ledger.begin(expiration: {})
        let b = sys.ledger.begin(expiration: {})
        #expect(a != b)
        #expect(sys.log == ["begin->100", "begin->101"])
        #expect(sys.ledger.activeCount == 2)
    }

    @Test("end calls the system end exactly once with that task's identifier")
    func endOnce() {
        let sys = FakeSystemTasks()
        let a = sys.ledger.begin(expiration: {})
        let b = sys.ledger.begin(expiration: {})
        sys.ledger.end(b)
        sys.ledger.end(b)
        #expect(sys.endCalls == ["end(101)"])
        #expect(sys.ledger.activeCount == 1)
        sys.ledger.end(a)
        #expect(sys.endCalls == ["end(101)", "end(100)"])
        #expect(sys.ledger.activeCount == 0)
    }

    @Test("ending an unknown token does nothing")
    func unknownToken() {
        let sys = FakeSystemTasks()
        _ = sys.ledger.begin(expiration: {})
        sys.ledger.end(BackgroundTaskToken(id: 987_654))
        #expect(sys.endCalls.isEmpty)
        #expect(sys.ledger.activeCount == 1)
    }

    @Test("an invalid system identifier: token returned, never ended on the system, never expires")
    func invalidIdentifier() {
        let sys = FakeSystemTasks()
        sys.returnsInvalid = true
        let expired = ExpiryLog()
        let token = sys.ledger.begin(expiration: { expired.count += 1 })
        #expect(sys.ledger.activeCount == 1)
        sys.ledger.end(token)
        #expect(sys.endCalls.isEmpty)
        #expect(sys.ledger.activeCount == 0)
        #expect(expired.count == 0)
        #expect(sys.handlers.isEmpty)
    }

    @Test("tokens stay distinct even when the system keeps returning invalid")
    func invalidTokensDistinct() {
        let sys = FakeSystemTasks()
        sys.returnsInvalid = true
        let a = sys.ledger.begin(expiration: {})
        let b = sys.ledger.begin(expiration: {})
        #expect(a != b)
    }

    @Test("system expiration runs the caller's expiration first, then ends the system task")
    func expirationOrder() throws {
        let sys = FakeSystemTasks()
        let token = sys.ledger.begin(expiration: { sys.log.append("expired") })
        let handler = try #require(sys.handlers[100])
        handler()  // UIKit calls it on the main thread
        #expect(sys.log == ["begin->100", "expired", "end(100)"])
        #expect(sys.ledger.activeCount == 0)
        // The caller's mandatory end after expiry must not end the system task again.
        sys.ledger.end(token)
        #expect(sys.endCalls == ["end(100)"])
    }

    @Test("an expiration that arrives after end does nothing")
    func expirationAfterEnd() throws {
        let sys = FakeSystemTasks()
        let expired = ExpiryLog()
        let token = sys.ledger.begin(expiration: { expired.count += 1 })
        let handler = try #require(sys.handlers[100])
        sys.ledger.end(token)
        handler()
        #expect(expired.count == 0)
        #expect(sys.endCalls == ["end(100)"])
    }

    @Test("a repeated system expiration runs the caller's expiration once")
    func expirationOnce() throws {
        let sys = FakeSystemTasks()
        let expired = ExpiryLog()
        _ = sys.ledger.begin(expiration: { expired.count += 1 })
        let handler = try #require(sys.handlers[100])
        handler()
        handler()
        #expect(expired.count == 1)
        #expect(sys.endCalls == ["end(100)"])
    }

    @Test("expiring one task leaves the others running")
    func expirationIsolated() throws {
        let sys = FakeSystemTasks()
        let expired = ExpiryLog()
        let a = sys.ledger.begin(expiration: { expired.names.append("a") })
        _ = sys.ledger.begin(expiration: { expired.names.append("b") })
        let handler = try #require(sys.handlers[101])
        handler()
        #expect(expired.names == ["b"])
        #expect(sys.ledger.activeCount == 1)
        sys.ledger.end(a)
        #expect(sys.endCalls == ["end(101)", "end(100)"])
    }

    @Test("the ledger is a BackgroundTaskRunning")
    func conformance() {
        let sys = FakeSystemTasks()
        let runner: any BackgroundTaskRunning = sys.ledger
        let token = runner.begin(expiration: {})
        runner.end(token)
        #expect(sys.endCalls == ["end(100)"])
    }
}

@Suite("Capture adapter platform isolation")
struct CaptureAdapterPlatformIsolationTests {
    static let services = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/SquatUI/Services", isDirectory: true)

    static func codeLines(_ name: String) throws -> [String] {
        try String(contentsOf: services.appendingPathComponent(name), encoding: .utf8)
            .components(separatedBy: .newlines).compactMap { line in
                var code = line
                if let r = code.range(of: "//") { code = String(code[..<r.lowerBound]) }
                let trimmed = code.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? nil : trimmed
            }
    }

    @Test("LiveCamera.swift (UIKit/AVFoundation) is wrapped whole in #if os(iOS)")
    func liveCameraWrapped() throws {
        let lines = try Self.codeLines("LiveCamera.swift")
        #expect(lines.first == "#if os(iOS)")
        #expect(lines.last == "#endif")
    }

    @Test("the bridge and the UIKit-free services compile everywhere",
          arguments: ["CaptureBridge.swift", "SystemRecordingServices.swift", "CameraCapturing.swift"])
    func portable(name: String) throws {
        let lines = try Self.codeLines(name)
        #expect(!lines.contains { $0.hasPrefix("#if os(") })
        #expect(!lines.contains("import UIKit"))
        #expect(!lines.contains("import AVFoundation"))
    }
}
