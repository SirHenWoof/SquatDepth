import CryptoKit
import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

// MARK: - Builders

private func rep(_ verdict: DepthVerdict, at t: Double) -> RepResult {
    RepResult(verdict: verdict, minHipKneeAnkleAngleDegrees: 80, bottomTime: t, duration: 2, confidence: 0.9)
}

private func result(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> AnalysisResult {
    AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left)
}

private func label(
    _ reps: [(Double, LabelVerdict)], warnings: [String] = [], video: String = "clip.mov"
) -> FixtureLabel {
    FixtureLabel(video: video, notes: "", cameraAngle: .side, expectedWarnings: warnings,
                 reps: reps.map { FixtureRepLabel(bottomTime: $0.0, verdict: $0.1) })
}

private func compare(_ l: FixtureLabel, _ r: AnalysisResult, strict: Bool = false) -> FixtureComparison {
    FixtureComparator.compare(label: l, result: r, strict: strict)
}

// MARK: - Comparator rules

@Suite("Fixture comparison rules")
struct FixtureComparisonTests {
    @Test func exactMatchPasses() {
        let c = compare(label([(2.0, .pass), (6.0, .fail)]), result([rep(.pass, at: 2.1), rep(.fail, at: 5.9)]))
        #expect(c.passed)
        #expect(c.failures.isEmpty && c.softMisses.isEmpty)
    }

    @Test func noRepsExpectedAndNoneFoundPasses() {
        #expect(compare(label([]), result([])).passed)
    }

    @Test func repCountMustMatchExactly() {
        let tooFew = compare(label([(2, .pass), (6, .pass)]), result([rep(.pass, at: 2)]))
        #expect(!tooFew.passed)
        #expect(tooFew.failures.contains(.repCountMismatch(expected: 2, actual: 1)))
        let tooMany = compare(label([(2, .pass)]), result([rep(.pass, at: 2), rep(.pass, at: 6)]))
        #expect(!tooMany.passed)
        #expect(tooMany.failures.contains(.repCountMismatch(expected: 1, actual: 2)))
    }

    @Test func repCountMismatchFailsEvenWhenLabelIsUncertain() {
        #expect(!compare(label([(2, .uncertain)]), result([])).passed)
    }

    @Test func repsAreMatchedInOrderNotBySimilarity() {
        // Result order swapped relative to label: rep 0 is compared with rep 0, so times are 4 s apart.
        let c = compare(label([(2, .pass), (6, .pass)]), result([rep(.pass, at: 6), rep(.pass, at: 2)]))
        #expect(!c.passed)
        #expect(c.failures.contains(.bottomTimeOutOfTolerance(rep: 0, expected: 2, actual: 6)))
        #expect(c.failures.contains(.bottomTimeOutOfTolerance(rep: 1, expected: 6, actual: 2)))
    }

    @Test func toleranceIsThreeTenths() {
        #expect(FixtureComparator.bottomTimeTolerance == 0.3)
    }

    @Test(arguments: [-0.29, -0.2, 0.0, 0.2, 0.29])
    func bottomTimeInsideToleranceOnEitherSidePasses(delta: Double) {
        #expect(compare(label([(5, .pass)]), result([rep(.pass, at: 5 + delta)])).passed)
    }

    @Test(arguments: [-0.31, -0.5, 0.31, 0.5])
    func bottomTimeOutsideToleranceOnEitherSideFails(delta: Double) {
        let c = compare(label([(5, .pass)]), result([rep(.pass, at: 5 + delta)]))
        #expect(!c.passed)
        #expect(c.failures.contains(.bottomTimeOutOfTolerance(rep: 0, expected: 5, actual: 5 + delta)))
    }

    @Test func toleranceIsInclusiveDespiteFloatingPointError() {
        // 0.8 - 0.5 == 0.30000000000000004 in Double; the documented boundary is inclusive.
        #expect(compare(label([(0.5, .pass)]), result([rep(.pass, at: 0.8)])).passed)
        #expect(compare(label([(0.8, .pass)]), result([rep(.pass, at: 0.5)])).passed)
    }

