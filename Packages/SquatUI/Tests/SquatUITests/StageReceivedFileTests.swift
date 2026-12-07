import Foundation
import Testing
@testable import SquatUI

@Suite("stageReceivedFile", .timeLimit(.minutes(1)))
struct StageReceivedFileTests {
    struct Rig {
        let root: URL
        let base: URL
        let received: URL
        let store: VideoImporter
        var workspace: URL { base.appendingPathComponent("SquatDepthImports", isDirectory: true) }

        init(bytes: Int = 11) throws {
            root = try Fixtures.tempDirectory()
            base = root.appendingPathComponent("base", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            received = root.appendingPathComponent("received.mov")
            try Data(repeating: 7, count: bytes).write(to: received)
            store = VideoImporter(baseDirectory: base, scope: RecordingScope(grants: false))
        }
        func entries() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: workspace.path)) ?? []
        }
        var receivedExists: Bool { FileManager.default.fileExists(atPath: received.path) }
        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func movesIntoUUIDDirectoryOfWorkspace() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let staged = try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage())
        #expect(staged.lastPathComponent == "received.mov")
        #expect(try Data(contentsOf: staged) == Data(repeating: 7, count: 11))
        let dir = staged.deletingLastPathComponent()
        #expect(UUID(uuidString: dir.lastPathComponent) != nil)
        #expect(dir.deletingLastPathComponent().standardizedFileURL == rig.workspace.standardizedFileURL)
        #expect(!rig.receivedExists, "moved, not copied")
    }

    @Test func fallsBackToCopyWhenMoveThrows() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let staged = try await stageReceivedFile(
            rig.received, store: rig.store, storage: FakeStorage(),
            moveItem: { _, _ in throw CocoaError(.fileWriteUnknown) })
        #expect(try Data(contentsOf: staged) == Data(repeating: 7, count: 11))
        #expect(rig.receivedExists, "copy leaves the original for the system to delete")
        #expect(rig.entries().count == 1)
    }

    @Test func notEnoughSpaceThrowsInsufficientAndTouchesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await #expect(throws: VideoImportError.insufficientSpace) {
            try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage(freeBytes: 10))
        }
        #expect(rig.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.workspace.path), "no workspace or uuid dir created")
        #expect(rig.receivedExists)
    }

    @Test func freeSpaceEqualToSizePasses() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let staged = try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage(freeBytes: 11))
        #expect(FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func spaceCheckUsesReceivedSizeNotAConstant() async throws {
        let rig = try Rig(bytes: 5000); defer { rig.cleanUp() }
        await #expect(throws: VideoImportError.insufficientSpace) {
            try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage(freeBytes: 4999))
        }
        #expect(rig.entries().isEmpty)
    }

    @Test func outOfSpaceDuringMoveAndCopyMapsToInsufficientAndCleansUp() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let failing = VideoImporter(
            baseDirectory: rig.base, scope: RecordingScope(grants: false), storage: FakeStorage(),
            copyItem: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        await #expect(throws: VideoImportError.insufficientSpace) {
            try await stageReceivedFile(
                rig.received, store: failing, storage: FakeStorage(),
                moveItem: { _, _ in throw CocoaError(.fileWriteUnknown) })
        }
        #expect(rig.entries().isEmpty)
        #expect(rig.receivedExists)
    }

    @Test func otherCopyFailureMapsToCopyFailedAndCleansUp() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let failing = VideoImporter(
            baseDirectory: rig.base, scope: RecordingScope(grants: false), storage: FakeStorage(),
            copyItem: { _, _ in throw CocoaError(.fileWriteNoPermission) })
        await #expect(throws: VideoImportError.copyFailed) {
            try await stageReceivedFile(
                rig.received, store: failing, storage: FakeStorage(),
                moveItem: { _, _ in throw CocoaError(.fileWriteUnknown) })
        }
        #expect(rig.entries().isEmpty)
    }

    @Test func missingReceivedFileThrowsCopyFailedAndLeavesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        try FileManager.default.removeItem(at: rig.received)
        await #expect(throws: VideoImportError.copyFailed) {
            try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage())
        }
        #expect(rig.entries().isEmpty)
    }

    @Test func cancelledBeforeStartThrowsCancellationAndLeavesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await stageReceivedFile(rig.received, store: rig.store, storage: FakeStorage())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(rig.entries().isEmpty)
        #expect(rig.receivedExists, "a cancelled stage must not consume the received file")
    }

    @Test func cancellationDuringMoveRemovesTheStagedFile() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let task = Task {
            try await stageReceivedFile(
                rig.received, store: rig.store, storage: FakeStorage(),
                moveItem: { from, to in
                    try FileManager.default.moveItem(at: from, to: to)
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(rig.entries().isEmpty)
    }

    @Test func cancellationAfterSuccessfulMoveConsumesReceivedAndLeavesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let task = Task {
            try await stageReceivedFile(
                rig.received, store: rig.store, storage: FakeStorage(),
                moveItem: { from, to in
                    try FileManager.default.moveItem(at: from, to: to)
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!rig.receivedExists, "the move consumed the received file")
        #expect(rig.entries().isEmpty)
    }

    // After a successful move the only remaining throwing step is the cancellation check, so a non-cancellation
    // failure after a clean move is unreachable. The nearest reachable case: the move consumes the file and then
    // reports an error, so the copy fallback finds nothing to copy.
    @Test func moveThatConsumesFileThenThrowsMapsToCopyFailedAndLeavesNothing() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await #expect(throws: VideoImportError.copyFailed) {
            try await stageReceivedFile(
                rig.received, store: rig.store, storage: FakeStorage(),
                moveItem: { from, to in
                    try FileManager.default.moveItem(at: from, to: to)
                    throw CocoaError(.fileWriteUnknown)
                })
        }
        #expect(!rig.receivedExists)
        #expect(rig.entries().isEmpty)
    }

    @Test func partialDestinationFromFailedMoveIsClearedBeforeCopy() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let staged = try await stageReceivedFile(
            rig.received, store: rig.store, storage: FakeStorage(),
            moveItem: { _, to in
                try Data(repeating: 1, count: 3).write(to: to)
                throw CocoaError(.fileWriteUnknown)
            })
        #expect(try Data(contentsOf: staged) == Data(repeating: 7, count: 11), "copy replaced the partial file")
        #expect(rig.entries().count == 1)
        #expect(rig.receivedExists)
    }
}

