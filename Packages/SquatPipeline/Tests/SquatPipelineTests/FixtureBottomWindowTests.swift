import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

// Contract: a label rep gives its bottom as EITHER `bottomTime` (number, +/-0.3 s) OR
// `bottomWindow` {from,to} (inclusive, 1e-9 epsilon, NO extra slack). Exactly one per rep.
// Failure text (FixtureIssue.message): "rep N bottom time: expected within 2.00-3.30s, got 3.40s".

private func decode(_ json: String) throws -> FixtureLabel {
    try FixtureLabel.decode(from: Data(json.utf8))
}

private func labelJSON(reps: String) -> String {
    """
    { "schemaVersion": 1, "video": "clip.mov", "notes": "", "cameraAngle": "side",
      "expectedWarnings": [], "reps": [\(reps)] }
    """
}

private func malformedDetail(_ json: String) -> String? {
    do { _ = try decode(json); return nil } catch FixtureLabelError.malformed(let d) { return d } catch { return "WRONG ERROR \(error)" }
}

private func rep(_ verdict: DepthVerdict, at t: Double) -> RepResult {
    RepResult(verdict: verdict, minHipKneeAnkleAngleDegrees: 80, bottomTime: t, duration: 2, confidence: 0.9)
}

private func result(_ reps: [RepResult], warnings: [AnalysisWarning] = []) -> AnalysisResult {
    AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left)
}

private func windowLabel(_ from: Double, _ to: Double, _ verdict: LabelVerdict = .pass) -> FixtureLabel {
    FixtureLabel(video: "clip.mov", reps: [FixtureRepLabel(bottomWindow: .init(from: from, to: to), verdict: verdict)])
}

private func passes(_ from: Double, _ to: Double, at t: Double) -> Bool {
    FixtureComparator.compare(label: windowLabel(from, to), result: result([rep(.pass, at: t)])).passed
}