    @Test func verdictMustMatchExactly() {
        let c = compare(label([(2, .pass)]), result([rep(.fail, at: 2)]))
        #expect(!c.passed)
        #expect(c.failures.contains(.verdictMismatch(rep: 0, expected: .pass, actual: .fail)))
    }

    @Test func failLabelWithPassResultIsAlwaysAHardFalsePass() {
        let c = compare(label([(2, .fail)]), result([rep(.pass, at: 2)]))
        #expect(!c.passed)
        #expect(c.failures.contains(.falsePass(rep: 0)))
        let strict = compare(label([(2, .fail)]), result([rep(.pass, at: 2)]), strict: true)
        #expect(!strict.passed)
        #expect(strict.failures.contains(.falsePass(rep: 0)))
    }

    @Test func falsePassIsHardEvenWhenEverythingElseIsPerfect() {
        let c = compare(label([(2, .pass), (6, .fail), (10, .pass)]),
                        result([rep(.pass, at: 2), rep(.pass, at: 6), rep(.pass, at: 10)]))
        #expect(!c.passed)
        #expect(c.failures.contains(.falsePass(rep: 1)))
    }

    @Test func uncertainLabelAcceptsAnyVerdict() {
        for v in [DepthVerdict.pass, .fail, .uncertain] {
            let c = compare(label([(2, .uncertain)]), result([rep(v, at: 2)]), strict: true)
            #expect(c.passed, "label uncertain must accept \(v) even in strict mode")
            #expect(c.softMisses.isEmpty)
        }
    }

    @Test func uncertainLabelStillRequiresBottomTimeWithinTolerance() {
        #expect(!compare(label([(2, .uncertain)]), result([rep(.pass, at: 3)])).passed)
    }

    @Test(arguments: [LabelVerdict.pass, LabelVerdict.fail])
    func uncertainResultAgainstDefiniteLabelIsASoftMiss(expected: LabelVerdict) {
        let c = compare(label([(2, expected)]), result([rep(.uncertain, at: 2)]))
        #expect(c.passed, "soft miss must not fail a non-strict run")
        #expect(c.failures.isEmpty)
        #expect(c.softMisses == [.uncertainResult(rep: 0, expected: expected)])
    }

    @Test(arguments: [LabelVerdict.pass, LabelVerdict.fail])
    func uncertainResultIsAHardFailureInStrictMode(expected: LabelVerdict) {
        let c = compare(label([(2, expected)]), result([rep(.uncertain, at: 2)]), strict: true)
        #expect(!c.passed)
        #expect(c.failures == [.uncertainResult(rep: 0, expected: expected)])
        #expect(c.softMisses.isEmpty)
    }

    @Test func softMissAndHardFailureAreReportedTogether() {
        let c = compare(label([(2, .pass), (6, .pass)]), result([rep(.uncertain, at: 2), rep(.fail, at: 6)]))
        #expect(!c.passed)
        #expect(c.failures == [.verdictMismatch(rep: 1, expected: .pass, actual: .fail)])
        #expect(c.softMisses == [.uncertainResult(rep: 0, expected: .pass)])
    }

    @Test func warningsAreComparedAsASetIgnoringOrderAndDuplicates() {
        let l = label([], warnings: ["lowOverallConfidence", "frontViewSuspected"])
        #expect(compare(l, result([], warnings: [.frontViewSuspected, .lowOverallConfidence])).passed)
        #expect(compare(l, result([], warnings: [.lowOverallConfidence, .frontViewSuspected, .frontViewSuspected])).passed)
    }

