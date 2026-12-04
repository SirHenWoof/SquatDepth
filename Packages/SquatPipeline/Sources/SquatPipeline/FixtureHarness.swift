import CryptoKit
import Foundation
import SquatCore

// Fixture harness. Label schema and comparison rules: see Fixtures/README.md.

/// Camera angle a fixture was filmed from.
public enum CameraAngle: String, Codable, Sendable, Equatable {
    case side
    case deg45 = "45"
    case front
}

/// Expected depth verdict in a label. `uncertain` means genuinely borderline: any result is accepted.
public enum LabelVerdict: String, Codable, Sendable, Equatable {
    case pass, fail, uncertain
}

/// One hand-labelled rep (time on the normalized timeline).
public struct FixtureRepLabel: Codable, Sendable, Equatable {
    public var bottomTime: Double
    public var verdict: LabelVerdict
    public var notes: String?

    public init(bottomTime: Double, verdict: LabelVerdict, notes: String? = nil) {
        self.bottomTime = bottomTime
        self.verdict = verdict
        self.notes = notes
    }
}

/// Errors from decoding a label file.
public enum FixtureLabelError: Error, Equatable {
    /// `schemaVersion` is not one this build understands. Message must name the found version.
    case unsupportedSchemaVersion(Int)
    /// Not valid JSON / missing or mistyped fields / bad enum value. Associated value = detail.
    case malformed(String)
}

extension FixtureLabelError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "unsupported schemaVersion \(v) (this build understands schemaVersion 1)"
        case .malformed(let detail):
            return "malformed fixture label: \(detail)"
        }
    }
}

/// Expected results for one fixture video (label schema v1).
public struct FixtureLabel: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var video: String
    public var notes: String
    public var cameraAngle: CameraAngle
    /// Case names of `AnalysisWarning`: "frontViewSuspected", "insufficientData", "lowOverallConfidence".
    public var expectedWarnings: [String]
    public var reps: [FixtureRepLabel]

    public init(
        schemaVersion: Int = 1, video: String, notes: String = "", cameraAngle: CameraAngle = .side,
        expectedWarnings: [String] = [], reps: [FixtureRepLabel] = []
    ) {
        self.schemaVersion = schemaVersion
        self.video = video
        self.notes = notes
        self.cameraAngle = cameraAngle
        self.expectedWarnings = expectedWarnings
        self.reps = reps
    }

    /// Decodes and validates. Checks `schemaVersion` BEFORE the rest so a future schema yields
    /// `unsupportedSchemaVersion`, not a confusing field error. Throws only `FixtureLabelError`.
    public static func decode(from data: Data) throws -> FixtureLabel {
        // Probe the version alone first: a future schema may rename other fields.
        struct VersionProbe: Decodable { var schemaVersion: Int }
        let decoder = JSONDecoder()
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: data)
        } catch {
            throw FixtureLabelError.malformed(describe(error))
        }
        guard probe.schemaVersion == 1 else { throw FixtureLabelError.unsupportedSchemaVersion(probe.schemaVersion) }
        do {
            return try decoder.decode(FixtureLabel.self, from: data)
        } catch {
            throw FixtureLabelError.malformed(describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        func path(_ c: DecodingError.Context) -> String {
            c.codingPath.map(\.stringValue).joined(separator: ".")
        }
        switch e {
        case .keyNotFound(let key, let c): return "missing field '\(key.stringValue)' at '\(path(c))'"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
            return "\(c.debugDescription) (at '\(path(c))')"
        @unknown default: return "\(e)"
        }
    }
}

/// A single way a fixture can disagree with its label or manifest.
public enum FixtureIssue: Sendable, Equatable {
    case repCountMismatch(expected: Int, actual: Int)
    case bottomTimeOutOfTolerance(rep: Int, expected: Double, actual: Double)
    case verdictMismatch(rep: Int, expected: LabelVerdict, actual: DepthVerdict)
    /// Result pass where label says fail. ALWAYS hard.
    case falsePass(rep: Int)
    /// Result uncertain where label says pass/fail. Soft; hard only in strict mode.
    case uncertainResult(rep: Int, expected: LabelVerdict)
    case warningsMismatch(missing: Set<String>, unexpected: Set<String>)
    case manifestHashMismatch(expected: String, actual: String)
    case manifestSizeMismatch(expected: Int, actual: Int)
    case notInManifest(video: String)
    case analysisFailed(String)
}

/// Result of comparing one analysis against its label.
public struct FixtureComparison: Sendable, Equatable {
    /// Hard failures. In strict mode soft misses are moved here.
    public var failures: [FixtureIssue]
    /// Soft misses (empty in strict mode).
    public var softMisses: [FixtureIssue]
    public var passed: Bool { failures.isEmpty }

    public init(failures: [FixtureIssue] = [], softMisses: [FixtureIssue] = []) {
        self.failures = failures
        self.softMisses = softMisses
    }
}

/// Applies the comparison rules from Fixtures/README.md.
public enum FixtureComparator {
    /// Inclusive: |actual - expected| <= 0.3 s passes (callers must tolerate floating-point error at
    /// exactly 0.3, e.g. 0.8 - 0.5 == 0.30000000000000004 must still pass).
    public static let bottomTimeTolerance: Double = 0.3

