import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// iPhone HDR (HEVC 10-bit, BT.2020 / HLG) clips must be delivered as correct SDR BGRA frames.
/// FAILING FIRST: FrameConverter renders with `colorSpace: nil` (and passes the reader buffer through
/// untouched for identity/no-downscale), so HLG code values are read as SDR.
///
/// Method: the expected pixels come from the system's own decode (AVAssetImageGenerator, which tone-maps
/// HLG to SDR), drawn into an sRGB bitmap. The delivered frame must match within `hdrTolerance` per channel.
/// Measured on the pre-fix code the max channel difference is far above that (see the per-test log lines
/// "HDR max diff"), while a correct sRGB render is expected to land within a few codes.
@Suite("HDR frame conversion", .avExclusive, .serialized, .timeLimit(.minutes(3)))
struct HDRFrameConversionTests {
    /// Max per-channel (0...255) difference allowed between delivered and reference patches. Wide enough for
    /// tone-mapping / codec / chroma-subsampling differences, far below the raw-HLG-as-SDR error.
    static let hdrTolerance = 24

    // MARK: helpers

    struct RGB: Sendable, CustomStringConvertible {
        var r: Int, g: Int, b: Int
        var description: String { "(\(r),\(g),\(b))" }
        func maxDiff(_ o: RGB) -> Int { max(abs(r - o.r), abs(g - o.g), abs(b - o.b)) }
    }

    /// Centers of the four display quadrants as fractions of the frame.
    static let centers: [(Double, Double)] = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]

    static func samplePatches(_ buffer: CVPixelBuffer) -> [RGB] {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        return centers.map { c in
            let px = TestVideoWriter.pixel(buffer, x: Int(Double(w) * c.0), y: Int(Double(h) * c.1))
            return RGB(r: Int((px >> 16) & 0xFF), g: Int((px >> 8) & 0xFF), b: Int(px & 0xFF))
        }
    }

    /// System tone-mapped decode of the first frame, oriented, drawn into an sRGB bitmap at `size`.
    static func referencePatches(url: URL, size: (width: Int, height: Int)) async throws -> [RGB] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try generator.copyCGImage(at: .zero, actualTime: nil)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw TestVideoWriter.WriterError.failed("context") }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let base = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return centers.map { c in
            let x = Int(Double(size.width) * c.0), y = Int(Double(size.height) * c.1)  // CG data is top-down
            let o = y * ctx.bytesPerRow + x * 4
            return RGB(r: Int(base[o + 2]), g: Int(base[o + 1]), b: Int(base[o]))
        }
    }

    /// First delivered frame's patches and the delivered size.
    static func deliveredPatches(url: URL, maxLongestSide: Int = 1280) async throws -> (patches: [RGB], size: (Int, Int), format: OSType) {
        let first = Recorder<[RGB]>()
        let info = Recorder<[Int]>()
        _ = try await VideoProcessor(maxLongestSide: maxLongestSide).process(url: url) { frame in
            if frame.index == 0 {
                first.append(samplePatches(frame.pixelBuffer))
                info.append([CVPixelBufferGetWidth(frame.pixelBuffer), CVPixelBufferGetHeight(frame.pixelBuffer),
                             Int(CVPixelBufferGetPixelFormatType(frame.pixelBuffer))])
            }
            return [:]
        }
        let i = try #require(info.all.first)
        return (try #require(first.all.first), (i[0], i[1]), OSType(i[2]))
    }

    /// Writes an HDR clip; records a failure (not a crash) if this machine cannot produce one.
    static func makeHDR(width: Int = 640, height: Int = 360, rotation: Int = 0) async throws -> URL {
        try await TestHDRVideoWriter.write(width: width, height: height, rotationDegrees: rotation)
    }

    func expectMatchesSystemDecode(url: URL, maxLongestSide: Int = 1280, label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let got = try await Self.deliveredPatches(url: url, maxLongestSide: maxLongestSide)
        #expect(got.format == kCVPixelFormatType_32BGRA, "delivered format", sourceLocation: sourceLocation)
        let ref = try await Self.referencePatches(url: url, size: (got.size.0, got.size.1))
        let diffs = zip(got.patches, ref).map { $0.maxDiff($1) }
        print("HDR max diff [\(label)]: \(diffs) delivered=\(got.patches) reference=\(ref)")
        for (i, d) in diffs.enumerated() {
            #expect(d <= Self.hdrTolerance,
                    "\(label) patch \(i): delivered \(got.patches[i]) vs system SDR \(ref[i]) (max channel diff \(d) > \(Self.hdrTolerance))",
                    sourceLocation: sourceLocation)
        }
    }

    // MARK: 1. synthetic HDR, orientation / size variants

    /// Identity transform, 640x360 <= 1280: the PASS-THROUGH path (reader buffer returned untouched).
    @Test func hdrPassThroughPathComesOutSDRCorrect() async throws {
        let url = try await Self.makeHDR()
        defer { try? FileManager.default.removeItem(at: url) }
        try await expectMatchesSystemDecode(url: url, label: "pass-through 640x360")
    }

    /// iPhone-style 90 degree portrait: Core Image render with the orientation matrix.
    @Test func hdrRotated90ComesOutSDRCorrect() async throws {
        let url = try await Self.makeHDR(rotation: 90)
        defer { try? FileManager.default.removeItem(at: url) }
        try await expectMatchesSystemDecode(url: url, label: "rotate 90")
    }

    @Test func hdrRotated180ComesOutSDRCorrect() async throws {
        let url = try await Self.makeHDR(rotation: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        try await expectMatchesSystemDecode(url: url, label: "rotate 180")
    }

    /// Identity transform but larger than the cap: Core Image downscale path.
    @Test func hdrDownscaledComesOutSDRCorrect() async throws {
        let url = try await Self.makeHDR(width: 1920, height: 1080)
        defer { try? FileManager.default.removeItem(at: url) }
        try await expectMatchesSystemDecode(url: url, label: "downscale 1920x1080")
    }

    /// Sanity: the generated file really is 10-bit HEVC BT.2020 / HLG, and patch ordering is plausible
    /// (so a failure above means colour conversion, not a bad clip).
    @Test func generatedClipIsHLGMain10() async throws {
        let url = try await Self.makeHDR()
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let desc = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC)
        let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] ?? [:]
        #expect((ext[kCVImageBufferTransferFunctionKey as String] as? String) == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        #expect((ext[kCVImageBufferColorPrimariesKey as String] as? String) == (kCVImageBufferColorPrimaries_ITU_R_2020 as String))
        let ref = try await Self.referencePatches(url: url, size: (640, 360))
        #expect(ref[3].g > ref[0].g && ref[0].g > ref[2].g, "bright > mid > shadow in the system decode: \(ref)")
    }

    // MARK: 4. SDR regression (must pass before and after)

    /// Pinned to the values the CURRENT code delivers for the 8-bit BT.709 H.264 generator clip (measured
    /// 2026-12: rotation 0 = reader pass-through, rotation 90 = Core Image render). Tolerance 4 codes covers
    /// encoder nondeterminism only. A colour-management change that alters SDR output must be justified.
    @Test(arguments: [
        (0, [[231, 0, 1], [19, 255, 8], [2, 0, 243], [251, 254, 253]]),
        (90, [[201, 4, 0], [14, 246, 0], [2, 4, 233], [251, 251, 251]]),
    ])
    func sdrClipPixelsAreUnchanged(rotation: Int, expected: [[Int]]) async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 4, rotationDegrees: rotation)
        defer { try? FileManager.default.removeItem(at: url) }
        let got = try await Self.deliveredPatches(url: url)
        for (i, (p, e)) in zip(got.patches, expected).enumerated() {
            #expect(p.maxDiff(RGB(r: e[0], g: e[1], b: e[2])) <= 4, "rotation \(rotation) quadrant \(i): \(p) vs \(e)")
        }
    }
}

