import Foundation

/// Version of the measurement pipeline (linking, scoring, analyzer rules). Bump whenever a change can alter
/// a report computed from the same `CandidateSet`; history entries saved under another value are re-measured.
public enum PipelineVersion {
    /// 1 = the milestone 6 baseline (first version stored with history entries).
    /// 2 = trim to squats: coverage and mean confidence over present frames, and each set analysed on its own
    ///     window (`trimToSquats`, `trimPadding`), so side, thigh, baseline and warnings can change.
    /// 3 = mirror pass: Vision also runs on the mirrored frame and `PassChooser` may analyze that pass, and a
    ///     mirrored `.fail` stands only when the plain pass confirms it (else `.uncertain`, `hipMayBeHidden`).
    ///     Candidates stored by pipeline 2 are plain (codec v1), so re-measuring them gives the same reports;
    ///     the bump records that new reports may come from the mirrored pass (codec v2 with a plain companion).
    public static let current: Int = 3
}