    @Test func missingAndUnexpectedWarningsFail() {
        let l = label([], warnings: ["frontViewSuspected"])
        let missing = compare(l, result([]))
        #expect(missing.failures == [.warningsMismatch(missing: ["frontViewSuspected"], unexpected: [])])
        let unexpected = compare(label([]), result([], warnings: [.insufficientData]))
        #expect(unexpected.failures == [.warningsMismatch(missing: [], unexpected: ["insufficientData"])])
        let both = compare(l, result([], warnings: [.lowOverallConfidence]))
        #expect(both.failures == [.warningsMismatch(missing: ["frontViewSuspected"], unexpected: ["lowOverallConfidence"])])
    }
}

// MARK: - Manifest

private func makeTempDir() throws -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let abcSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

@Suite("Fixture manifest")
struct FixtureManifestTests {
    @Test func sha256MatchesKnownVector() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("abc.mov")
        try Data("abc".utf8).write(to: f)
        #expect(try FixtureManifest.sha256Hex(ofFileAt: f) == abcSHA)
    }

    @Test func sha256OfLargerFileMatchesCryptoKit() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("big.mov")
        let bytes = Data((0..<(3 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try bytes.write(to: f)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(try FixtureManifest.sha256Hex(ofFileAt: f) == expected)
    }

    @Test func matchingFileVerifiesClean() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("abc.mov")
        try Data("abc".utf8).write(to: f)
        let m = FixtureManifest(videos: [.init(name: "abc.mov", size: 3, sha256: abcSHA)])
        #expect(try m.verify(videoAt: f).isEmpty)
    }

    @Test func hashMismatchIsReported() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("abc.mov")
        try Data("abd".utf8).write(to: f)  // same size, different bytes
        let m = FixtureManifest(videos: [.init(name: "abc.mov", size: 3, sha256: abcSHA)])
        let issues = try m.verify(videoAt: f)
        #expect(issues.contains { if case .manifestHashMismatch(let e, _) = $0 { e == abcSHA } else { false } })
    }

    @Test func sizeMismatchIsReported() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("abc.mov")
        try Data("abc".utf8).write(to: f)
        let m = FixtureManifest(videos: [.init(name: "abc.mov", size: 99, sha256: abcSHA)])
        #expect(try m.verify(videoAt: f).contains(.manifestSizeMismatch(expected: 99, actual: 3)))
    }

    @Test func fileNotListedIsReported() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("abc.mov")
        try Data("abc".utf8).write(to: f)
        #expect(try FixtureManifest(videos: []).verify(videoAt: f) == [.notInManifest(video: "abc.mov")])
    }
}

// MARK: - Harness

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

@Suite("Fixture harness", .avExclusive)
struct FixtureHarnessTests {
    private func setUp(writeVideo: Bool = true, bytes: String = "abc") throws -> (URL, FixtureManifest) {
        let dir = try makeTempDir()
        if writeVideo { try Data(bytes.utf8).write(to: dir.appendingPathComponent("clip.mov")) }
        return (dir, FixtureManifest(videos: [.init(name: "clip.mov", size: 3, sha256: abcSHA)]))
    }

