import Testing

/// Process-wide gate: at most ONE AVFoundation-heavy test (AVAssetWriter/AVAssetReader/VideoToolbox) runs
/// at a time, across all suites.
///
/// Why: with Swift Testing's default cross-suite parallelism the full suite had ~19 AVAssetReader
/// `copyNextSampleBuffer` calls in flight at once (plus H.264 writers and a 4K clip) and it intermittently
/// stalled forever at 0% CPU. `.serialized` only orders tests inside one suite, so a shared gate is needed.
actor AVGate {
    static let shared = AVGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }  // ownership is handed over on release
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

struct AVExclusiveTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    /// Only individual test cases take the gate (suites and function-level scopes must not, or a test would
    /// wait for its own parent).
    func scopeProvider(for test: Test, testCase: Test.Case?) -> AVExclusiveTrait? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await AVGate.shared.acquire()
        do { try await function() } catch { await AVGate.shared.release(); throw error }
        await AVGate.shared.release()
    }
}

extension Trait where Self == AVExclusiveTrait {
    /// Apply to every suite that reads or writes video.
    static var avExclusive: AVExclusiveTrait { AVExclusiveTrait() }
}
