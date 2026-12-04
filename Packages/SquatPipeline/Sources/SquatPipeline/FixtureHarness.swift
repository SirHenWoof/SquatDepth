import Foundation
import SquatCore

// STUB (tester): declarations only. The cv-engineer implements; tests define the contract.
// Label schema: see Fixtures/README.md.

public enum CameraAngle: String, Codable, Sendable, Equatable {
    case side
    case deg45 = "45"
    case front
}

public enum LabelVerdict: String, Codable, Sendable, Equatable {
    case pass, fail, uncertain
}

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

public enum FixtureLabelError: Error, Equatable {
    /// `schemaVersion` is not one this build understands. Message must name the found version.
    case unsupportedSchemaVersion(Int)
    /// Not valid JSON / missing or mistyped fields / bad enum value. Associated value = detail.
    case malformed(String)
}

extension FixtureLabelError: LocalizedError {
    public var errorDescription: String? { nil }  // stub; real text must mention "schemaVersion" and the version
}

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
        throw PipelineStubError.notImplemented
    }
}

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

public enum FixtureComparator {
    /// Inclusive: |actual - expected| <= 0.3 s passes (callers must tolerate floating-point error at
    /// exactly 0.3, e.g. 0.8 - 0.5 == 0.30000000000000004 must still pass).
    public static let bottomTimeTolerance: Double = 0.3

    public static func compare(label: FixtureLabel, result: AnalysisResult, strict: Bool = false) -> FixtureComparison {
        FixtureComparison()  // stub
    }
}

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
        throw PipelineStubError.notImplemented
    }

    /// Empty array = file matches its entry. Otherwise `.notInManifest`, `.manifestSizeMismatch`
    /// and/or `.manifestHashMismatch`.
    public func verify(videoAt url: URL) throws -> [FixtureIssue] {
        throw PipelineStubError.notImplemented
    }
}

public enum FixtureOutcome: Sendable, Equatable {
    /// Passed (possibly with soft misses).
    case passed(softMisses: [FixtureIssue])
    case failed([FixtureIssue])
    /// Not a failure: e.g. the video file is not present locally.
    case skipped(reason: String)
}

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
        .skipped(reason: "stub")
    }
}