    @Test func missingVideoIsSkippedNotFailed() async throws {
        let (dir, manifest) = try setUp(writeVideo: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = CallCounter()
        let outcome = await FixtureHarness.run(label: label([(2, .pass)]), videosDirectory: dir, manifest: manifest) { _ in
            calls.hit()
            return result([])
        }
        guard case .skipped(let reason) = outcome else { Issue.record("expected .skipped, got \(outcome)"); return }
        #expect(reason.contains("clip.mov"))
        #expect(calls.count == 0)
    }

    @Test func presentVideoThatMatchesIsComparedAndPasses() async throws {
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(label: label([(2, .pass)]), videosDirectory: dir, manifest: manifest) { url in
            #expect(url.lastPathComponent == "clip.mov")
            return result([rep(.pass, at: 2.1)])
        }
        #expect(outcome == .passed(softMisses: []))
    }

    @Test func comparisonFailureBecomesFailedOutcome() async throws {
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(label: label([(2, .fail)]), videosDirectory: dir, manifest: manifest) { _ in
            result([rep(.pass, at: 2)])
        }
        guard case .failed(let issues) = outcome else { Issue.record("expected .failed, got \(outcome)"); return }
        #expect(issues.contains(.falsePass(rep: 0)))
    }

    @Test func softMissesPassWithTheMissesAttached() async throws {
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(label: label([(2, .pass)]), videosDirectory: dir, manifest: manifest) { _ in
            result([rep(.uncertain, at: 2)])
        }
        #expect(outcome == .passed(softMisses: [.uncertainResult(rep: 0, expected: .pass)]))
    }

    @Test func strictModeTurnsSoftMissesIntoFailures() async throws {
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(
            label: label([(2, .pass)]), videosDirectory: dir, manifest: manifest, strict: true
        ) { _ in result([rep(.uncertain, at: 2)]) }
        #expect(outcome == .failed([.uncertainResult(rep: 0, expected: .pass)]))
    }

    @Test func manifestHashMismatchFailsWithoutRunningAnalysis() async throws {
        let (dir, manifest) = try setUp(bytes: "abd")
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = CallCounter()
        let outcome = await FixtureHarness.run(label: label([]), videosDirectory: dir, manifest: manifest) { _ in
            calls.hit()
            return result([])
        }
        guard case .failed(let issues) = outcome else { Issue.record("expected .failed, got \(outcome)"); return }
        #expect(issues.contains { if case .manifestHashMismatch = $0 { true } else { false } })
        #expect(calls.count == 0, "a changed video must not be analyzed against a stale label")
    }

    @Test func videoMissingFromManifestFails() async throws {
        let (dir, _) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(label: label([]), videosDirectory: dir, manifest: FixtureManifest()) { _ in
            result([])
        }
        #expect(outcome == .failed([.notInManifest(video: "clip.mov")]))
    }

    @Test func analysisErrorBecomesFailureNotCrash() async throws {
        struct Boom: Error {}
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = await FixtureHarness.run(label: label([]), videosDirectory: dir, manifest: manifest) { _ in throw Boom() }
        guard case .failed(let issues) = outcome, case .analysisFailed? = issues.first else {
            Issue.record("expected .failed([.analysisFailed]), got \(outcome)"); return
        }
    }
}

// MARK: - Real fixtures through the real pipeline

private let fixtureLabels: [URL] = {
    let files = (try? FileManager.default.contentsOfDirectory(at: FixturePaths.labels, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}()

@Suite("Fixture videos through the pipeline", .avExclusive, .timeLimit(.minutes(30)))
struct FixtureRunTests {
    /// Runs every Fixtures/labels/*.json whose video is present locally. Set SQUAT_STRICT_FIXTURES=1 for strict mode.
    @Test(.enabled(if: !fixtureLabels.isEmpty,
                   "SKIPPED: no labels in Fixtures/labels (fixtures are local-only; see Fixtures/README.md)"))
    func everyLabelledFixtureMatches() async throws {
        let strict = ProcessInfo.processInfo.environment["SQUAT_STRICT_FIXTURES"] != nil
        let manifest = try JSONDecoder().decode(FixtureManifest.self, from: Data(contentsOf: FixturePaths.manifest))
        var ran = 0
        for file in fixtureLabels {
            let label = try FixtureLabel.decode(from: Data(contentsOf: file))
            let outcome = await FixtureHarness.run(
                label: label, videosDirectory: FixturePaths.videos, manifest: manifest, strict: strict
            ) { url in try await PosePipeline.analyze(videoAt: url) }
            switch outcome {
            case .passed(let soft):
                ran += 1
                if !soft.isEmpty { print("[fixture] \(label.video): passed with soft misses \(soft)") }
            case .failed(let issues):
                ran += 1
                Issue.record("\(label.video): \(issues)")
            case .skipped(let reason):
                print("[fixture] SKIPPED \(label.video): \(reason)")
            }
        }
        print("[fixture] ran \(ran) of \(fixtureLabels.count) labelled fixtures")
    }
}
