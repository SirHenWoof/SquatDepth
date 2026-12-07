import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A video received from `PhotosPicker`, already copied into the app's import workspace.
///
/// The system deletes the file it hands to the `FileRepresentation` closure as soon as that closure returns,
/// so the copy MUST happen inside it. The copy goes through `VideoImporter` (default base directory = the
/// app's temporary directory, the same workspace the app's importer sweeps), which honours cancellation
/// and leaves nothing behind when cancelled or failing. The staged copy is later discarded by `RootView`
/// once the view model has made its own working copy.
struct VideoFileTransferable: Transferable, Sendable {
    /// The staged copy inside the workspace.
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie, shouldAttemptToOpenInPlace: false) { received in
            try Task.checkCancellation()
            let staged = try await VideoImporter().importVideo(from: received.file)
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
func stageReceivedFile(
    _ received: URL,
    store: VideoImporter,
    storage: any StorageChecking,
    moveItem: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
) async throws -> URL {
    // TODO(engineer): implement per the contract above; wire into FileRepresentation and ImportView.
    throw VideoImportError.copyFailed
}