/// LOCAL-ONLY: needs the user's real iPhone HDR clips in Fixtures/videos (git-ignored / not in CI).
/// Skips (with a message) when they are absent.
@Suite("HDR real footage (local-only fixtures)", .avExclusive, .serialized, .timeLimit(.minutes(10)))
struct HDRRealFootageTests {
    static func run(_ name: String) async throws -> (coverage: Double, reps: Int, frames: Int)? {
        let url = FixturePaths.videos.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("SKIPPED: local-only fixture \(name) is missing at \(url.path)")
            return nil
        }
        let set = try await PosePipeline.detectCandidates(videoAt: url)  // default Vision source
        let selection = SubjectSelection.select(from: set)
        let coverage = selection.autoChoice.flatMap { selection.scores[$0]?.validCoverage } ?? 0
        let analysis = PosePipeline.report(from: set).analysis
        print("HDR real footage \(name): chosen coverage=\(coverage) reps=\(analysis.reps.count) frames=\(set.times.count) status=\(selection.status)")
        return (coverage, analysis.reps.count, set.times.count)
    }

    @Test(arguments: ["IMG_7330.mov", "IMG_7510.mov"])
    func lifterIsDetectedInMostFramesAndRepsAreFound(name: String) async throws {
        guard let r = try await Self.run(name) else { return }  // skipped: fixture absent (message printed)
        #expect(r.coverage >= 0.7, "\(name): chosen track validCoverage \(r.coverage) < 0.7 (HDR mangled? expected ~0.85-0.94)")
        #expect(r.reps >= 1, "\(name): no reps found")
    }
}
