import Foundation
import Testing
@testable import SquatUI

/// M5 C7: `VideoStore.makeRecordingDestination()` hands `ClipWriter` a fresh `<workspace>/<uuid>/recording.mov`.
/// The recording is staged like a Photos pick: it goes through `importVideo(from:)` for a separate working
/// copy, and is then discarded. Recordings live under the swept workspace, so orphans go at the next launch.
@Suite("Recording destination (C7)", .timeLimit(.minutes(1)))
struct RecordingDestinationTests {
    typealias Rig = VideoImporterTests.Rig

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    // MARK: Shape

    @Test func destinationIsRecordingMovInAUUIDDirectoryDirectlyUnderTheWorkspace() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        #expect(url.lastPathComponent == "recording.mov")
        #expect(url.isFileURL)
        let dir = url.deletingLastPathComponent()
        #expect(UUID(uuidString: dir.lastPathComponent) != nil, "parent must be a <uuid> directory: \(dir.path)")
        #expect(dir.deletingLastPathComponent().resolvingSymlinksInPath()
            == rig.workspace.resolvingSymlinksInPath())
    }

    @Test func directoryExistsButTheFileDoesNot() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        #expect(isDirectory(url.deletingLastPathComponent()), "the <uuid> directory must already exist")
        #expect(!exists(url), "ClipWriter refuses existing files: the destination must not exist yet")
    }

    @Test func directoryIsExcludedFromBackup() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        let values = try url.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func createsTheWorkspaceWhenItDoesNotExistYet() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        #expect(!exists(rig.workspace))
        let url = try rig.importer.makeRecordingDestination()
        #expect(isDirectory(rig.workspace))
        #expect(isDirectory(url.deletingLastPathComponent()))
    }

    @Test func eachCallGetsItsOwnDirectory() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let a = try rig.importer.makeRecordingDestination()
        let b = try rig.importer.makeRecordingDestination()
        #expect(a != b)
        #expect(a.deletingLastPathComponent() != b.deletingLastPathComponent())
        #expect(rig.entries().count == 2)
    }

    @Test func destinationIsWritable() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        try Data("frames".utf8).write(to: url, options: .withoutOverwriting)
        #expect(try Data(contentsOf: url) == Data("frames".utf8))
    }

    @Test func unwritableWorkspaceThrowsAndLeavesNoDirectory() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try Data().write(to: rig.workspace)  // a FILE where the workspace directory must be
        #expect(throws: (any Error).self) { try rig.importer.makeRecordingDestination() }
        var dir: ObjCBool = true
        #expect(FileManager.default.fileExists(atPath: rig.workspace.path, isDirectory: &dir) && !dir.boolValue,
            "the blocking file is left as it was")
    }

    @Test func doesNotTouchTheSecurityScope() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        _ = try rig.importer.makeRecordingDestination()
        #expect(rig.scope.starts.isEmpty)
        #expect(rig.scope.stops.isEmpty)
    }

    // MARK: Cleanup paths

    @Test func discardRemovesTheRecordingAndItsDirectory() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        try Data("frames".utf8).write(to: url)
        rig.importer.discard(url)
        #expect(!exists(url))
        #expect(!exists(url.deletingLastPathComponent()))
        #expect(rig.entries().isEmpty)
    }

    /// The writer may fail before creating the file; discarding the destination still removes its directory.
    @Test func discardBeforeAnythingWasWrittenRemovesTheEmptyDirectory() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try rig.importer.makeRecordingDestination()
        rig.importer.discard(url)
        #expect(!exists(url.deletingLastPathComponent()))
        #expect(rig.entries().isEmpty)
    }

    @Test func discardOfOneRecordingLeavesOtherRecordingsAndImportsAlone() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let a = try rig.importer.makeRecordingDestination()
        let b = try rig.importer.makeRecordingDestination()
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let imported = try await rig.importer.importVideo(from: rig.source)
        rig.importer.discard(a)
        #expect(!exists(a))
        #expect(exists(b))
        #expect(exists(imported))
    }

    @Test func launchSweepRemovesRecordingsWrittenOrNot() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let written = try rig.importer.makeRecordingDestination()
        try Data("partial".utf8).write(to: written)  // an orphan left by a killed recording
        let empty = try rig.importer.makeRecordingDestination()
        #expect(rig.entries().count == 2)
        rig.importer.sweepStaleImports()
        #expect(rig.entries().isEmpty)
        #expect(!exists(written))
        #expect(!exists(empty.deletingLastPathComponent()))
        #expect(exists(rig.source))
    }

    // MARK: Staged like a Photos pick

    @Test func importingTheRecordingGivesASeparateWorkingCopy() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let recording = try rig.importer.makeRecordingDestination()
        try Data("recorded-bytes".utf8).write(to: recording)

        let copy = try await rig.importer.importVideo(from: recording)
        #expect(copy != recording)
        #expect(copy.deletingLastPathComponent() != recording.deletingLastPathComponent(),
            "the working copy needs its own <uuid> directory so discarding the staged recording cannot take it")
        #expect(UUID(uuidString: copy.deletingLastPathComponent().lastPathComponent) != nil)
        #expect(copy.lastPathComponent == "recording.mov")
        #expect(try Data(contentsOf: copy) == Data("recorded-bytes".utf8))
        #expect(exists(recording), "importing must leave the staged recording for the caller to discard")
        #expect(rig.entries().count == 2)
    }

    @Test func discardingTheStagedRecordingAfterImportKeepsTheWorkingCopy() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let recording = try rig.importer.makeRecordingDestination()
        try Data("recorded-bytes".utf8).write(to: recording)
        let copy = try await rig.importer.importVideo(from: recording)

        rig.importer.discard(recording)
        #expect(!exists(recording))
        #expect(!exists(recording.deletingLastPathComponent()))
        #expect(exists(copy))
        #expect(try Data(contentsOf: copy) == Data("recorded-bytes".utf8))
        #expect(rig.entries() == [copy.deletingLastPathComponent().lastPathComponent])

        rig.importer.discard(copy)  // reset / new import
        #expect(rig.entries().isEmpty)
    }

    @Test func aFailedImportOfTheRecordingLeavesOnlyTheStagedRecording() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let recording = try rig.importer.makeRecordingDestination()  // never written: the copy must fail
        await #expect(throws: VideoImportError.copyFailed) { try await rig.importer.importVideo(from: recording) }
        #expect(rig.entries() == [recording.deletingLastPathComponent().lastPathComponent])
        rig.importer.discard(recording)
        #expect(rig.entries().isEmpty)
    }
}

