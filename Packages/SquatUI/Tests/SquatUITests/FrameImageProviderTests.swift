import CoreGraphics
import Foundation
import Testing
@testable import SquatUI

// P7: LiveFrameImageProvider against real (tiny) H.264 clips on macOS. Serialized: AVAssetWriter and
// AVAssetImageGenerator in parallel only add noise on a loaded machine.
//
// Time convention pinned here: `image(at:in:)` takes a PLAYER time (asset timeline) and uses it AS GIVEN.
// `PersonPickerPresentation.frameTime` / `Person.frameTime` already add `candidates.originalStartTime`, so the
// provider must not add it (or any other offset) again.

@Suite("LiveFrameImageProvider", .serialized, .timeLimit(.minutes(2)))
struct LiveFrameImageProviderTests {
    typealias RGB = ColorClipWriter.RGB

    static let fps = 10.0
    /// Frame i is solid colors[i]; consecutive colours differ by 255 in at least one channel. (Pure cyan is avoided:
    /// H.264 decodes it as about rgb(73,253,252), outside the tolerance.)
    static let colors: [RGB] = [.red, .green, .blue, .yellow, .magenta, .white]

    let provider = LiveFrameImageProvider()

    // MARK: Orientation and size

    @Test func rotatedClipComesBackUprightPortrait() async throws {
        // Stored 96x64 landscape, 90 degree preferredTransform: displayed 64x96 portrait (like an iPhone clip).
        let url = try await ColorClipWriter.quadrants(width: 96, height: 64, rotationDegrees: 90)
        defer { try? FileManager.default.removeItem(at: url) }

        let image = try await provider.image(at: 0.1, in: url)

        #expect(image.width < image.height, "portrait after the preferred transform: \(image.width)x\(image.height)")
        #expect(image.width == 64 && image.height == 96, "no scaling below 1280: \(image.width)x\(image.height)")
        let quads = ColorClipWriter.quadrantColors(of: image)
        for (got, want) in zip(quads, ColorClipWriter.expectedDisplayQuadrants) {
            #expect(got?.isClose(to: want) == true, "upright: quadrant \(String(describing: got)) should be \(want)")
        }
    }

    @Test func unrotatedClipKeepsItsSizeAndOrientation() async throws {
        let url = try await ColorClipWriter.quadrants(width: 96, height: 64, rotationDegrees: 0)
        defer { try? FileManager.default.removeItem(at: url) }

        let image = try await provider.image(at: 0, in: url)

        #expect(image.width == 96 && image.height == 64, "\(image.width)x\(image.height)")
        let quads = ColorClipWriter.quadrantColors(of: image)
        for (got, want) in zip(quads, ColorClipWriter.expectedDisplayQuadrants) {
            #expect(got?.isClose(to: want) == true, "quadrant \(String(describing: got)) should be \(want)")
        }
    }

    @Test(arguments: [0, 90])
    func largeClipIsCappedAt1280OnTheLongSide(rotationDegrees: Int) async throws {
        // Stored 1920x1080 (larger than 1280 on the long side).
        let url = try await ColorClipWriter.solid(
            colors: [.green, .green], width: 1920, height: 1080, rotationDegrees: rotationDegrees)
        defer { try? FileManager.default.removeItem(at: url) }

        let image = try await provider.image(at: 0, in: url)

        let long = max(image.width, image.height), short = min(image.width, image.height)
        #expect(long <= 1280, "long side \(long) exceeds 1280")
        #expect(long >= 1270, "scaled down to fit 1280, not further: long side \(long)")
        #expect(abs(Double(long) / Double(short) - 16.0 / 9.0) < 0.02, "aspect ratio kept: \(image.width)x\(image.height)")
        #expect((image.width < image.height) == (rotationDegrees == 90), "orientation: \(image.width)x\(image.height)")
    }

    // MARK: Exact frame

