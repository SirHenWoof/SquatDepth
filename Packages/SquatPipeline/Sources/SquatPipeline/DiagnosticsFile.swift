import Foundation
import SquatCore

// The `.squatdiag` container, shared by `squat-cli --replay` (T4.1) and the app exporter (T4.2).
//
// Format v1, integers little-endian:
//   "SQDG" (4 bytes ASCII), u16 formatVersion (= 1), u32 jsonLength, jsonLength bytes of UTF-8 JSON metadata
//   (app/pipeline version, choice, full analyzer configuration, selection summary, and `"pass": "mirrored"` only
//   when the mirrored pass was analyzed), u32 candidatesLength, then candidatesLength bytes of `CandidateSetCodec`
//   data (v2 for a mirrored set, carrying the plain companion); nothing after it.
// The container stays v1 for the mirror pass: the metadata `pass` key is optional (absent = plain), and the
// candidate blob is authoritative for the pass and the companion; the key is a readable copy and is not checked.
// Both sections are length-prefixed so a cut-short file is always `.truncated` (the LZFSE stream inside the
// candidate blob cannot tell a missing tail from damage) and trailing bytes are `.corrupt`.
// Never contains video, paths or a user name: only keypoints, times, the aspect ratio and the metadata above.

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
        self.init(
            appVersion: appVersion, pipelineVersion: PipelineVersion.current, choice: choice,
            analyzerConfiguration: analyzerConfiguration,
            selection: DiagnosticsSelectionSummary(selection), candidates: candidates)
    }

    /// Replays the stored candidates: `SubjectSelection.select(from:)` once, then
    /// `PosePipeline.debugReport(from:selection:choice:analyzer:)` with `trackOverride.map { .track($0) } ?? choice`
    /// and `SquatAnalyzer(configuration: analyzerConfiguration)`.
    public func debugReport(trackOverride: TrackID? = nil) -> DebugReport {
        debugReport(trackOverride: trackOverride, selection: replaySelection())
    }

    /// The selection recomputed from the stored candidates (what the replay analyzes against). Call once and
    /// pass it to `debugReport(trackOverride:selection:)` to validate a track id before analyzing.
    public func replaySelection() -> SubjectSelection {
        SubjectSelection.select(from: candidates)
    }

    /// The choice the replay analyzes: the override if given, else the stored choice.
    public func effectiveChoice(trackOverride: TrackID? = nil) -> SubjectChoice {
        trackOverride.map { .track($0) } ?? choice
    }

    /// Replay against an already computed `replaySelection()` (no relinking).
    public func debugReport(trackOverride: TrackID?, selection: SubjectSelection) -> DebugReport {
        PosePipeline.debugReport(
            from: candidates, selection: selection, choice: effectiveChoice(trackOverride: trackOverride),
            analyzer: SquatAnalyzer(configuration: analyzerConfiguration))
    }
}

extension DiagnosticsSelectionSummary {
    /// Summary of a live selection: status name, automatic choice and per-track id/eligible/score (by id).
    public init(_ selection: SubjectSelection) {
        let status = switch selection.status {
        case .chosen: "chosen"
        case .ambiguous: "ambiguous"
        case .none: "none"
        }
        let tracks = selection.tracks.map(\.id).sorted().map { id in
            let score = selection.scores[id]
            return DiagnosticsTrackSummary(id: id, eligible: score?.eligible ?? false, score: score?.score ?? 0)
        }
        self.init(status: status, autoChoice: selection.autoChoice, tracks: tracks)
    }
}

public enum DiagnosticsFileCodec {
    public static let magic = "SQDG"

    static let headerSize = 10
    /// Upper bound on the declared JSON size, so a corrupt header cannot trigger a huge allocation.
    static let maxJSONLength = 16 * 1024 * 1024