@Suite("importFailure(for:)")
struct ImportFailureTests {
    private func wrapped(_ error: Error, levels: Int = 1) -> Error {
        var current = error
        for _ in 0..<levels {
            current = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: current])
        }
        return current
    }

    @Test func insufficientSpaceMapsToNotEnoughSpace() {
        #expect(importFailure(for: VideoImportError.insufficientSpace) == .notEnoughSpace)
    }

    @Test func copyFailedMapsToCouldNotImport() {
        #expect(importFailure(for: VideoImportError.copyFailed) == .couldNotImport)
    }

    @Test func cancellationIsNil() {
        #expect(importFailure(for: CancellationError()) == nil)
    }

    @Test func userCancelledIsNil() {
        #expect(importFailure(for: CocoaError(.userCancelled)) == nil)
    }

    @Test func wrappedInsufficientSpaceMapsToNotEnoughSpace() {
        #expect(importFailure(for: wrapped(VideoImportError.insufficientSpace)) == .notEnoughSpace)
    }

    @Test func wrappedOutOfSpaceMapsToNotEnoughSpace() {
        #expect(importFailure(for: wrapped(CocoaError(.fileWriteOutOfSpace))) == .notEnoughSpace)
        #expect(importFailure(for: CocoaError(.fileWriteOutOfSpace)) == .notEnoughSpace)
    }

    @Test func wrappedCancellationIsNil() {
        #expect(importFailure(for: wrapped(CancellationError())) == nil)
    }

    @Test func unknownErrorMapsToCouldNotImport() {
        #expect(importFailure(for: NSError(domain: "Other", code: 42)) == .couldNotImport)
        #expect(importFailure(for: wrapped(NSError(domain: "Other", code: 42), levels: 3)) == .couldNotImport)
    }

    @Test func deepChainStopsAtDepthEight() {
        // A long chain terminates with the fallback; a specific failure nested past the bound is not reached.
        #expect(importFailure(for: wrapped(NSError(domain: "Other", code: 1), levels: 100)) == .couldNotImport)
        #expect(importFailure(for: wrapped(VideoImportError.insufficientSpace, levels: 7)) == .notEnoughSpace)
        #expect(importFailure(for: wrapped(VideoImportError.copyFailed, levels: 8)) == .couldNotImport)
        #expect(importFailure(for: wrapped(CancellationError(), levels: 8)) == .couldNotImport)
    }
}
