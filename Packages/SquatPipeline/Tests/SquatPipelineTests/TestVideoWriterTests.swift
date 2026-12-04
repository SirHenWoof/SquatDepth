import AVFoundation
import Foundation
import Testing

/// Self-tests for the on-the-fly video generator. These must pass even while the pipeline is unimplemented.
@Suite("Test video generator", .avExclusive, .timeLimit(.minutes(5)))
struct TestVideoWriterTests {
    /// Decoded (presentation-ordered) frames: (PTS seconds, width, height, quadrant pixels of the STORED buffer).
    private func readStored(_ url: URL) async throws -> [(pts: Double, w: Int, h: Int, quads: [UInt32])] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(out)
        #expect(reader.startReading())
        var frames: [(Double, Int, Int, [UInt32])] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            frames.append((CMSampleBufferGetPresentationTimeStamp(sb).seconds,
                           CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb),
                           TestVideoWriter.displayQuadrantPixels(pb)))  // "display" sampling == stored sampling here
        }
        return frames
    }

    @Test func constantFPSHasExpectedTimestampsAndSize() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = try await readStored(url)
        #expect(frames.count == 30)
        for (i, f) in frames.enumerated() {
            #expect(abs(f.pts - Double(i) / 30) < 0.001)
            #expect(f.w == 640 && f.h == 360)
        }
    }

    @Test func variableFPSKeepsIrregularTimestamps() async throws {
        let ts = [0, 0.04, 0.1, 0.25, 0.29, 0.5, 0.9]
        let url = try await TestVideoWriter.variableFPS(timestamps: ts)
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = try await readStored(url)
        #expect(frames.count == ts.count)
        for (f, t) in zip(frames, ts) { #expect(abs(f.pts - t) < 0.001) }
    }

    @Test func leadingGapClipKeepsOriginalTimestamps() async throws {
        // AVAssetReader reports a frame at 0.0 to cover the empty leading edit, then the real PTS from 1.5 s.
        // The processor tests therefore derive their expectations from an independent reader pass.
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 10, startTime: 1.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = try await readStored(url)
        #expect(frames.contains { abs($0.pts - 1.5) < 0.001 })
        #expect(abs(try #require(frames.last).pts - (1.5 + 9.0 / 30)) < 0.001)
    }

    @Test(arguments: [0, 90, 180, 270])
    func rotationIsCarriedInTransformAndStoredQuadrantsAreConsistent(degrees: Int) async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 3, rotationDegrees: degrees)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        #expect(Int(natural.width) == 640 && Int(natural.height) == 360)
        let expected = TestVideoWriter.transform(width: 640, height: 360, rotationDegrees: degrees)
        #expect(transform == expected)
        // Display size via the transform.
        let displayed = CGRect(origin: .zero, size: natural).applying(transform)
        let d = TestVideoWriter.displaySize(width: 640, height: 360, rotationDegrees: degrees)
        #expect(Int(abs(displayed.width)) == d.width && Int(abs(displayed.height)) == d.height)
        // Stored pixels carry the pre-computed quadrants.
        let frames = try await readStored(url)
        let want = TestVideoWriter.storedQuadrantColors(width: 640, height: 360, rotationDegrees: degrees)
        let got = try #require(frames.first).quads
        for (g, w) in zip(got, want) { #expect(TestVideoWriter.isClose(g, w)) }
        // 90 degrees: stored bottom-left is displayed top-left (red).
        if degrees == 90 { #expect(want[2] == TestVideoWriter.red) }
    }

    @Test func audioOnlyHasNoVideoTrack() async throws {
        let url = try await TestVideoWriter.audioOnly()
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func corruptFileCannotBeOpenedAsMovie() async throws {
        let url = try TestVideoWriter.corrupt()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        let asset = AVURLAsset(url: url)
        let tracks = try? await asset.loadTracks(withMediaType: .video)
        #expect(tracks?.isEmpty ?? true)
        let readable = try? await asset.load(.isReadable)
        #expect(readable != true)
    }

    @Test func missingURLDoesNotExist() {
        #expect(!FileManager.default.fileExists(atPath: TestVideoWriter.missingURL().path))
    }

    @Test func longLowResClipHasRequestedDuration() async throws {
        let url = try await TestVideoWriter.longLowRes(durationSeconds: 10)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 10) < 0.1)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(Int(size.width) == 320 && Int(size.height) == 180)
    }

    @Test func ultraHDClipIs3840By2160() async throws {
        let url = try await TestVideoWriter.ultraHD(frameCount: 4)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(Int(size.width) == 3840 && Int(size.height) == 2160)
    }
}
