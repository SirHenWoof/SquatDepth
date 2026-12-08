import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import SquatUI

// T2: LiveTrimmedVideoExporter / TrimmedVideoValidator on tiny clips (CI-safe), plus the IMG_7327 spike
// (local only, gated on the clip existing).

/// Expects `body` to throw a genuine failure: not "no error", and not the stub's `.notImplemented`.
private func expectRealFailure(
    sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void
) async {
    do {
        try await body()
        Issue.record("expected an error, none was thrown", sourceLocation: sourceLocation)
    } catch let error as TrimmedVideoError where error == .notImplemented {
        Issue.record("only the stub's .notImplemented was thrown", sourceLocation: sourceLocation)
    } catch {}
}

@Suite("TrimmedVideoExporter", .serialized, .timeLimit(.minutes(2)))
struct TrimmedVideoExporterTests {
    typealias S = TrimTestSupport
    static let segments: [Range<TimeInterval>] = [0.1..<0.3, 0.5..<0.8]  // 0.5 s, 5 frames at 10 fps

    // MARK: Export

    @Test func exportWritesAMovieWhoseDurationIsTheSumOfTheSegments() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        #expect(FileManager.default.fileExists(atPath: out.path))
        let duration = try await AVURLAsset(url: out).load(.duration).seconds
        #expect(abs(duration - 0.5) <= 0.2, "within 2 frame intervals; got \(duration)")
    }

    @Test func exportedFramesAreTheSourceFramesIncludingRightAfterTheJoin() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        let asset = AVURLAsset(url: out)
        for (d, expected) in [(0.05, 1), (0.15, 2), (0.25, 5), (0.35, 6), (0.45, 7)] {
            let got = await S.paletteFrame(of: asset, at: d)
            #expect(got == expected, "display \(d): expected frame \(expected), got \(String(describing: got))")
        }
    }

    @Test func exportPreservesTheTransformOfARotatedSource() async throws {
        let source = try await S.paletteClip(rotationDegrees: 90)
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        let expected = try #require(try await S.transform(of: AVURLAsset(url: source)))
        let got = try #require(try await S.transform(of: AVURLAsset(url: out)))
        #expect(expected != .identity)
        #expect(got == expected)
    }

    // MARK: Export failures (each throws and leaves nothing at the destination)

    @Test func aMissingSourceThrows() async throws {
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        await expectRealFailure {
            try await LiveTrimmedVideoExporter().export(source: ColorClipWriter.missingURL(), segments: Self.segments, to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func aCorruptSourceThrows() async throws {
        let source = try ColorClipWriter.corrupt()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        await expectRealFailure {
            try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func anUnwritableDestinationThrows() async throws {
        let source = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/sub/out.mov")
        await expectRealFailure {
            try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// Engineer's call documented in the stub: no segments is a programmer error (the caller clones the
    /// working copy when nothing is trimmed), so it throws `.noSegments`.
    @Test func noSegmentsThrows() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        await #expect(throws: TrimmedVideoError.noSegments) {
            try await LiveTrimmedVideoExporter().export(source: source, segments: [], to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// (Review fix) An existing destination throws `.exportFailed` and its bytes are left untouched.
    @Test func anExistingDestinationThrowsAndIsLeftUntouched() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        let original = Data("not a movie, keep me".utf8)
        try original.write(to: out)
        await #expect(throws: TrimmedVideoError.exportFailed) {
            try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        }
        #expect(try Data(contentsOf: out) == original)
    }

    /// (Review fix) Segments that all clamp to nothing throw `.noSegments` and nothing is written.
    @Test func segmentsThatAllClampToNothingThrowNoSegments() async throws {
        let source = try await S.paletteClip()  // 0.8 s
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        let validated = Flag()
        let exporter = LiveTrimmedVideoExporter { _, _, _ in validated.set() }
        await #expect(throws: TrimmedVideoError.noSegments) {
            try await exporter.export(source: source, segments: [5.0..<6.0, 9.0..<10.0], to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(!validated.isSet, "no export ran")
    }

    /// (Review fix) A validation failure after a successful export removes the output; the validator's error
    /// is rethrown.
    @Test func aValidationFailureAfterExportRemovesTheOutput() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        let sawFile = Flag()
        let exporter = LiveTrimmedVideoExporter { output, _, _ in
            if FileManager.default.fileExists(atPath: output.path) { sawFile.set() }
            throw TrimmedVideoError.durationMismatch
        }
        await #expect(throws: TrimmedVideoError.durationMismatch) {
            try await exporter.export(source: source, segments: Self.segments, to: out)
        }
        #expect(sawFile.isSet, "setup: the export wrote the file before validation")
        #expect(!FileManager.default.fileExists(atPath: out.path), "a failed validation must remove the output")
    }

    /// (Review fix) Cancelling the exporting task throws `CancellationError` and leaves nothing at the
    /// destination. The validator seam parks the export after the file is written, so the cancel always lands
    /// mid-export (deterministic), at the point where a partial file exists.
    @Test func cancellingTheExportThrowsCancellationAndLeavesNothing() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        let parked = OneShot()
        let exporter = LiveTrimmedVideoExporter { _, _, _ in
            parked.fire(true)
            try await Task.sleep(for: .seconds(60))  // throws CancellationError when the task is cancelled
        }
        let task = Task { try await exporter.export(source: source, segments: Self.segments, to: out) }
        try #require(await awaitShot(parked, "the export reaching validation", timeout: .seconds(10)))
        #expect(FileManager.default.fileExists(atPath: out.path), "setup: the file exists before the cancel")
        task.cancel()
        let result = await task.result
        switch result {
        case .success: Issue.record("a cancelled export must throw")
        case .failure(let error): #expect(error is CancellationError, "got \(error)")
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// (Review fix) A task cancelled before the export starts throws `CancellationError`, writes nothing.
    @Test func anAlreadyCancelledExportThrowsCancellationAndWritesNothing() async throws {
        let source = try await S.paletteClip()
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        let start = OneShot()
        let task = Task {
            _ = await start.wait()
            try await LiveTrimmedVideoExporter().export(source: source, segments: Self.segments, to: out)
        }
        task.cancel()
        start.fire(true)
        let result = await task.result
        switch result {
        case .success: Issue.record("a cancelled export must throw")
        case .failure(let error): #expect(error is CancellationError, "got \(error)")
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Validation

    @Test func aMatchingOutputValidates() async throws {
        let source = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: source) }
        // The source itself, as the "output" of one segment covering the whole 0.8 s clip.
        try await TrimmedVideoValidator.validate(output: source, source: source, segments: [0..<0.8])
    }

    @Test func aDurationWithinTwoFrameIntervalsValidates() async throws {
        let source = try await S.paletteClip()  // 0.8 s at 10 fps
        defer { try? FileManager.default.removeItem(at: source) }
        // Requested 0.95 s, output 0.8 s: 1.5 frame intervals short (inside the 2-interval limit).
        try await TrimmedVideoValidator.validate(output: source, source: source, segments: [0..<0.95])
    }

    @Test func aShortOutputFailsValidation() async throws {
        let source = try await S.paletteClip()
        let short = try await ColorClipWriter.solid(colors: Array(S.palette.prefix(3)), fps: 10)  // 0.3 s
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: short) }
        await #expect(throws: TrimmedVideoError.durationMismatch) {
            try await TrimmedVideoValidator.validate(output: short, source: source, segments: [0..<0.8])
        }
    }

    @Test func aTooLongOutputFailsValidation() async throws {
        let source = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: source) }
        await #expect(throws: TrimmedVideoError.durationMismatch) {  // 0.8 s output for 0.3 s requested
            try await TrimmedVideoValidator.validate(output: source, source: source, segments: [0..<0.3])
        }
    }

    @Test func aTransformMismatchFailsValidation() async throws {
        let source = try await S.paletteClip()
        let rotated = try await S.paletteClip(rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: rotated) }
        await #expect(throws: TrimmedVideoError.transformMismatch) {
            try await TrimmedVideoValidator.validate(output: rotated, source: source, segments: [0..<0.8])
        }
    }

    @Test func anUnreadableOutputFailsValidation() async throws {
        let source = try await S.paletteClip()
        let corrupt = try ColorClipWriter.corrupt()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: corrupt) }
        await expectRealFailure {
            try await TrimmedVideoValidator.validate(output: corrupt, source: source, segments: [0..<0.8])
        }
    }

    // MARK: Spike: IMG_7327 (local only)

    static let spikeURL: URL? = {
        let env = ProcessInfo.processInfo.environment["SQUAT_IMG7327"]
        // $SQUAT_IMG7327 (use this from a git worktree, which has no videos), this checkout's Fixtures/videos
        // (from #filePath), then ~/Downloads.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dirs = [repo.appendingPathComponent("Fixtures/videos").path,
                    NSString(string: "~/Downloads").expandingTildeInPath]
        let files = dirs.flatMap { ["\($0)/IMG_7327.MOV", "\($0)/IMG_7327.mov"] }
        let candidates = [env].compactMap { $0 } + files
        return candidates.map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    /// Passthrough export of the IMG_7327 squat window plus a second window; checks the passthrough result is
    /// frame-accurate at both ends of each segment (the plan's biggest risk, D4: if this fails, STOP).
    ///
    /// Threshold: a passthrough export copies the compressed samples, so a decoded output frame must equal the
    /// decoded source frame up to decoder determinism, i.e. a mean absolute difference near 0 on the 0-255
    /// scale (measured: exactly 0.0). The assertion is `< 0.5`, AND the matching source frame must be at least
    /// as close as the frames either side of it (no one-frame offset), AND at least one neighbour must differ
    /// from the matching source frame by more than 1.0, so that comparison cannot pass vacuously on a still
    /// scene.
    ///
    /// Boundaries (review fix): the first draft's 20-25 s and 98.03 s edges are a near-still scene (adjacent
    /// 320 px frames differ by 0.36-0.72), so they could not show an off-by-one. Chosen instead, scanned for
    /// motion on this clip: [3.5, 9.0) (neighbours ~5 and ~3 apart; 3.5 s is not a sync sample, the previous
    /// one is 2.805 s) and [79.69, 95.5) (the real squat window's start, 12 frames after the 79.49 s sync,
    /// neighbours ~1.2-1.3 apart; end moved from 98.03 s to 95.5 s, neighbours ~1.9 apart).
    @Test(.enabled(if: spikeURL != nil, "IMG_7327 not found (set SQUAT_IMG7327 or put it in ~/Downloads)"),
          .timeLimit(.minutes(10)))
    func img7327SpikeIsFrameAccurateAtEverySegmentBoundary() async throws {
        let source = try #require(Self.spikeURL)
        let segments: [Range<TimeInterval>] = [3.5..<9.0, 79.69..<95.5]
        let total = S.sum(segments)
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.mov")
        try await LiveTrimmedVideoExporter().export(source: source, segments: segments, to: out)

        let sourceAsset = AVURLAsset(url: source), outAsset = AVURLAsset(url: out)
        let duration = try await outAsset.load(.duration).seconds
        let track = try #require(try await sourceAsset.loadTracks(withMediaType: .video).first)
        let frameDuration = try await track.load(.minFrameDuration).seconds
        let step = frameDuration > 0 ? frameDuration : 1.0 / 30
        #expect(abs(duration - total) <= 2 * step, "output \(duration) s vs sum \(total) s")

        // Transform preserved.
        let wantTransform = try #require(try await S.transform(of: sourceAsset))
        let gotTransform = try #require(try await S.transform(of: outAsset))
        #expect(gotTransform == wantTransform, "source \(wantTransform), output \(gotTransform)")

        // First and last frame of each segment. Sample half a frame inside each end so the frame is
        // unambiguous in both files.
        var displayStart = 0.0
        for segment in segments {
            let length = segment.upperBound - segment.lowerBound
            let pairs: [(label: String, src: Double, dst: Double)] = [
                ("first", segment.lowerBound + step / 2, displayStart + step / 2),
                ("last", segment.upperBound - step / 2, displayStart + length - step / 2),
            ]
            for p in pairs {
                let dst = try #require(await Self.pixels(of: outAsset, at: p.dst), "output frame \(p.label) of \(segment)")
                let match = try #require(await Self.pixels(of: sourceAsset, at: p.src), "source frame \(p.label) of \(segment)")
                let before = try #require(await Self.pixels(of: sourceAsset, at: p.src - step))
                let after = try #require(await Self.pixels(of: sourceAsset, at: p.src + step))
                let d = Self.meanAbsoluteDifference(dst, match)
                #expect(d < 0.5, "\(p.label) frame of \(segment): mean abs diff \(d)")
                let motion = max(Self.meanAbsoluteDifference(match, before), Self.meanAbsoluteDifference(match, after))
                #expect(motion > 1.0, "\(p.label) frame of \(segment): neighbours only \(motion) apart, the off-by-one check would be vacuous")
                #expect(d <= Self.meanAbsoluteDifference(dst, before) && d <= Self.meanAbsoluteDifference(dst, after),
                        "\(p.label) frame of \(segment): a neighbouring source frame matches better (off by one frame)")
            }
            displayStart += length
        }
    }

    /// 64x64-ish grey-free RGB bytes of the frame at `seconds` (scaled by the generator, same for both files).
    private static func pixels(of asset: AVAsset, at seconds: Double) async -> [UInt8]? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 320, height: 320)
        guard let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image,
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? bytes : nil
    }

    private static func meanAbsoluteDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var total = 0
        for i in a.indices where i % 4 != 3 { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count / 4 * 3)
    }
}
