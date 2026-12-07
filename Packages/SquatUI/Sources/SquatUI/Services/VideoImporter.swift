import Foundation
import SquatPipeline

/// Abstraction over security-scoped resource access (injectable so tests can count calls).
public protocol SecurityScopeAccessing: Sendable {
    /// Starts access; returns false for URLs that are not security scoped (e.g. already local files).
    func startAccessing(_ url: URL) -> Bool
    /// Ends access. Called exactly once per `startAccessing` that returned true, even when the copy fails.
    func stopAccessing(_ url: URL)
}

/// Production scope: `URL.startAccessingSecurityScopedResource()` / `stopAccessing...`.
public struct SystemSecurityScope: SecurityScopeAccessing {
    public init() {}
    public func startAccessing(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    public func stopAccessing(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

/// Owns the on-disk workspace for working copies.
public protocol VideoStore: Sendable {
    /// Removes the working copy's whole import directory. Silent when already gone; refuses (no-op) for
    /// anything outside the workspace.
    func discard(_ clip: URL)
    /// Launch sweep: removes every stale import directory in the workspace.
    func sweepStaleImports()
    /// M5 C7: a fresh `<workspace>/<uuid>/recording.mov` for `ClipWriter`. The `<uuid>` directory exists and is
    /// excluded from backup; the file itself does NOT exist yet (ClipWriter refuses existing files). The
    /// recording is a staged copy: `discard` and `sweepStaleImports` remove it like any import, and it is
    /// passed through `importVideo(from:)` (then discarded) exactly like a Photos pick.
    func makeRecordingDestination() throws -> URL
}

/// Copies a picked video into the workspace.
public protocol VideoImporting: VideoStore {
    /// Copies `source` to `<base>/SquatDepthImports/<uuid>/<source filename>` and returns the copy.
    /// Throws `VideoImportError.insufficientSpace` when the volume has less free space than the source needs
    /// (checked before copying) or the copy runs out of space, `VideoImportError.copyFailed` on any other I/O
    /// failure, and `CancellationError` when the calling task is cancelled (nothing is left behind in any case).
    func importVideo(from source: URL) async throws -> URL
}

/// Import failure (`copyFailed` maps to `AnalysisFailure.couldNotImport`, `insufficientSpace` to `.notEnoughSpace`).
public enum VideoImportError: Error, Equatable {
    case copyFailed
    /// Free space < source size before copying, or the copy hit `CocoaError.fileWriteOutOfSpace` / `ENOSPC`.
    case insufficientSpace

    /// True for `CocoaError.fileWriteOutOfSpace` and POSIX `ENOSPC`, also when wrapped as an underlying error.
    static func isOutOfSpace(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOSPC) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(underlying) }
        return false
    }
}

/// The importer's default free-space source: the volume holding the workspace. An unreadable volume reports
/// `Int64.max` so a failed read never blocks an import (the copy itself still reports running out of space).
struct ImportVolumeStorage: StorageChecking {
    let url: URL
    func freeBytes() -> Int64 { StorageReader.freeBytes(forVolumeContaining: url) ?? .max }
}

/// File-system importer. Workspace = `baseDirectory/SquatDepthImports`; each import gets a fresh
/// `<uuid>` directory marked excluded-from-backup. Security scope is started on `source` and stopped
/// exactly once per successful start, on every exit path.
public struct VideoImporter: VideoImporting {
    public static let workspaceFolderName = "SquatDepthImports"

    public let baseDirectory: URL
    public let scope: any SecurityScopeAccessing
    /// Free space checked before copying: free >= source size passes (boundary inclusive).
    public let storage: any StorageChecking
    /// Copy primitive (injectable so tests can simulate `CocoaError.fileWriteOutOfSpace`).
    public let copyItem: @Sendable (URL, URL) throws -> Void

    /// - Parameters:
    ///   - baseDirectory: Defaults to the app's temporary directory.
    ///   - storage: Defaults to the free space of the volume holding `baseDirectory`.
    public init(
        baseDirectory: URL = FileManager.default.temporaryDirectory,
        scope: any SecurityScopeAccessing = SystemSecurityScope(),
        storage: (any StorageChecking)? = nil,
        copyItem: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) {
        self.storage = storage ?? ImportVolumeStorage(url: baseDirectory)
        self.copyItem = copyItem
        self.baseDirectory = baseDirectory
        self.scope = scope
    }

    /// `baseDirectory/SquatDepthImports`.
    public var workspaceDirectory: URL {
        baseDirectory.appendingPathComponent(Self.workspaceFolderName, isDirectory: true)
    }

    public func importVideo(from source: URL) async throws -> URL {
        try Task.checkCancellation()
        let scoped = scope.startAccessing(source)
        defer { if scoped { scope.stopAccessing(source) } }

        let fileManager = FileManager.default
        // Checked before anything is created, so a refusal leaves no `<uuid>` directory. An unknown size skips
        // the check (the copy still reports running out of space).
        if let size = Self.fileSize(of: source), storage.freeBytes() < size {
            throw VideoImportError.insufficientSpace
        }
        let directory = workspaceDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDirectory = directory
            // Best effort: the temporary directory is not backed up anyway.
            try? mutableDirectory.setResourceValues(values)

            try Task.checkCancellation()
            let name = source.lastPathComponent.isEmpty ? "video" : source.lastPathComponent
            let destination = directory.appendingPathComponent(name, isDirectory: false)
            try copyItem(source, destination)
            // `copyItem` is not interruptible; honour a cancellation that arrived meanwhile.
            try Task.checkCancellation()
            return destination
        } catch {
            try? fileManager.removeItem(at: directory)
            if error is CancellationError { throw error }
            if VideoImportError.isOutOfSpace(error) { throw VideoImportError.insufficientSpace }
            throw VideoImportError.copyFailed
        }
    }

    /// Size of `source` in bytes, or nil when it cannot be read.
    static func fileSize(of source: URL) -> Int64? {
        guard let values = try? source.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize
        else { return nil }
        return Int64(size)
    }

    public func discard(_ clip: URL) {
        let directory = clip.deletingLastPathComponent()
        // Only `<workspace>/<uuid>/<file>` is ever deleted; symlinks are resolved so /var vs /private/var
        // spellings compare equal.
        guard UUID(uuidString: directory.lastPathComponent) != nil,
            directory.deletingLastPathComponent().resolvingSymlinksInPath()
                == workspaceDirectory.resolvingSymlinksInPath()
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    public func makeRecordingDestination() throws -> URL {
        let fileManager = FileManager.default
        let directory = workspaceDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            // Creates the workspace too when missing; throws when something (e.g. a file) blocks the path.
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw VideoImportError.copyFailed
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        // Best effort, as for imports: the temporary directory is not backed up anyway.
        try? mutableDirectory.setResourceValues(values)
        // The file is deliberately not created: ClipWriter refuses existing files.
        return directory.appendingPathComponent(Self.recordingFileName, isDirectory: false)
    }

    /// File name of an in-app recording inside its `<uuid>` directory.
    static let recordingFileName = "recording.mov"

    public func sweepStaleImports() {
        let fileManager = FileManager.default
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: workspaceDirectory, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries { try? fileManager.removeItem(at: entry) }
    }
}
