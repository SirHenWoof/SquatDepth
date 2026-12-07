import Foundation
import SquatCore
import SquatPipeline

/// Writes a session's diagnostics (D9) as a `.squatdiag` (`DiagnosticsFileCodec` container from T4.1: candidates codec
/// plus JSON with choice, configuration, selection summary, app and pipeline version) into the import workspace, so the
/// launch sweep removes it. Contents: keypoints only; never video bytes, file paths or a user name.
///
/// Contract (pinned by DiagnosticsExportTests):
///  * `export` creates `<workspaceDirectory>/<uuid>/Diagnostics.squatdiag` (the name carries nothing from the video's
///    name) and returns it; each call uses a fresh directory; the file decodes with `DiagnosticsFileCodec` to the
///    session's candidates, choice and configuration, `PipelineVersion.current` and `appVersion`.
///  * `remove(_:)` deletes the file and its `<uuid>` directory; a missing file is fine.
public struct DiagnosticsExport: Sendable {
    public static let fileName = "Diagnostics.squatdiag"

    public let workspaceDirectory: URL
    public let appVersion: String

    public init(workspaceDirectory: URL, appVersion: String) {
        self.workspaceDirectory = workspaceDirectory
        self.appVersion = appVersion
    }

    public func export(_ session: AnalysisSession) throws -> URL {
        throw CocoaError(.featureUnsupported)  // TODO(engineer)
    }

    public func remove(_ file: URL) {
        // TODO(engineer)
    }
}
