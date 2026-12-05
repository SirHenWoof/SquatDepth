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
