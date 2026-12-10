import Foundation
import SquatCore
import SquatPipeline

enum FixtureNames {
    static func warning(_ w: AnalysisWarning) -> String { FixtureComparator.warningName(w) }
}

extension CLI {
    /// Finds `Fixtures/` by walking up from the working directory, then from this source file.
    static func locateFixtures() -> URL? {
        var candidates: [URL] = []
        var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Fixtures"))
            dir.deleteLastPathComponent()
        }
        // .../Packages/SquatPipeline/Sources/squat-cli/Fixtures.swift -> repo root (build-machine fallback)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(root.appendingPathComponent("Fixtures"))
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
        }
    }

    static func runFixtures(directory: String?, strict: Bool, json: Bool, passes: PassesMode, scout: Bool) async -> Int32 {
        let fixtures = directory.map { URL(fileURLWithPath: $0) } ?? locateFixtures()
        guard let fixtures else {
            printError("could not find a Fixtures directory (run from the repo or pass its path)")
            return 1
        }
        let manifest: FixtureManifest
        do {
            let data = try Data(contentsOf: fixtures.appendingPathComponent("manifest.json"))
            manifest = try JSONDecoder().decode(FixtureManifest.self, from: data)
        } catch {
            printError("cannot read \(fixtures.path)/manifest.json: \(error.localizedDescription)")
            return 1
        }
        let labelsDir = fixtures.appendingPathComponent("labels")
        let videosDir = fixtures.appendingPathComponent("videos")
        let labelFiles = ((try? FileManager.default.contentsOfDirectory(at: labelsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }

        struct Row: Encodable { var fixture: String; var status: String; var pass: String?; var detail: [String] }
        var rows: [Row] = []
        var passed = 0, failed = 0, skipped = 0, soft = 0

        for file in labelFiles {
            if Task.isCancelled { printError("cancelled"); return 130 }
            let name = file.lastPathComponent
            let label: FixtureLabel
            do {
                label = try FixtureLabel.decode(from: Data(contentsOf: file))
            } catch {
                failed += 1
                rows.append(Row(fixture: name, status: "FAIL", pass: nil, detail: ["label: \(error.localizedDescription)"]))
                continue
            }
            let passBox = PassBox()
            let outcome = await FixtureHarness.run(
                label: label, videosDirectory: videosDir, manifest: manifest, strict: strict
            ) { url in
                // Same as `PosePipeline.analyze(videoAt:)`, keeping the chosen pass for the table.
                let set = try await PosePipeline.detectCandidates(
                    videoAt: url, candidateSource: passes.plainOnlySource, scoutConfig: scoutConfig(scout))
                passBox.set(set.pass)
                return PosePipeline.report(from: set, choice: .automatic, analyzer: SquatAnalyzer()).analysis
            }
            let pass = passBox.value.map(PassOutput.column(for:))
            if Task.isCancelled { printError("cancelled"); return 130 }
            switch outcome {
            case .passed(let misses):
                passed += 1
                soft += misses.count
                rows.append(Row(fixture: label.video, status: "PASS", pass: pass, detail: misses.map { "soft: " + issueText($0) }))
            case .failed(let issues):
                failed += 1
                rows.append(Row(fixture: label.video, status: "FAIL", pass: pass, detail: issues.map(issueText)))
            case .skipped(let reason):
                skipped += 1
                rows.append(Row(fixture: label.video, status: "SKIP", pass: nil, detail: [reason]))
            }
        }

        if json {
            struct Out: Encodable {
                var strict: Bool; var passed: Int; var failed: Int; var skipped: Int; var softMisses: Int; var fixtures: [Row]
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(Out(strict: strict, passed: passed, failed: failed, skipped: skipped,
                                                  softMisses: soft, fixtures: rows)) {
                print(String(decoding: data, as: UTF8.self))
            }
        } else {
            if rows.isEmpty { print("No labelled fixtures in \(labelsDir.path)") }
            let width = max(rows.map(\.fixture.count).max() ?? 0, 7)
            for row in rows {
                print(row.fixture.padding(toLength: width, withPad: " ", startingAt: 0) + "  "
                      + row.status.padding(toLength: 4, withPad: " ", startingAt: 0) + "  " + (row.pass ?? "-"))
                for d in row.detail { print("    - \(d)") }
            }
            print("Summary: \(passed) passed, \(failed) failed, \(skipped) skipped, \(soft) soft misses"
                  + (strict ? " (strict)" : ""))
            print(notice)
        }
        return failed > 0 ? 1 : 0
    }

    static func issueText(_ issue: FixtureIssue) -> String {
        switch issue {
        case .repCountMismatch(let e, let a): "rep count: expected \(e), got \(a)"
        case .bottomTimeOutOfTolerance, .bottomTimeOutsideWindow: issue.message
        case .verdictMismatch(let r, let e, let a): "rep \(r + 1) verdict: expected \(e.rawValue), got \(verdictName(a))"
        case .falsePass(let r): "rep \(r + 1): FALSE PASS (labelled fail, analyzer said pass)"
        case .uncertainResult(let r, let e): "rep \(r + 1): analyzer uncertain, label \(e.rawValue)"
        case .warningsMismatch(let m, let u):
            "warnings: missing \(m.sorted()), unexpected \(u.sorted())"
        case .manifestHashMismatch(let e, let a): "video changed: sha256 \(a.prefix(12))... != manifest \(e.prefix(12))..."
        case .manifestSizeMismatch(let e, let a): "video changed: size \(a) != manifest \(e)"
        case .notInManifest(let v): "\(v) is not listed in manifest.json"
        case .analysisFailed(let m): "analysis failed: \(m)"
        }
    }
}

/// The pass the fixture closure ran with (the harness closure only returns the analysis).
private final class PassBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DetectionPass?
    var value: DetectionPass? { lock.withLock { stored } }
    func set(_ p: DetectionPass) { lock.withLock { stored = p } }
}