    public static func compare(label: FixtureLabel, result: AnalysisResult, strict: Bool = false) -> FixtureComparison {
        var hard: [FixtureIssue] = []
        var soft: [FixtureIssue] = []

        if label.reps.count != result.reps.count {
            hard.append(.repCountMismatch(expected: label.reps.count, actual: result.reps.count))
        }
        // Reps are matched strictly in order; extra reps on either side were reported above.
        for (i, (expected, actual)) in zip(label.reps, result.reps).enumerated() {
            // Epsilon so exactly-0.3 s passes despite binary floating point (0.8 - 0.5 > 0.3).
            if abs(actual.bottomTime - expected.bottomTime) > bottomTimeTolerance + 1e-9 {
                hard.append(.bottomTimeOutOfTolerance(rep: i, expected: expected.bottomTime, actual: actual.bottomTime))
            }
            switch (expected.verdict, actual.verdict) {
            case (.uncertain, _), (.pass, .pass), (.fail, .fail):
                break
            case (.fail, .pass):
                hard.append(.falsePass(rep: i))  // unsafe direction: always hard, even non-strict
            case (.pass, .uncertain), (.fail, .uncertain):
                soft.append(.uncertainResult(rep: i, expected: expected.verdict))
            case (.pass, .fail):
                hard.append(.verdictMismatch(rep: i, expected: expected.verdict, actual: actual.verdict))
            }
        }

        let expectedWarnings = Set(label.expectedWarnings)
        let actualWarnings = Set(result.warnings.map(warningName))
        if expectedWarnings != actualWarnings {
            hard.append(.warningsMismatch(
                missing: expectedWarnings.subtracting(actualWarnings),
                unexpected: actualWarnings.subtracting(expectedWarnings)))
        }

        if strict { return FixtureComparison(failures: hard + soft, softMisses: []) }
        return FixtureComparison(failures: hard, softMisses: soft)
    }

    /// Label-file name of a warning (the `AnalysisWarning` case name).
    public static func warningName(_ w: AnalysisWarning) -> String {
        switch w {
        case .frontViewSuspected: return "frontViewSuspected"
        case .insufficientData: return "insufficientData"
        case .lowOverallConfidence: return "lowOverallConfidence"
        }
    }
}

/// Name, size and SHA-256 of every fixture clip (`Fixtures/manifest.json`).
public struct FixtureManifest: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var name: String
        public var size: Int
        public var sha256: String  // lowercase hex

        public init(name: String, size: Int, sha256: String) {
            self.name = name
            self.size = size
            self.sha256 = sha256
        }
    }

    public var schemaVersion: Int
    public var videos: [Entry]

    public init(schemaVersion: Int = 1, videos: [Entry] = []) {
        self.schemaVersion = schemaVersion
        self.videos = videos
    }

    /// Lowercase hex SHA-256 of the file's bytes (streamed; must not load multi-GB files whole).
    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        // Foundation's read returns autoreleased Data; without a pool per iteration a multi-GB file
        // accumulates in RSS until the function returns. The closure can't `break`, hence `done`.
        var done = false
        while !done {
            try autoreleasepool {
                if let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                    hasher.update(data: chunk)
                } else {
                    done = true
                }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Empty array = file matches its entry. Otherwise `.notInManifest`, `.manifestSizeMismatch`
    /// and/or `.manifestHashMismatch`.
    public func verify(videoAt url: URL) throws -> [FixtureIssue] {
        let name = url.lastPathComponent
        guard let entry = videos.first(where: { $0.name == name }) else { return [.notInManifest(video: name)] }
        var issues: [FixtureIssue] = []
        // attributesOfItem does not follow symlinks (it reports the link's own length), so resolve first.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? -1
        if size != entry.size { issues.append(.manifestSizeMismatch(expected: entry.size, actual: size)) }
        // Hash even when the size differs, so the report is complete; the file is streamed.
        let hash = try Self.sha256Hex(ofFileAt: url)
        if hash != entry.sha256.lowercased() { issues.append(.manifestHashMismatch(expected: entry.sha256, actual: hash)) }
        return issues
    }
}

/// What happened when one fixture was run.
public enum FixtureOutcome: Sendable, Equatable {
    /// Passed (possibly with soft misses).
    case passed(softMisses: [FixtureIssue])
    case failed([FixtureIssue])
    /// Not a failure: e.g. the video file is not present locally.
    case skipped(reason: String)
}

/// Runs labelled fixtures against a caller-supplied analysis.
public enum FixtureHarness {
    /// Runs one labelled fixture. Order: video missing => `.skipped` (manifest/analysis not consulted);
    /// manifest mismatch => `.failed` WITHOUT running analysis; analysis throws =>
    /// `.failed([.analysisFailed])`; else compare.
    public static func run(
        label: FixtureLabel,
        videosDirectory: URL,
        manifest: FixtureManifest,
        strict: Bool = false,
        analyze: @Sendable (URL) async throws -> AnalysisResult
    ) async -> FixtureOutcome {
        // The label's video must be a bare file name; anything else could escape the videos directory.
        guard !label.video.isEmpty, label.video != ".", label.video != "..",
              !label.video.contains("/"), !label.video.contains("\\")
        else {
            return .failed([.analysisFailed(
                "invalid video name '\(label.video)': must be a file name inside the videos directory, without path components")])
        }
        let url = videosDirectory.appendingPathComponent(label.video)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .skipped(reason: "video \(label.video) not present in \(videosDirectory.path)")
        }
        do {
            let issues = try manifest.verify(videoAt: url)
            if !issues.isEmpty { return .failed(issues) }
        } catch {
            return .failed([.analysisFailed("manifest check failed: \(error.localizedDescription)")])
        }
        let result: AnalysisResult
        do {
            result = try await analyze(url)
        } catch {
            return .failed([.analysisFailed(String(describing: error))])
        }
        let comparison = FixtureComparator.compare(label: label, result: result, strict: strict)
        return comparison.passed ? .passed(softMisses: comparison.softMisses) : .failed(comparison.failures)
    }
}
