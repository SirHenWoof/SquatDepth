import Foundation

/// Version of the measurement pipeline (linking, scoring, analyzer rules). Bump whenever a change can alter
/// a report computed from the same `CandidateSet`; history entries saved under another value are re-measured.
public enum PipelineVersion {
    /// TODO(engineer): final value; must be >= 1.
    public static let current: Int = 0
}