    @Test func returnsTheFrameAtTheRequestedTime() async throws {
        let url = try await ColorClipWriter.solid(colors: Self.colors, fps: Self.fps)
        defer { try? FileManager.default.removeItem(at: url) }

        // Exact frame times and mid-frame times (zero tolerance: the frame displayed at that time).
        let cases: [(time: TimeInterval, frame: Int)] = [(0.0, 0), (0.2, 2), (0.35, 3), (0.5, 5), (0.15, 1)]
        for (time, frame) in cases {
            let image = try await provider.image(at: time, in: url)
            let got = ColorClipWriter.centerColor(of: image)
            #expect(got?.isClose(to: Self.colors[frame]) == true,
                    "t=\(time): centre \(String(describing: got)) should be frame \(frame) \(Self.colors[frame])")
        }
    }

    @Test func playerTimeIsUsedAsGivenWithoutAddingAnOffset() async throws {
        // Frames start at PTS 0.5 s (originalStartTime 0.5). The presentation passes player time =
        // candidate time + 0.5, so frame k is requested at 0.5 + k / fps. If the provider added the start
        // time again (or subtracted it), these would land on other frames / outside the clip.
        let start = 0.5
        let url = try await ColorClipWriter.solid(colors: Self.colors, fps: Self.fps, startTime: start)
        defer { try? FileManager.default.removeItem(at: url) }

        for frame in [0, 2, 4] {
            let time = start + Double(frame) / Self.fps
            let image = try await provider.image(at: time, in: url)
            let got = ColorClipWriter.centerColor(of: image)
            #expect(got?.isClose(to: Self.colors[frame]) == true,
                    "player t=\(time): centre \(String(describing: got)) should be frame \(frame) \(Self.colors[frame])")
        }
    }

    // MARK: Failures

    @Test func missingFileThrowsMissingFile() async throws {
        let url = ColorClipWriter.missingURL()
        await #expect(throws: FrameImageError.missingFile) {
            _ = try await provider.image(at: 0, in: url)
        }
    }

    @Test func nonVideoFileThrows() async throws {
        let url = try ColorClipWriter.corrupt()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await provider.image(at: 0, in: url)
            Issue.record("a corrupt file must throw")
        } catch is CancellationError {
            Issue.record("a corrupt file must not throw CancellationError")
        } catch let error as FrameImageError {
            #expect(error != .missingFile, "the file exists")
        } catch {
            // Any AVFoundation error is acceptable.
        }
    }

    // MARK: Cancellation

    @Test func alreadyCancelledTaskThrowsCancellationError() async throws {
        let url = try await ColorClipWriter.solid(colors: Self.colors, fps: Self.fps)
        defer { try? FileManager.default.removeItem(at: url) }
        let provider = provider

        let task = Task { () async throws -> CGImage in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.image(at: 0.2, in: url)
        }
        let result = await task.result
        switch result {
        case .success:
            Issue.record("a cancelled task must not return an image")
        case .failure(let error):
            #expect(error is CancellationError, "expected CancellationError, got \(error)")
        }
    }

    @Test func cancellationWinsOverAMissingFile() async throws {
        // Checked first: a cancelled caller sees CancellationError, never a user-facing file error.
        let url = ColorClipWriter.missingURL()
        let provider = provider
        let task = Task { () async throws -> CGImage in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.image(at: 0, in: url)
        }
        let result = await task.result
        if case .failure(let error) = result {
            #expect(error is CancellationError, "expected CancellationError, got \(error)")
        } else {
            Issue.record("a cancelled task must not return an image")
        }
    }

    @Test func liveProviderIsUsableAsAnExistential() {
        let any: any FrameImageProviding = LiveFrameImageProvider()
        #expect(any is LiveFrameImageProvider)
        #expect(LiveFrameImageProvider.maximumDimension == 1280)
    }
}

@Suite("FakeFrameImageProvider")
struct FakeFrameImageProviderTests {
    @Test func returnsASolidImageAndRecordsTheRequest() async throws {
        let fake = FakeFrameImageProvider(width: 30, height: 50, color: .red)
        let url = URL(fileURLWithPath: "/fake/clip.mov")

        let image = try await fake.image(at: 1.25, in: url)

        #expect(image.width == 30 && image.height == 50)
        #expect(ColorClipWriter.centerColor(of: image)?.isClose(to: .red, tolerance: 2) == true)
        #expect(fake.requests == [.init(playerTime: 1.25, url: url)])
    }

    @Test func throwsOnDemand() async throws {
        let fake = FakeFrameImageProvider()
        fake.fail(with: FrameImageError.unreadable)
        await #expect(throws: FrameImageError.unreadable) {
            _ = try await fake.image(at: 0, in: URL(fileURLWithPath: "/x.mov"))
        }
        fake.fail(with: nil)
        _ = try await fake.image(at: 0, in: URL(fileURLWithPath: "/x.mov"))
        #expect(fake.requests.count == 2)
    }
}
