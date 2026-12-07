import Foundation
import Testing
@testable import SquatUI

@Suite("VideoImporter", .timeLimit(.minutes(1)))
struct VideoImporterTests {
    /// A source file in its own temp dir plus an importer rooted in a different temp dir.
    struct Rig {
        let root: URL
        let base: URL
        let source: URL
        let scope: RecordingScope
        let importer: VideoImporter
        var workspace: URL { base.appendingPathComponent("SquatDepthImports", isDirectory: true) }

        init(grants: Bool = true) throws {
            root = try Fixtures.tempDirectory()
            base = root.appendingPathComponent("base", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            source = root.appendingPathComponent("picked.mov")
            try Data("video-bytes".utf8).write(to: source)
            scope = RecordingScope(grants: grants)
            importer = VideoImporter(baseDirectory: base, scope: scope)
        }

        func entries() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: workspace.path)) ?? []
        }
        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func copyLandsInUUIDDirectoryInsideWorkspace() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let copy = try await rig.importer.importVideo(from: rig.source)
        #expect(copy.lastPathComponent == "picked.mov")
        #expect(try Data(contentsOf: copy) == Data("video-bytes".utf8))
        let dir = copy.deletingLastPathComponent()
        #expect(UUID(uuidString: dir.lastPathComponent) != nil)
        #expect(dir.deletingLastPathComponent().standardizedFileURL == rig.workspace.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: rig.source.path), "source must be left untouched")
    }

    @Test func eachImportGetsItsOwnDirectory() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let a = try await rig.importer.importVideo(from: rig.source)
        let b = try await rig.importer.importVideo(from: rig.source)
        #expect(a.deletingLastPathComponent() != b.deletingLastPathComponent())
        #expect(rig.entries().count == 2)
    }

    @Test func importDirectoryIsExcludedFromBackup() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let copy = try await rig.importer.importVideo(from: rig.source)
        let values = try copy.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func scopeStartAndStopAreBalancedOnSuccess() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        _ = try await rig.importer.importVideo(from: rig.source)
        #expect(rig.scope.starts == [rig.source])
        #expect(rig.scope.stops == [rig.source])
    }

    @Test func scopeIsStoppedEvenWhenTheCopyFails() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let missing = rig.root.appendingPathComponent("nope.mov")
        await #expect(throws: VideoImportError.copyFailed) { try await rig.importer.importVideo(from: missing) }
        #expect(rig.scope.starts == [missing])
        #expect(rig.scope.stops == [missing])
    }

    @Test func scopeIsNotStoppedWhenAccessWasNotGranted() async throws {
        let rig = try Rig(grants: false); defer { rig.cleanUp() }
        let copy = try await rig.importer.importVideo(from: rig.source)  // local files still copy
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(rig.scope.starts.count == 1)
        #expect(rig.scope.stops.isEmpty)
    }

    @Test func missingSourceIsCopyFailedAndLeavesNoDirectoryBehind() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await #expect(throws: VideoImportError.copyFailed) {
            try await rig.importer.importVideo(from: rig.root.appendingPathComponent("nope.mov"))
        }
        #expect(rig.entries().isEmpty)
    }

    @Test func unwritableWorkspaceIsCopyFailed() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try Data().write(to: rig.workspace)  // a FILE where the workspace directory must be
        await #expect(throws: VideoImportError.copyFailed) { try await rig.importer.importVideo(from: rig.source) }
        #expect(rig.scope.starts.count == rig.scope.stops.count)
    }

    @Test func alreadyCancelledTaskThrowsCancellationAndLeavesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let importer = rig.importer
        let source = rig.source
        let task = Task { () -> URL in
            while !Task.isCancelled { await Task.yield() }
            return try await importer.importVideo(from: source)
        }
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(rig.entries().isEmpty)
        #expect(rig.scope.starts.count == rig.scope.stops.count)
    }

    @Test func discardRemovesTheClipAndItsDirectory() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let copy = try await rig.importer.importVideo(from: rig.source)
        rig.importer.discard(copy)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(rig.entries().isEmpty)
    }

    @Test func discardOfMissingClipIsSilent() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        rig.importer.discard(rig.workspace.appendingPathComponent("\(UUID())/gone.mov"))
    }

    @Test func discardRefusesFilesOutsideTheWorkspace() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        rig.importer.discard(rig.source)
        #expect(FileManager.default.fileExists(atPath: rig.source.path))
    }

    // MARK: discard / sweep safety (nothing outside <base>/SquatDepthImports/<uuid>/ may ever be deleted)

    /// Makes `dir/<name>` containing a `keep.bin` file; returns the directory.
    @discardableResult
    func makeDir(_ dir: URL, withFile name: String = "keep.bin") throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: dir.appendingPathComponent(name))
        return dir
    }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func discardPositiveCaseRemovesRealUUIDDirectoryWithClip() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let dir = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString), withFile: "clip.mov")
        let other = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString), withFile: "clip.mov")
        rig.importer.discard(dir.appendingPathComponent("clip.mov"))
        #expect(!exists(dir))
        #expect(exists(other.appendingPathComponent("clip.mov")), "other imports must survive")
        #expect(exists(rig.workspace))
    }

    @Test func discardOfAlreadyMissingClipIsSilentAndTouchesNothing() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let bystander = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString))
        rig.importer.discard(rig.workspace.appendingPathComponent("\(UUID())/clip.mov"))
        #expect(exists(bystander.appendingPathComponent("keep.bin")))
    }

    @Test func discardOfPathEndingInDotDotNeverDeletesTheWorkspaceOrAnythingOutside() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let uuidDir = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString))
        let outside = try makeDir(rig.base.appendingPathComponent("Other"))
        rig.importer.discard(uuidDir.appendingPathComponent(".."))
        rig.importer.discard(uuidDir.appendingPathComponent("../.."))
        #expect(exists(rig.workspace))
        #expect(exists(rig.base))
        #expect(exists(rig.source))
        #expect(exists(outside.appendingPathComponent("keep.bin")))
    }

    @Test func discardInUUIDDirectoryUnderSiblingFolderOfWorkspaceIsRefused() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.workspace, withIntermediateDirectories: true)
        let uuidDir = try makeDir(rig.base.appendingPathComponent("Other/\(UUID().uuidString)"), withFile: "f")
        // Spelled as <workspace>/../Other/<uuid>/f
        let sneaky = rig.workspace.appendingPathComponent("../Other/\(uuidDir.lastPathComponent)/f")
        rig.importer.discard(sneaky)
        rig.importer.discard(uuidDir.appendingPathComponent("f"))
        #expect(exists(uuidDir.appendingPathComponent("f")))
    }

    @Test func discardRefusesNonUUIDDirectoryDirectlyUnderWorkspace() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let dir = try makeDir(rig.workspace.appendingPathComponent("not-a-uuid"), withFile: "clip.mov")
        rig.importer.discard(dir.appendingPathComponent("clip.mov"))
        #expect(exists(dir.appendingPathComponent("clip.mov")))
    }

    @Test func discardOfUUIDSymlinkRemovesOnlyTheLinkNeverTheTarget() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.workspace, withIntermediateDirectories: true)
        let target = try makeDir(rig.root.appendingPathComponent("TargetOutside"), withFile: "clip.mov")
        let link = rig.workspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        rig.importer.discard(link.appendingPathComponent("clip.mov"))
        #expect(exists(target), "symlink target directory must survive")
        #expect(exists(target.appendingPathComponent("clip.mov")), "symlink target contents must survive")
    }

    @Test func discardRefusesTheWorkspaceRootItself() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let uuidDir = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString))
        rig.importer.discard(rig.workspace)
        rig.importer.discard(rig.workspace.appendingPathComponent("x").deletingLastPathComponent())
        #expect(exists(rig.workspace))
        #expect(exists(uuidDir.appendingPathComponent("keep.bin")))
        #expect(exists(rig.base))
    }

    @Test func discardWithDotDotComponentsResolvingIntoWorkspaceNeverDeletesOutside() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let uuidDir = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString), withFile: "clip.mov")
        let outside = try makeDir(rig.base.appendingPathComponent("Other"))
        // Resolves to the real clip via a detour through a sibling folder.
        let detour = rig.base.appendingPathComponent(
            "Other/../SquatDepthImports/\(uuidDir.lastPathComponent)/clip.mov")
        rig.importer.discard(detour)
        #expect(exists(outside.appendingPathComponent("keep.bin")))
        #expect(exists(rig.workspace))
        #expect(exists(rig.base))
        #expect(exists(rig.source))
    }

    @Test func discardRefusesFilePathDirectlyUnderWorkspaceRoot() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.workspace, withIntermediateDirectories: true)
        let file = rig.workspace.appendingPathComponent("stray.mov")
        try Data("x".utf8).write(to: file)
        let uuidDir = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString))
        rig.importer.discard(file)
        #expect(exists(file))
        #expect(exists(uuidDir.appendingPathComponent("keep.bin")))
        #expect(exists(rig.workspace))
    }

    @Test func sweepDoesNotFollowSymlinkOutOfWorkspace() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.workspace, withIntermediateDirectories: true)
        let target = try makeDir(rig.root.appendingPathComponent("TargetOutside"))
        let link = rig.workspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let nonUUIDLink = rig.workspace.appendingPathComponent("named-link")
        try FileManager.default.createSymbolicLink(at: nonUUIDLink, withDestinationURL: target)
        rig.importer.sweepStaleImports()
        #expect(exists(target.appendingPathComponent("keep.bin")), "sweep must not follow symlinks out")
    }

    @Test func sweepLeavesSiblingsOfTheWorkspaceAlone() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        _ = try makeDir(rig.workspace.appendingPathComponent(UUID().uuidString))
        let sibling = try makeDir(rig.base.appendingPathComponent("Other/\(UUID().uuidString)"))
        let siblingDir = try makeDir(rig.base.appendingPathComponent("NotWorkspace"))
        rig.importer.sweepStaleImports()
        #expect(rig.entries().isEmpty)
        #expect(exists(sibling.appendingPathComponent("keep.bin")))
        #expect(exists(siblingDir.appendingPathComponent("keep.bin")))
        #expect(exists(rig.workspace), "the workspace folder itself is kept")
    }

    @Test func launchSweepRemovesStaleDirectoriesOnly() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        _ = try await rig.importer.importVideo(from: rig.source)
        _ = try await rig.importer.importVideo(from: rig.source)
        let sibling = rig.base.appendingPathComponent("keep.txt")
        try Data("x".utf8).write(to: sibling)
        #expect(rig.entries().count == 2)
        rig.importer.sweepStaleImports()
        #expect(rig.entries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: sibling.path))
        #expect(FileManager.default.fileExists(atPath: rig.source.path))
    }

    @Test func sweepWithNoWorkspaceIsSilent() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        rig.importer.sweepStaleImports()
    }
}

