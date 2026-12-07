import Foundation
import SquatCore

// TODO(engineer): T4.1 stubs only (compile-only, no logic). Contract: Tests/SquatPipelineTests/CLIReplayTests.swift.
//
// The `.squatdiag` container, shared by `squat-cli --replay` (T4.1) and the app exporter (T4.2).
// Planned layout (engineer may refine, tests only use the API below):
//   "SQDG" (4 bytes ASCII), u16 formatVersion (= 1), u32 jsonLength, JSON metadata (`DiagnosticsMetadata`),
//   then the `CandidateSetCodec` bytes for the rest of the file.
// Never contains video, paths or a user name.

/// Failures of `DiagnosticsFileCodec.decode` (and `encode`).
public enum DiagnosticsFileError: Error, Equatable, Sendable {
    /// Does not start with `SQDG` (including empty data and a bare candidate-set file).
    case badMagic
    /// Ends before the header, JSON or candidates are complete.
    case truncated
    /// Newer/unknown container version.
    case unsupportedVersion(Int)
    /// Right header, but the JSON or candidates do not parse.
    case corrupt
}

/// One track of the automatic selection, as recorded in the file (summary only; ids, scores, no keypoints).
public struct DiagnosticsTrackSummary: Codable, Sendable, Equatable {
    public var id: Int
    public var eligible: Bool
    public var score: Double
    public init(id: Int, eligible: Bool, score: Double) { self.id = id; self.eligible = eligible; self.score = score }
}

/// Selection summary at export time.
public struct DiagnosticsSelectionSummary: Codable, Sendable, Equatable {
    /// "chosen", "ambiguous" or "none".
    public var status: String
    public var autoChoice: Int?
    public var tracks: [DiagnosticsTrackSummary]
    public init(status: String, autoChoice: Int?, tracks: [DiagnosticsTrackSummary]) {
        self.status = status; self.autoChoice = autoChoice; self.tracks = tracks
    }
}

/// Everything a `.squatdiag` file carries.
public struct DiagnosticsFile: Sendable, Equatable {
    public static let fileExtension = "squatdiag"
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// e.g. "1.0 (42)"; free text, not interpreted.
    public var appVersion: String
    /// `PipelineVersion.current` of the exporting build.
    public var pipelineVersion: Int
    /// Who was analyzed when exported (`.automatic`, `.track(n)`, `.point`).
    public var choice: SubjectChoice
    public var analyzerConfiguration: SquatAnalyzer.Configuration
    public var selection: DiagnosticsSelectionSummary
    public var candidates: CandidateSet

    public init(
        formatVersion: Int = DiagnosticsFile.currentFormatVersion, appVersion: String, pipelineVersion: Int,
        choice: SubjectChoice, analyzerConfiguration: SquatAnalyzer.Configuration,
        selection: DiagnosticsSelectionSummary, candidates: CandidateSet
    ) {
        self.formatVersion = formatVersion; self.appVersion = appVersion; self.pipelineVersion = pipelineVersion
        self.choice = choice; self.analyzerConfiguration = analyzerConfiguration
        self.selection = selection; self.candidates = candidates
    }

    /// Builds a file from a live run (what the T4.2 exporter does): summary from `selection`.
    public init(
        appVersion: String, choice: SubjectChoice, analyzerConfiguration: SquatAnalyzer.Configuration,
        selection: SubjectSelection, candidates: CandidateSet
    ) {
        // TODO(engineer): fill `selection` summary from `selection` (status, autoChoice, tracks id/eligible/score).
        self.init(
            appVersion: appVersion, pipelineVersion: PipelineVersion.current, choice: choice,
            analyzerConfiguration: analyzerConfiguration,
            selection: DiagnosticsSelectionSummary(status: "none", autoChoice: nil, tracks: []), candidates: candidates)
    }

    /// Replays the stored candidates: `SubjectSelection.select(from:)` once, then
    /// `PosePipeline.debugReport(from:selection:choice:analyzer:)` with `trackOverride.map { .track($0) } ?? choice`
    /// and `SquatAnalyzer(configuration: analyzerConfiguration)`.
    public func debugReport(trackOverride: TrackID? = nil) -> DebugReport {
        // TODO(engineer): real replay. Stub: empty run.
        PosePipeline.debugReport(
            from: CandidateSet(times: [], candidates: [], imageAspectRatio: 1), selection: .empty, choice: .automatic,
            analyzer: SquatAnalyzer())
    }
}

public enum DiagnosticsFileCodec {
    public static let magic = "SQDG"

    public static func encode(_ file: DiagnosticsFile) throws -> Data {
        // TODO(engineer)
        throw DiagnosticsFileError.corrupt
    }

    /// Never traps on bad input; throws `DiagnosticsFileError`.
    public static func decode(_ data: Data) throws -> DiagnosticsFile {
        // TODO(engineer)
        throw DiagnosticsFileError.corrupt
    }
}