@Suite("Fixture bottomWindow decoding")
struct FixtureBottomWindowDecodingTests {
    @Test func decodesWindowRep() throws {
        let l = try decode(labelJSON(reps: #"{ "bottomWindow": { "from": 2.0, "to": 3.3 }, "verdict": "pass", "notes": "plateau" }"#))
        #expect(l.reps == [FixtureRepLabel(bottomWindow: .init(from: 2.0, to: 3.3), verdict: .pass, notes: "plateau")])
        #expect(l.reps[0].bottomTime == nil)
        #expect(l.schemaVersion == 1)
    }

    @Test func decodesMixedRepsInOneLabel() throws {
        let l = try decode(labelJSON(reps: """
            { "bottomTime": 1.5, "verdict": "pass" },
            { "bottomWindow": { "from": 4, "to": 5 }, "verdict": "fail" }
            """))
        #expect(l.reps[0] == FixtureRepLabel(bottomTime: 1.5, verdict: .pass))
        #expect(l.reps[1] == FixtureRepLabel(bottomWindow: .init(from: 4, to: 5), verdict: .fail))
    }

    @Test func zeroWidthWindowIsAllowed() throws {
        let l = try decode(labelJSON(reps: #"{ "bottomWindow": { "from": 2.5, "to": 2.5 }, "verdict": "pass" }"#))
        #expect(l.reps[0].bottomWindow == .init(from: 2.5, to: 2.5))
    }

    @Test func legacyBottomTimeStillDecodes() throws {
        let l = try decode(labelJSON(reps: #"{ "bottomTime": 2.4, "verdict": "pass" }"#))
        #expect(l.reps == [FixtureRepLabel(bottomTime: 2.4, verdict: .pass)])
        #expect(l.reps[0].bottomWindow == nil)
    }

    @Test func bothBottomTimeAndWindowIsMalformedNamingTheRep() {
        let d = malformedDetail(labelJSON(reps: """
            { "bottomTime": 1.5, "verdict": "pass" },
            { "bottomTime": 2.0, "bottomWindow": { "from": 1.8, "to": 2.2 }, "verdict": "pass" }
            """))
        #expect(d != nil && !(d ?? "").hasPrefix("WRONG ERROR"), "got \(d ?? "no error")")
        #expect((d ?? "").contains("rep 2"), "message must name the (1-based) rep: \(d ?? "")")
        #expect((d ?? "").contains("bottomTime") && (d ?? "").contains("bottomWindow"))
    }

    @Test func neitherBottomTimeNorWindowIsMalformedNamingTheRep() {
        let d = malformedDetail(labelJSON(reps: #"{ "bottomTime": 1.5, "verdict": "pass" }, { "verdict": "fail" }"#))
        #expect(d != nil && !(d ?? "").hasPrefix("WRONG ERROR"), "got \(d ?? "no error")")
        #expect((d ?? "").contains("rep 2"), "message must name the (1-based) rep: \(d ?? "")")
        #expect((d ?? "").contains("bottomTime") && (d ?? "").contains("bottomWindow"))
    }

    @Test func fromGreaterThanToIsMalformed() {
        let d = malformedDetail(labelJSON(reps: #"{ "bottomWindow": { "from": 3.3, "to": 2.0 }, "verdict": "pass" }"#))
        #expect(d != nil && !(d ?? "").hasPrefix("WRONG ERROR"), "got \(d ?? "no error")")
        #expect((d ?? "").contains("rep 1"))
    }

    @Test func tinyInvertedWindowIsMalformed() {
        #expect(malformedDetail(labelJSON(reps: #"{ "bottomWindow": { "from": 2.0000001, "to": 2.0 }, "verdict": "pass" }"#)) != nil)
    }

    @Test(arguments: [
        #"{ "from": 2.0 }"#,
        #"{ "to": 3.0 }"#,
        #"{ }"#,
        #"{ "from": "2.0", "to": 3.0 }"#,
        #"{ "from": 1e999, "to": 3.0 }"#,
        #"{ "from": 1.0, "to": 1e999 }"#,
        #"[2.0, 3.0]"#,
        #"2.0"#,
        #"null"#,
    ])
    func badWindowShapesAreMalformed(window: String) {
        let d = malformedDetail(labelJSON(reps: #"{ "bottomWindow": \#(window), "verdict": "pass" }"#))
        #expect(d != nil, "bottomWindow \(window) must be rejected")
        #expect(!(d ?? "").hasPrefix("WRONG ERROR"), "got \(d ?? "")")
    }

    @Test func schemaVersionTwoStillUnsupported() {
        let json = #"{ "schemaVersion": 2, "video": "c.mov", "reps": [] }"#
        #expect(throws: FixtureLabelError.unsupportedSchemaVersion(2)) { try decode(json) }
    }

    @Test func roundTripThroughEncodingKeepsWindow() throws {
        let original = FixtureLabel(video: "clip.mov", reps: [
            FixtureRepLabel(bottomWindow: .init(from: 2.0, to: 3.3), verdict: .pass),
            FixtureRepLabel(bottomTime: 6.0, verdict: .fail),
        ])
        let data = try JSONEncoder().encode(original)
        #expect(try FixtureLabel.decode(from: data) == original)
    }
}

@Suite("Fixture bottomWindow comparison")
struct FixtureBottomWindowComparisonTests {
    @Test func insideWindowPasses() {
        #expect(passes(2.0, 3.3, at: 2.0))
        #expect(passes(2.0, 3.3, at: 2.65))
        #expect(passes(2.0, 3.3, at: 3.3))
    }

    @Test func noExtraSlackOutsideTheWindow() {
        // Single-time labels would accept +/-0.3 s; windows must not.
        #expect(!passes(2.0, 3.3, at: 1.9))
        #expect(!passes(2.0, 3.3, at: 3.4))
        #expect(!passes(2.0, 3.3, at: 3.55))
        #expect(!passes(2.0, 3.3, at: 1.71))
    }

    @Test func justOutsideEitherEdgeFails() {
        #expect(!passes(2.0, 3.3, at: 2.0 - 1e-6))
        #expect(!passes(2.0, 3.3, at: 3.3 + 1e-6))
        #expect(!passes(2.0, 3.3, at: 2.0 - 2e-9))
        #expect(!passes(2.0, 3.3, at: 3.3 + 2e-9))
    }

    @Test func epsilonOfOneNanosecondIsHonouredAtEdges() {
        #expect(passes(2.0, 3.3, at: 2.0.nextDown))
        #expect(passes(2.0, 3.3, at: 3.3.nextUp))
        #expect(passes(2.0, 3.3, at: 2.0 - 5e-10))
        #expect(passes(2.0, 3.3, at: 3.3 + 5e-10))
    }

    @Test func zeroWidthWindowBehavesLikeExactTimeWithEpsilon() {
        #expect(passes(2.5, 2.5, at: 2.5))
        #expect(passes(2.5, 2.5, at: 2.5.nextUp))
        #expect(passes(2.5, 2.5, at: 2.5 - 5e-10))
        #expect(passes(2.5, 2.5, at: 2.5 + 5e-10))
        #expect(!passes(2.5, 2.5, at: 2.5 + 1e-6))
        #expect(!passes(2.5, 2.5, at: 2.5 - 1e-6))
        #expect(!passes(2.5, 2.5, at: 2.5 + 0.1), "no 0.3 s slack for a zero-width window")
        #expect(!passes(2.5, 2.5, at: 2.5 - 0.29))
    }

    @Test func wideWindowAcceptsFarApartTimes() {
        #expect(passes(1.0, 9.0, at: 1.0))
        #expect(passes(1.0, 9.0, at: 5.0))
        #expect(passes(1.0, 9.0, at: 9.0))
        #expect(!passes(1.0, 9.0, at: 9.01))
        #expect(!passes(1.0, 9.0, at: 0.99))
    }

    @Test func narrowWindowNarrowerThanLegacyToleranceIsStrict() {
        // 0.1 s wide: a legacy +/-0.3 s rule around the middle would accept 2.3 and 1.8.
        #expect(passes(2.0, 2.1, at: 2.05))
        #expect(!passes(2.0, 2.1, at: 2.3))
        #expect(!passes(2.0, 2.1, at: 1.8))
        #expect(!passes(2.0, 2.1, at: 2.11))
    }

    @Test func windowFailureReportsStructuredIssue() {
        let c = FixtureComparator.compare(label: windowLabel(2.0, 3.3), result: result([rep(.pass, at: 3.4)]))
        #expect(!c.passed)
        #expect(c.failures == [.bottomTimeOutsideWindow(rep: 0, from: 2.0, to: 3.3, actual: 3.4)])
    }

    @Test func windowFailureMessageWording() {
        let c = FixtureComparator.compare(label: windowLabel(2.0, 3.3), result: result([rep(.pass, at: 3.4)]))
        #expect(c.failures.first?.message == "rep 1 bottom time: expected within 2.00-3.30s, got 3.40s")
        let two = FixtureComparator.compare(
            label: FixtureLabel(video: "c.mov", reps: [
                FixtureRepLabel(bottomTime: 1, verdict: .pass),
                FixtureRepLabel(bottomWindow: .init(from: 5, to: 6), verdict: .pass)]),
            result: result([rep(.pass, at: 1), rep(.pass, at: 4.5)]))
        #expect(two.failures.first?.message == "rep 2 bottom time: expected within 5.00-6.00s, got 4.50s")
    }

    @Test func singleTimeBehaviourAndMessageUnchanged() {
        let l = FixtureLabel(video: "c.mov", reps: [FixtureRepLabel(bottomTime: 2.0, verdict: .pass)])
        let c = FixtureComparator.compare(label: l, result: result([rep(.pass, at: 2.5)]))
        #expect(c.failures == [.bottomTimeOutOfTolerance(rep: 0, expected: 2.0, actual: 2.5)])
        #expect(c.failures.first?.message == "rep 1 bottom time: expected 2.00s, got 2.50s (tolerance 0.3s)")
        #expect(FixtureComparator.compare(label: l, result: result([rep(.pass, at: 2.3)])).passed)
    }

    @Test func mixedLabelUsesTheRightRuleForEachRep() {
        let l = FixtureLabel(video: "c.mov", reps: [
            FixtureRepLabel(bottomTime: 2.0, verdict: .pass),                           // +/-0.3
            FixtureRepLabel(bottomWindow: .init(from: 5.0, to: 6.0), verdict: .pass),   // exact window
        ])
        #expect(FixtureComparator.compare(label: l, result: result([rep(.pass, at: 2.29), rep(.pass, at: 5.5)])).passed)
        let c = FixtureComparator.compare(label: l, result: result([rep(.pass, at: 2.29), rep(.pass, at: 6.2)]))
        #expect(c.failures == [.bottomTimeOutsideWindow(rep: 1, from: 5.0, to: 6.0, actual: 6.2)])
    }
}

@Suite("Fixture bottomWindow is independent of verdict rules")
struct FixtureBottomWindowVerdictTests {
    @Test func uncertainLabelAcceptsAnyVerdictButStillNeedsTimeInWindow() {
        for v in [DepthVerdict.pass, .fail, .uncertain] {
            let ok = FixtureComparator.compare(label: windowLabel(2, 3, .uncertain), result: result([rep(v, at: 2.5)]), strict: true)
            #expect(ok.passed && ok.softMisses.isEmpty, "uncertain label must accept \(v)")
            let bad = FixtureComparator.compare(label: windowLabel(2, 3, .uncertain), result: result([rep(v, at: 3.1)]), strict: true)
            #expect(bad.failures == [.bottomTimeOutsideWindow(rep: 0, from: 2, to: 3, actual: 3.1)])
        }
    }

    @Test func falsePassIsHardEvenInsideWindow() {
        let c = FixtureComparator.compare(label: windowLabel(2, 3, .fail), result: result([rep(.pass, at: 2.5)]))
        #expect(c.failures == [.falsePass(rep: 0)])
    }

    @Test func falsePassAndWindowMissAreBothReported() {
        let c = FixtureComparator.compare(label: windowLabel(2, 3, .fail), result: result([rep(.pass, at: 4)]))
        #expect(c.failures.contains(.falsePass(rep: 0)))
        #expect(c.failures.contains(.bottomTimeOutsideWindow(rep: 0, from: 2, to: 3, actual: 4)))
    }

    @Test func verdictMismatchPassLabelFailResult() {
        let c = FixtureComparator.compare(label: windowLabel(2, 3, .pass), result: result([rep(.fail, at: 2.5)]))
        #expect(c.failures == [.verdictMismatch(rep: 0, expected: .pass, actual: .fail)])
    }

    @Test(arguments: [LabelVerdict.pass, LabelVerdict.fail])
    func uncertainResultIsSoftUnlessStrict(expected: LabelVerdict) {
        let soft = FixtureComparator.compare(label: windowLabel(2, 3, expected), result: result([rep(.uncertain, at: 2.5)]))
        #expect(soft.passed && soft.softMisses == [.uncertainResult(rep: 0, expected: expected)])
        let strict = FixtureComparator.compare(label: windowLabel(2, 3, expected), result: result([rep(.uncertain, at: 2.5)]), strict: true)
        #expect(strict.failures == [.uncertainResult(rep: 0, expected: expected)])
    }

    @Test func repCountAndWarningsRulesUnchanged() {
        let c = FixtureComparator.compare(label: windowLabel(2, 3), result: result([], warnings: [.insufficientData]))
        #expect(c.failures.contains(.repCountMismatch(expected: 1, actual: 0)))
        #expect(c.failures.contains(.warningsMismatch(missing: [], unexpected: ["insufficientData"])))
    }
}

@Suite("Fixture bottomWindow through the harness")
struct FixtureBottomWindowHarnessTests {
    private func setUp() throws -> (URL, FixtureManifest) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-win-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = Data("abc".utf8)
        try bytes.write(to: dir.appendingPathComponent("clip.mov"))
        let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        return (dir, FixtureManifest(videos: [.init(name: "clip.mov", size: 3, sha256: sha)]))
    }

    @Test func decodedWindowLabelRunsThroughHarness() async throws {
        let (dir, manifest) = try setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let l = try decode(labelJSON(reps: #"{ "bottomWindow": { "from": 2.0, "to": 3.3 }, "verdict": "pass" }"#))
        let inside = await FixtureHarness.run(label: l, videosDirectory: dir, manifest: manifest) { _ in result([rep(.pass, at: 3.3)]) }
        #expect(inside == .passed(softMisses: []))
        let outside = await FixtureHarness.run(label: l, videosDirectory: dir, manifest: manifest) { _ in result([rep(.pass, at: 3.4)]) }
        #expect(outside == .failed([.bottomTimeOutsideWindow(rep: 0, from: 2.0, to: 3.3, actual: 3.4)]))
    }
}

// MARK: - Real labels still decode (guarded; must keep passing once the engineer adds windows)

private let realLabelFiles: [URL] = {
    let files = (try? FileManager.default.contentsOfDirectory(at: FixturePaths.labels, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}()

@Suite("Real fixture labels decode")
struct RealLabelDecodeTests {
    @Test(.enabled(if: !realLabelFiles.isEmpty, "SKIPPED: no labels in Fixtures/labels"))
    func everyRealLabelDecodes() throws {
        for file in realLabelFiles {
            do {
                let label = try FixtureLabel.decode(from: Data(contentsOf: file))
                #expect(label.schemaVersion == 1, "\(file.lastPathComponent)")
                for (i, r) in label.reps.enumerated() {
                    #expect((r.bottomTime == nil) != (r.bottomWindow == nil),
                            "\(file.lastPathComponent) rep \(i + 1): exactly one of bottomTime/bottomWindow")
                    if let w = r.bottomWindow { #expect(w.from.isFinite && w.to.isFinite && w.from <= w.to) }
                }
            } catch {
                Issue.record("\(file.lastPathComponent) failed to decode: \(error)")
            }
        }
    }
}