@Suite("VideoImporter free space (T1.1)", .timeLimit(.minutes(1)))
struct VideoImporterSpaceTests {
    private func rig(
        free: Int64, copy: (@Sendable (URL, URL) throws -> Void)? = nil
    ) throws -> (root: URL, source: URL, workspace: URL, importer: VideoImporter, size: Int64) {
        let root = try Fixtures.tempDirectory()
        let base = root.appendingPathComponent("base", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("picked.mov")
        let bytes = Data(repeating: 7, count: 1000)
        try bytes.write(to: source)
        let importer: VideoImporter
        if let copy {
            importer = VideoImporter(baseDirectory: base, scope: RecordingScope(grants: true),
                                     storage: FakeStorage(freeBytes: free), copyItem: copy)
        } else {
            importer = VideoImporter(baseDirectory: base, scope: RecordingScope(grants: true),
                                     storage: FakeStorage(freeBytes: free))
        }
        return (root, source, base.appendingPathComponent("SquatDepthImports"), importer, Int64(bytes.count))
    }

    private func entries(_ workspace: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: workspace.path)) ?? []
    }

    @Test func belowSizeThrowsInsufficientSpaceAndLeavesNoDirectory() async throws {
        let r = try rig(free: 999); defer { try? FileManager.default.removeItem(at: r.root) }
        await #expect(throws: VideoImportError.insufficientSpace) {
            _ = try await r.importer.importVideo(from: r.source)
        }
        #expect(entries(r.workspace).isEmpty)
    }

    @Test func exactBoundaryPasses() async throws {
        let r = try rig(free: 1000); defer { try? FileManager.default.removeItem(at: r.root) }
        let copy = try await r.importer.importVideo(from: r.source)
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func plentyOfSpacePasses() async throws {
        let r = try rig(free: 50_000_000_000); defer { try? FileManager.default.removeItem(at: r.root) }
        _ = try await r.importer.importVideo(from: r.source)
        #expect(entries(r.workspace).count == 1)
    }

    @Test func writeOutOfSpaceMapsToInsufficientSpaceAndLeavesNoDirectory() async throws {
        let r = try rig(free: 50_000_000_000) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        defer { try? FileManager.default.removeItem(at: r.root) }
        await #expect(throws: VideoImportError.insufficientSpace) {
            _ = try await r.importer.importVideo(from: r.source)
        }
        #expect(entries(r.workspace).isEmpty)
    }

    @Test func otherIOErrorsStillMapToCopyFailed() async throws {
        let r = try rig(free: 50_000_000_000) { _, _ in throw CocoaError(.fileWriteNoPermission) }
        defer { try? FileManager.default.removeItem(at: r.root) }
        await #expect(throws: VideoImportError.copyFailed) {
            _ = try await r.importer.importVideo(from: r.source)
        }
        #expect(entries(r.workspace).isEmpty)
    }
}
