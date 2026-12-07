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

    /// Production exporter: the importer's workspace and the bundle's "short (build)" version.
    public static func live(workspaceDirectory: URL, bundle: Bundle = .main) -> DiagnosticsExport {
        DiagnosticsExport(workspaceDirectory: workspaceDirectory, appVersion: appVersion(of: bundle))
    }

    /// "1.2 (34)" from the bundle's Info.plist; "unknown" parts when missing (e.g. under `swift test`).
    static func appVersion(of bundle: Bundle) -> String {
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(short) (\(build))"
    }

    /// Encodes the session's keypoints and metadata only. `session.videoURL` is deliberately never read.
    public func export(_ session: AnalysisSession) throws -> URL {
        let file = DiagnosticsFile(
            appVersion: appVersion, choice: session.choice, analyzerConfiguration: session.analyzerConfiguration,
            selection: session.selection, candidates: session.candidates)
        let data = try DiagnosticsFileCodec.encode(file)

        let fileManager = FileManager.default
        let directory = workspaceDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        // Best effort, as for imports: the temporary directory is not backed up anyway.
        try? mutableDirectory.setResourceValues(values)

        let destination = directory.appendingPathComponent(Self.fileName, isDirectory: false)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        return destination
    }

    /// Deletes the file and its `<uuid>` directory. Only ever deletes `<workspace>/<uuid>/`; a missing file is fine.
    public func remove(_ file: URL) {
        let directory = file.deletingLastPathComponent()
        guard UUID(uuidString: directory.lastPathComponent) != nil,
              directory.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                == workspaceDirectory.resolvingSymlinksInPath().standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
