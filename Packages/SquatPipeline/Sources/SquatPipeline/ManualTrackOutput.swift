import Foundation

/// Text and JSON shapes for `squat-cli --track N` (milestone 5, P3). Pure; the CLI prints these verbatim
/// so they are testable without running the executable.
/// Contract: Tests/SquatPipelineTests/CLITrackChoiceTests.swift.
public enum ManualTrackOutput {
    /// The `choice` value in `--json` output. Only emitted when `--track` is given (so output without
    /// `--track` stays byte-identical). Encodes as the string `"automatic"` or the object `{"track": N}`.
    public enum JSONChoice: Encodable, Equatable, Sendable {
        case automatic
        case track(TrackID)

        private enum CodingKeys: String, CodingKey { case track }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .automatic:
                var c = encoder.singleValueContainer()
                try c.encode("automatic")
            case let .track(id):
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(id, forKey: .track)
            }
        }
    }

    /// `choice: track N (manual)`.
    public static func choiceLine(track id: TrackID) -> String {
        "choice: track \(id) (manual)"
    }

    /// nil when `id` is one of `selection.tracks`; otherwise
    /// `unknown track N; known track ids: 0, 2, 3` (ascending, unique) or `...; known track ids: none`.
    public static func unknownTrackMessage(_ id: TrackID, in selection: SubjectSelection) -> String? {
        let known = Set(selection.tracks.map(\.id))
        guard !known.contains(id) else { return nil }
        let list = known.isEmpty ? "none" : known.sorted().map(String.init).joined(separator: ", ")
        return "unknown track \(id); known track ids: \(list)"
    }
}
