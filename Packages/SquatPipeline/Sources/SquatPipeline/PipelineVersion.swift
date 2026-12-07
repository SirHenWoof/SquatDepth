import Foundation

/// Version of the measurement pipeline (linking, scoring, analyzer rules). Bump whenever a change can alter
/// a report computed from the same `CandidateSet`; history entries saved under another value are re-measured.
public enum PipelineVersion {
    /// 1 = the milestone 6 baseline (first version stored with history entries).
    public static let current: Int = 1
}
