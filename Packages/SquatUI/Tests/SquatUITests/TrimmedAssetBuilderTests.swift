import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import SquatUI

// T2: TrimmedAssetBuilder against real tiny clips. Palette clip: 8 frames at 10 fps, frame i has palette[i].
// Segments [0.1, 0.3) = frames 1,2 and [0.5, 0.8) = frames 5,6,7, so display 0..0.2 is frames 1,2 and display
// 0.2..0.5 is frames 5,6,7: the join is at display 0.2.

@Suite("TrimmedAssetBuilder", .serialized, .timeLimit(.minutes(1)))
struct TrimmedAssetBuilderTests {
    typealias S = TrimTestSupport
    static let segments: [Range<TimeInterval>] = [0.1..<0.3, 0.5..<0.8]

    @Test func theCompositionDurationIsTheSumOfTheRanges() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: Self.segments)
        #expect(abs(composition.duration.seconds - 0.5) <= 0.001, "got \(composition.duration.seconds)")
    }

    @Test func aSingleRangeIsItsLength() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: [0.2..<0.6])
        #expect(abs(composition.duration.seconds - 0.4) <= 0.001, "got \(composition.duration.seconds)")
    }

    @Test func theCompositionHasAVideoTrack() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: Self.segments)
        let tracks = try await composition.loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)
    }

    /// The frame colour at display time D is the colour of source frame sourceTime(D), at frame centres and
    /// exactly at and just after the join (display 0.2).
    @Test func frameColourAtDisplayTimeIsTheSourceFrame() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: Self.segments)
        // (display time, expected palette index = floor(sourceTime * fps))
        let cases: [(Double, Int)] = [
            (0.05, 1), (0.15, 2), (0.199, 2), (0.2, 5), (0.201, 5), (0.25, 5), (0.35, 6), (0.45, 7),
        ]
        for (d, expected) in cases {
            let source = S.sourceTime(forDisplay: d, segments: Self.segments)
            #expect(Int((source * 10).rounded(.down)) == expected, "test table is wrong at \(d)")
            let got = await S.paletteFrame(of: composition, at: d)
            #expect(got == expected, "display \(d) (source \(source)): expected frame \(expected), got \(String(describing: got))")
        }
    }

    @Test func thePreferredTransformOfARotatedSourceIsPreserved() async throws {
        for degrees in [90, 180, 270] {
            let url = try await S.paletteClip(rotationDegrees: degrees)
            defer { try? FileManager.default.removeItem(at: url) }
            let asset = AVURLAsset(url: url)
            let expected = try #require(try await S.transform(of: asset))
            #expect(expected != .identity, "setup: the writer must carry a rotation (\(degrees))")
            let composition = try await TrimmedAssetBuilder.build(asset: asset, segments: Self.segments)
            let got = try #require(try await S.transform(of: composition))
            #expect(got == expected, "rotation \(degrees): expected \(expected), got \(got)")
        }
    }

    @Test func aRotatedCompositionRendersUpright() async throws {
        let url = try await ColorClipWriter.quadrants(frameCount: 8, fps: 10, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: Self.segments)
        let image = try #require(await S.image(of: composition, at: 0.05))
        let quads = ColorClipWriter.quadrantColors(of: image)
        for (got, want) in zip(quads, ColorClipWriter.expectedDisplayQuadrants) {
            #expect(got?.isClose(to: want) == true, "quadrants \(quads), expected \(ColorClipWriter.expectedDisplayQuadrants)")
        }
    }

    /// A range running past the end is clamped to the asset duration (0.8 s) and does not throw.
    @Test func aRangePastTheEndIsClamped() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: [0.1..<0.3, 0.5..<5.0])
        #expect(abs(composition.duration.seconds - 0.5) <= 0.011, "0.2 + clamped 0.3, got \(composition.duration.seconds)")
        #expect(composition.duration.seconds <= 0.5 + 0.011)
        // The last frame of the clip is the last frame of the composition.
        #expect(await S.paletteFrame(of: composition, at: 0.45) == 7)
    }

    @Test func aRangeStartingBeforeZeroIsClamped() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: [-1.0..<0.2])
        #expect(abs(composition.duration.seconds - 0.2) <= 0.011, "got \(composition.duration.seconds)")
        #expect(await S.paletteFrame(of: composition, at: 0.05) == 0)
    }

    /// A range entirely past the end clamps to nothing: it adds no time and does not throw.
    @Test func aRangeEntirelyPastTheEndAddsNothing() async throws {
        let url = try await S.paletteClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: [0.1..<0.3, 9.0..<10.0])
        #expect(abs(composition.duration.seconds - 0.2) <= 0.001, "got \(composition.duration.seconds)")
    }

    @Test func aSourceWithANonZeroFirstTimestampKeepsFrameAccuracy() async throws {
        // Player time 0 is the first frame's PTS only when the writer starts at zero; here frames start at 0.5 s
        // in the file. Ranges are in the asset's own timeline (0-based), as AVAsset reports it.
        // (T2 engineer fix: the writer's session starts at zero, so 0..0.5 s is an EMPTY EDIT with no frame at
        // all; the original ranges [0.1, 0.3) sampled nothing in the source, the generator returned nil there
        // and no composition could match. The ranges now lie inside the media: frames 1,2 then 5,6,7.)
        let url = try await ColorClipWriter.solid(colors: S.palette, fps: 10, startTime: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let segments: [Range<TimeInterval>] = [0.6..<0.8, 1.0..<1.3]
        let composition = try await TrimmedAssetBuilder.build(asset: asset, segments: segments)
        #expect(abs(composition.duration.seconds - 0.5) <= 0.011, "got \(composition.duration.seconds)")
        for (d, expected) in [(0.05, 1), (0.15, 2), (0.25, 5), (0.45, 7)] {
            let first = await S.paletteFrame(of: composition, at: d)
            let sourceFirst = await S.paletteFrame(of: asset, at: S.sourceTime(forDisplay: d, segments: segments))
            #expect(sourceFirst == expected, "setup: source frame at display \(d)")
            #expect(first == sourceFirst, "display \(d): composition frame \(String(describing: first)) vs source \(String(describing: sourceFirst))")
        }
    }

    /// (Review fix) A range straddling the empty edit of a clip whose first frame is at 0.5 s: [0.3, 0.8) is
    /// 0.2 s of empty edit, then source frames 0, 1, 2. The empty part stays empty (no media pulled in from
    /// outside the range) and the media lands at its display offset. Frame 0 is RED here (palette shifted by
    /// one) so it cannot be confused with the black of an empty composition.
    @Test func aRangeStraddlingAnEmptyEditKeepsTheEmptyPartEmpty() async throws {
        let colors = Array(S.palette.dropFirst()) + [S.palette[0]]  // frame i has palette index i + 1 (i < 7)
        let url = try await ColorClipWriter.solid(colors: colors, fps: 10, startTime: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let composition = try await TrimmedAssetBuilder.build(asset: asset, segments: [0.3..<0.8])
        #expect(abs(composition.duration.seconds - 0.5) <= 0.001, "got \(composition.duration.seconds)")

        let track = try #require(try await composition.loadTracks(withMediaType: .video).first)
        let edits = try await track.load(.segments)
        let first = try #require(edits.first)
        #expect(first.isEmpty, "display 0-0.2 must be an empty edit")
        #expect(abs(first.timeMapping.target.duration.seconds - 0.2) <= 0.001)

        for d in [0.05, 0.15] {
            let got = await S.paletteFrame(of: composition, at: d)
            #expect(got == nil || got == 0, "display \(d) is the empty edit: no frame or black, got \(String(describing: got))")
        }
        for (d, expected) in [(0.25, 1), (0.35, 2), (0.45, 3)] {  // source frames 0, 1, 2
            let got = await S.paletteFrame(of: composition, at: d)
            #expect(got == expected, "display \(d): expected palette \(expected), got \(String(describing: got))")
        }
    }
}