    public static func encode(_ file: DiagnosticsFile) throws -> Data {
        guard file.formatVersion == DiagnosticsFile.currentFormatVersion else {
            throw DiagnosticsFileError.unsupportedVersion(file.formatVersion)
        }
        let json: Data
        let blob: Data
        do {
            json = try makeEncoder().encode(Metadata(file))
            blob = try CandidateSetCodec.encode(file.candidates)
        } catch {
            throw DiagnosticsFileError.corrupt
        }
        guard json.count <= maxJSONLength, blob.count <= Int(UInt32.max) else { throw DiagnosticsFileError.corrupt }
        var out = Data(capacity: headerSize + json.count + 4 + blob.count)
        out.append(contentsOf: Array(magic.utf8))
        appendLE(&out, UInt64(DiagnosticsFile.currentFormatVersion), bytes: 2)
        appendLE(&out, UInt64(json.count), bytes: 4)
        out.append(json)
        appendLE(&out, UInt64(blob.count), bytes: 4)
        out.append(blob)
        return out
    }

    /// Never traps on bad input; throws `DiagnosticsFileError`.
    public static func decode(_ data: Data) throws -> DiagnosticsFile {
        let bytes = [UInt8](data)  // zero-based indices whatever slice `data` is
        let magicBytes = Array(magic.utf8)
        // Check whatever magic prefix is present, so short garbage reports badMagic and a short SQDG truncated.
        guard !bytes.isEmpty, Array(bytes.prefix(4)) == Array(magicBytes.prefix(min(4, bytes.count))) else {
            throw DiagnosticsFileError.badMagic
        }
        guard bytes.count >= 6 else { throw DiagnosticsFileError.truncated }
        let version = Int(readLE(bytes, at: 4, bytes: 2))
        guard version == DiagnosticsFile.currentFormatVersion else { throw DiagnosticsFileError.unsupportedVersion(version) }
        guard bytes.count >= headerSize else { throw DiagnosticsFileError.truncated }
        let jsonLength = Int(readLE(bytes, at: 6, bytes: 4))
        guard jsonLength <= maxJSONLength else { throw DiagnosticsFileError.corrupt }
        let blobLengthAt = headerSize + jsonLength
        guard bytes.count >= blobLengthAt + 4 else { throw DiagnosticsFileError.truncated }
        let blobLength = Int(readLE(bytes, at: blobLengthAt, bytes: 4))
        let blobStart = blobLengthAt + 4
        guard bytes.count >= blobStart + blobLength else { throw DiagnosticsFileError.truncated }
        guard bytes.count == blobStart + blobLength else { throw DiagnosticsFileError.corrupt }

        let metadata: Metadata
        let candidates: CandidateSet
        do {
            metadata = try JSONDecoder.squatdiag.decode(Metadata.self, from: Data(bytes[headerSize..<blobLengthAt]))
            candidates = try CandidateSetCodec.decode(Data(bytes[blobStart...]))
        } catch {
            // Lengths matched, so the content itself is bad (including a blob with a newer codec version:
            // a v1 container only ever wraps what this build's codec reads).
            throw DiagnosticsFileError.corrupt
        }
        return DiagnosticsFile(
            formatVersion: version, appVersion: metadata.appVersion, pipelineVersion: metadata.pipelineVersion,
            choice: metadata.choice.value, analyzerConfiguration: metadata.analyzerConfiguration.value,
            selection: metadata.selection, candidates: candidates)
    }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]  // deterministic bytes for the same file
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    private static func appendLE(_ data: inout Data, _ value: UInt64, bytes: Int) {
        for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(i)))) }
    }

    private static func readLE(_ bytes: [UInt8], at offset: Int, bytes count: Int) -> UInt64 {
        (0..<count).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << (8 * UInt64($1)) }
    }

    // MARK: JSON metadata

    struct Metadata: Codable {
        var appVersion: String
        var pipelineVersion: Int
        var choice: ChoiceDTO
        var analyzerConfiguration: ConfigurationDTO
        var selection: DiagnosticsSelectionSummary
        /// "mirrored" when the stored candidates are the mirrored pass; omitted for plain, so a plain file has the
        /// same keys (and a v1 candidate blob) as before. Decoded with `decodeIfPresent` (synthesized for an
        /// Optional) and kept as a String, so an unknown value never rejects a file.
        var pass: String?

        init(_ f: DiagnosticsFile) {
            appVersion = f.appVersion; pipelineVersion = f.pipelineVersion; choice = ChoiceDTO(f.choice)
            analyzerConfiguration = ConfigurationDTO(f.analyzerConfiguration); selection = f.selection
            pass = f.candidates.pass == .mirrored ? "mirrored" : nil
        }
    }

    /// `{"kind": "automatic"}`, `{"kind": "track", "track": N}` or `{"kind": "point", "x":, "y":, "frameIndex":}`.
    struct ChoiceDTO: Codable {
        var value: SubjectChoice
        init(_ value: SubjectChoice) { self.value = value }

        private enum Keys: String, CodingKey { case kind, track, x, y, frameIndex }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            switch try c.decode(String.self, forKey: .kind) {
            case "automatic": value = .automatic
            case "track": value = .track(try c.decode(TrackID.self, forKey: .track))
            case "point":
                value = .point(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y),
                               frameIndex: try c.decode(Int.self, forKey: .frameIndex))
            default:
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown choice kind")
            }
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            switch value {
            case .automatic: try c.encode("automatic", forKey: .kind)
            case let .track(id): try c.encode("track", forKey: .kind); try c.encode(id, forKey: .track)
            case let .point(x, y, frameIndex):
                try c.encode("point", forKey: .kind); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
                try c.encode(frameIndex, forKey: .frameIndex)
            }
        }
    }

    /// Every `SquatAnalyzer.Configuration` field by name. `Configuration` is not Codable (SquatCore stays free of
    /// persistence concerns), so the fields are listed here (computed: key-path arrays are not Sendable statics); `DiagnosticsFileCoverageTests` fails when a field
    /// is added to `Configuration` but not to these tables. A key missing from a file decodes as the default
    /// (an older exporter did not have that knob, so it ran with the behaviour the default preserves). Exception:
    /// `trimToSquats` and `trimPadding` (pipeline 2) default to trimming, which pipeline-1 exports did not do;
    /// a replay re-measures with today's pipeline, and the CLI already warns when the pipeline version differs.
    /// The one Bool field, `trimToSquats`, rides in the `ints` table as 0/1 (any non-zero decodes as true), so
    /// the two tables still name every field.
    struct ConfigurationDTO: Codable {
        typealias C = SquatAnalyzer.Configuration
        static var doubles: [(String, WritableKeyPath<C, Double>)] { [
            ("validConfidence", \.validConfidence), ("depthBand", \.depthBand), ("topOfKneeOffset", \.topOfKneeOffset),
            ("smoothingWindow", \.smoothingWindow), ("maxInterpolationGap", \.maxInterpolationGap),
            ("minExcursion", \.minExcursion), ("phaseFraction", \.phaseFraction), ("minRepSeparation", \.minRepSeparation),
            ("minRepConfidence", \.minRepConfidence), ("minValidFraction", \.minValidFraction),
            ("minSideCoverage", \.minSideCoverage), ("frontViewRatio", \.frontViewRatio),
            ("frontViewFrameFraction", \.frontViewFrameFraction), ("bottomWindow", \.bottomWindow),
            ("minOverallConfidence", \.minOverallConfidence), ("maxRepKneeAngleDegrees", \.maxRepKneeAngleDegrees),
            ("minDepthHoldSeconds", \.minDepthHoldSeconds), ("trimPadding", \.trimPadding),
        ] }
        static var ints: [(String, WritableKeyPath<C, Int>)] { [
            ("minFrames", \.minFrames), ("minDepthHoldFrames", \.minDepthHoldFrames),
            ("trimToSquats", \.trimToSquatsAsInt),
        ] }

        var value: C
        init(_ value: C) { self.value = value }

        private struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { stringValue = s }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            var v = C()
            for (name, kp) in Self.doubles { if let x = try c.decodeIfPresent(Double.self, forKey: Key(name)) { v[keyPath: kp] = x } }
            for (name, kp) in Self.ints { if let x = try c.decodeIfPresent(Int.self, forKey: Key(name)) { v[keyPath: kp] = x } }
            value = v
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            for (name, kp) in Self.doubles { try c.encode(value[keyPath: kp], forKey: Key(name)) }
            for (name, kp) in Self.ints { try c.encode(value[keyPath: kp], forKey: Key(name)) }
        }
    }
}

private extension SquatAnalyzer.Configuration {
    /// `trimToSquats` as 0/1 for the `ints` table of `ConfigurationDTO`.
    var trimToSquatsAsInt: Int {
        get { trimToSquats ? 1 : 0 }
        set { trimToSquats = newValue != 0 }
    }
}

private extension JSONDecoder {
    static var squatdiag: JSONDecoder {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }
}
