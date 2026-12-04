import CryptoKit
import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

// Regression tests for FixtureHarness review findings.

private func makeTempDir() throws -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-reg-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

private func emptyResult() -> AnalysisResult {
    AnalysisResult(reps: [], warnings: [], sideUsed: .left)
}

private func emptyLabel(video: String) -> FixtureLabel {
    FixtureLabel(video: video, notes: "", cameraAngle: .side, expectedWarnings: [], reps: [])
}

@Suite("Fixture manifest regressions", .avExclusive)
struct FixtureManifestRegressionTests {
    /// 5 MiB + 3 bytes: spans several 1 MiB chunks with a ragged tail. Digest computed independently over Data.
    @Test func sha256OfMultiChunkFileMatchesIndependentDigest() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("multi.mov")
        let bytes = Data((0..<(5 * 1024 * 1024 + 3)).map { UInt8(truncatingIfNeeded: ($0 >> 3) ^ ($0 &* 131)) })
        try bytes.write(to: f)
        #expect(try FixtureManifest.sha256Hex(ofFileAt: f) == hex(bytes))
    }

    // Bug: attributesOfItem does not follow symlinks, so size was the link's length.
    @Test func symlinkedClipVerifiesAgainstResolvedFileSizeAndHash() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real-storage.bin")
        let bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try bytes.write(to: real)
        let videos = dir.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
        let link = videos.appendingPathComponent("clip.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let manifest = FixtureManifest(videos: [.init(name: "clip.mov", size: bytes.count, sha256: hex(bytes))])
        #expect(try manifest.verify(videoAt: link).isEmpty)
    }

    @Test func harnessRunUsesResolvedSizeForSymlinkedClip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real-storage.bin")
        let bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try bytes.write(to: real)
        let videos = dir.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: videos.appendingPathComponent("clip.mov"), withDestinationURL: real)
        let manifest = FixtureManifest(videos: [.init(name: "clip.mov", size: bytes.count, sha256: hex(bytes))])

        let outcome = await FixtureHarness.run(
            label: emptyLabel(video: "clip.mov"), videosDirectory: videos, manifest: manifest
        ) { _ in emptyResult() }
        #expect(outcome == .passed(softMisses: []))
    }

    // Bug: label.video with path components was resolved outside videos/. Chosen failure:
    // `.failed` (any issue) whose description mentions the video name; analysis must not run.
    @Test(arguments: ["../x.mov", "sub/x.mov", "ABSOLUTE"])
    func labelVideoWithPathComponentsIsRejected(video: String) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let videos = dir.appendingPathComponent("videos")
        let sub = videos.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let bytes = Data("abc".utf8)
        // Valid, manifest-matching file at every place the name could resolve to.
        try bytes.write(to: dir.appendingPathComponent("x.mov"))
        try bytes.write(to: sub.appendingPathComponent("x.mov"))
        let absolute = dir.appendingPathComponent("x.mov").path
        let name = video == "ABSOLUTE" ? absolute : video
        let manifest = FixtureManifest(videos: [.init(name: "x.mov", size: 3, sha256: hex(bytes))])

        let calls = Calls()
        let outcome = await FixtureHarness.run(
            label: emptyLabel(video: name), videosDirectory: videos, manifest: manifest
        ) { _ in
            calls.hit()
            return emptyResult()
        }
        guard case .failed(let issues) = outcome else {
            Issue.record("expected .failed for video '\(name)', got \(outcome)")
            return
        }
        #expect(issues.contains { String(describing: $0).contains(name) },
                "failure should mention '\(name)', got \(issues)")
        #expect(calls.count == 0)
    }
}