/// M5 C7: the `FakeImporter` double used by later recording-model tests (C9).
@Suite("FakeImporter recording destinations (C7)")
struct FakeImporterRecordingDestinationTests {
    @Test func handsOutDistinctRecordingURLsAndLogsThem() throws {
        let fake = FakeImporter()
        let a = try fake.makeRecordingDestination()
        let b = try fake.makeRecordingDestination()
        #expect(a == fake.recordingURL(1))
        #expect(b == fake.recordingURL(2))
        #expect(a.lastPathComponent == "recording.mov")
        #expect(a.deletingLastPathComponent() != b.deletingLastPathComponent())
        #expect(fake.recordingDestinations == [a, b])
        #expect(fake.sources.isEmpty, "making a destination is not an import")
    }

    @Test func throwsTheConfiguredErrorAndLogsNothing() {
        let fake = FakeImporter()
        fake.recordingDestinationError = VideoImportError.copyFailed
        #expect(throws: VideoImportError.copyFailed) { try fake.makeRecordingDestination() }
        #expect(fake.recordingDestinations.isEmpty)
    }

    @Test func orderRecordingImporterForwards() throws {
        let fake = FakeImporter()
        let wrapper = OrderRecordingImporter(fake, recorder: OrderRecorder())
        let url = try wrapper.makeRecordingDestination()
        #expect(fake.recordingDestinations == [url])
    }
}
