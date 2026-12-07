import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A video received from `PhotosPicker`, already staged into the app's import workspace.
///
/// The system deletes the file it hands to the `FileRepresentation` closure as soon as that closure returns,
/// so staging MUST happen inside it. `stageReceivedFile` moves the file (copying when the move fails) into the
/// workspace of the default `VideoImporter` (the app's temporary directory, the same workspace the app's
/// importer sweeps), honours cancellation and leaves nothing behind when cancelled or failing. The staged
/// copy is later discarded by `RootView` once the view model has made its own working copy.
struct VideoFileTransferable: Transferable, Sendable {
    /// The staged copy inside the workspace.
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie, shouldAttemptToOpenInPlace: false) { received in
            let store = VideoImporter()
            let staged = try await stageReceivedFile(received.file, store: store, storage: store.storage)
            return VideoFileTransferable(url: staged)
        }
    }
}

/// Pure staging of a file received from `PhotosPicker` into the import workspace of `store`.
///
/// Contract (T1.2): throws `CancellationError` when cancelled before or during staging; checks `storage.freeBytes()`
/// against the received file's size BEFORE touching the workspace (free < size -> `VideoImportError.insufficientSpace`,
/// free == size passes; unknown size skips the check); tries `moveItem` first and falls back to a copy when the move
/// throws; out-of-space errors map to `.insufficientSpace`, other failures to `.copyFailed`; the staged file is
/// `<workspace>/<uuid>/<received filename>`; nothing is left in the workspace on any failure or cancellation.
///
/// The copy fallback uses `store.copyItem`. The received file is not security scoped, so no scope is started.
func stageReceivedFile(
    _ received: URL,
    store: VideoImporter,
    storage: any StorageChecking,
    moveItem: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
) async throws -> URL {
    try Task.checkCancellation()
    // Checked before anything is created, so a refusal leaves no workspace or `<uuid>` directory. A move on the
    // same volume needs no extra space, but the system may hand the file over on another volume (and the copy
    // fallback always needs it), so the received size is required either way.
    if let size = VideoImporter.fileSize(of: received), storage.freeBytes() < size {
        throw VideoImportError.insufficientSpace
    }
    let fileManager = FileManager.default
    let directory = store.workspaceDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        // Best effort: the temporary directory is not backed up anyway.
        try? mutableDirectory.setResourceValues(values)

        try Task.checkCancellation()
        let name = received.lastPathComponent.isEmpty ? "video" : received.lastPathComponent
        let destination = directory.appendingPathComponent(name, isDirectory: false)
        do {
            try moveItem(received, destination)
        } catch {
            // A failed move may leave a partial destination; clear it so the copy starts clean.
            try? fileManager.removeItem(at: destination)
            try store.copyItem(received, destination)
        }
        // Neither primitive is interruptible; honour a cancellation that arrived meanwhile.
        try Task.checkCancellation()
        return destination
    } catch {
        try? fileManager.removeItem(at: directory)
        if error is CancellationError { throw error }
        if VideoImportError.isOutOfSpace(error) { throw VideoImportError.insufficientSpace }
        throw VideoImportError.copyFailed
    }
}

/// The message ImportView shows for a failed pick: the specific import failure (`notEnoughSpace`,
/// `couldNotImport`, ...) when one can be found in `error` or its underlying errors (the system may wrap what
/// the `FileRepresentation` closure threw), else `.couldNotImport`. Nil for a cancellation (nothing to show).
func importFailure(for error: Error) -> AnalysisFailure? {
    var current: Error? = error
    var depth = 0
    while let candidate = current, depth < 8 {
        if candidate is CancellationError { return nil }
        if (candidate as? CocoaError)?.code == .userCancelled { return nil }
        if candidate is VideoImportError || candidate is AnalysisFailure {
            if case .failure(let failure) = FailureMapping.outcome(for: candidate) { return failure }
        }
        if VideoImportError.isOutOfSpace(candidate) { return .notEnoughSpace }
        current = (candidate as NSError).userInfo[NSUnderlyingErrorKey] as? Error
        depth += 1
    }
    return .couldNotImport
}
