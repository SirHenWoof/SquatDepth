import CoreGraphics
import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

// Picker cards, task T4: `PersonCardLoader` (docs/picker-cards-plan.md).
//
// CONTRACT
//  * `loadCards(for:videoURL:provider:onEach:)` goes through `people` in order. Each distinct `card.frameIndex` is
//    grabbed ONCE (a shared frame = one provider call, one crop per person), at `maximumDimension`
//    `PersonCardLoader.cardMaximumDimension` (2560).
//  * Per person `onEach(id, .loaded(crop))` or `onEach(id, .failed)`. `.failed`: card nil, `card.time` nil (no provider
//    call), provider error, or `PersonCardCrop.rect(forBox:imageSize:)` nil (box nil/garbage). A failure never
//    affects the other cards.
//  * The crop is taken at the pixel size of the image the provider ACTUALLY returned (never an assumed 1280/2560):
//    the delivered CGImage is exactly the rect's width x height.
//  * Cancelling the task stops further provider calls and nothing is delivered after the cancel.
//  * `loadFullFrame(_:videoURL:provider:)`: one grab at `FullFrame.time`, 1280, returned whole; nil for a nil time
//    (no call) or any error.
// FAILING FIRST: the stubs deliver nothing and return nil.

private let url = URL(fileURLWithPath: "/fake/imports/cards.mov")
private let boxA = NormalizedBox(minX: 0.1, minY: 0.2, maxX: 0.3, maxY: 0.8)
private let boxB = NormalizedBox(minX: 0.6, minY: 0.1, maxX: 0.9, maxY: 0.6)

private func person(
    _ id: TrackID, frame: Int? = nil, time: TimeInterval? = nil, box: NormalizedBox? = boxA, hasCard: Bool = true
) -> PersonPickerPresentation.Person {
    PersonPickerPresentation.Person(
        id: id, number: id, label: Copy.personLabel(id), accessibilityLabel: Copy.personLabel(id), position: nil,
        colorIndex: id - 1,
        card: hasCard ? .init(frameIndex: frame ?? id, time: time, basis: .clearest, box: box) : nil)
}

@MainActor private final class Sink {
    var delivered: [(TrackID, PersonCardLoader.CardImage)] = []
    var ids: [TrackID] { delivered.map(\.0) }
    func image(_ id: TrackID) -> CGImage? {
        for (i, c) in delivered where i == id { if case .loaded(let img) = c { return img } }
        return nil
    }
    func isFailed(_ id: TrackID) -> Bool {
        for (i, c) in delivered where i == id { if case .failed = c { return true } }
        return false
    }
}

@MainActor private func run(
    _ people: [PersonPickerPresentation.Person], provider: FakeFrameImageProvider, sink: Sink = Sink()
) async -> Sink {
    await PersonCardLoader.loadCards(for: people, videoURL: url, provider: provider) { id, image in
        sink.delivered.append((id, image))
    }
    return sink
}

@Suite("PersonCardLoader")
@MainActor
struct PersonCardLoaderTests {
    @Test func constant() { #expect(PersonCardLoader.cardMaximumDimension == 2560) }

    @Test func oneCallPerDistinctFrameInOrder() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let people = [person(1, frame: 10, time: 1.0), person(2, frame: 20, time: 2.0), person(3, frame: 30, time: 3.0)]
        let sink = await run(people, provider: fake)
        #expect(fake.requests.map(\.playerTime) == [1.0, 2.0, 3.0])
        #expect(fake.requests.allSatisfy { $0.url == url })
        #expect(sink.ids == [1, 2, 3])
        #expect((1...3).allSatisfy { sink.image($0) != nil })
    }

    @Test func aSharedFrameIsGrabbedOnceAndCroppedTwice() async throws {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let people = [person(1, frame: 7, time: 1.5, box: boxA), person(2, frame: 7, time: 1.5, box: boxB)]
        let sink = await run(people, provider: fake)
        #expect(fake.requests.count == 1, "one grab for the shared frame")
        let size = CGSize(width: 1280, height: 720)
        for (id, box) in [(1, boxA), (2, boxB)] {
            let rect = try #require(PersonCardCrop.rect(forBox: box, imageSize: size))
            let img = try #require(sink.image(id), "person \(id)")
            #expect(CGSize(width: img.width, height: img.height) == rect.size, "person \(id) has its own crop")
        }
    }

    @Test func aSharedFrameAmongOthersCountsOnce() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let people = [person(1, frame: 7, time: 1.5), person(2, frame: 9, time: 2.0), person(3, frame: 7, time: 1.5)]
        let sink = await run(people, provider: fake)
        #expect(fake.requests.count == 2)
        #expect(sink.ids.sorted() == [1, 2, 3])
    }

    @Test func aNilTimeIsFailedWithoutACall() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let sink = await run([person(1, frame: 1, time: nil), person(2, frame: 2, time: 2.0)], provider: fake)
        #expect(fake.requests.map(\.playerTime) == [2.0])
        #expect(sink.isFailed(1))
        #expect(sink.image(2) != nil)
    }

    @Test func aMissingCardIsFailedWithoutACall() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let sink = await run([person(1, hasCard: false)], provider: fake)
        #expect(fake.requests.isEmpty)
        #expect(sink.isFailed(1))
        #expect(sink.ids == [1], "every person gets exactly one delivery")
    }

    @Test func aProviderErrorFailsOnlyThatCard() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        fake.failAt(times: [2.0])
        let sink = await run(
            [person(1, frame: 1, time: 1.0), person(2, frame: 2, time: 2.0), person(3, frame: 3, time: 3.0)], provider: fake)
        #expect(sink.image(1) != nil)
        #expect(sink.isFailed(2))
        #expect(sink.image(3) != nil)
        #expect(fake.requests.count == 3, "the later card is still tried")
    }

    @Test func aFailedSharedFrameFailsEveryCardOnIt() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        fake.failAt(times: [1.0])
        let sink = await run([person(1, frame: 5, time: 1.0), person(2, frame: 5, time: 1.0)], provider: fake)
        #expect(sink.isFailed(1) && sink.isFailed(2))
    }

    @Test func aNilOrGarbageBoxIsFailed() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let inverted = NormalizedBox(minX: 0.5, minY: 0.5, maxX: 0.2, maxY: 0.2)
        let nan = NormalizedBox(minX: .nan, minY: 0, maxX: 1, maxY: 1)
        let outside = NormalizedBox(minX: 2, minY: 2, maxX: 3, maxY: 3)
        let sink = await run(
            [person(1, frame: 1, time: 1, box: nil), person(2, frame: 2, time: 2, box: inverted),
             person(3, frame: 3, time: 3, box: nan), person(4, frame: 4, time: 4, box: outside),
             person(5, frame: 5, time: 5, box: boxA)],
            provider: fake)
        #expect((1...4).allSatisfy { sink.isFailed($0) })
        #expect(sink.image(5) != nil, "a good card among bad ones")
    }

    @Test(arguments: [(1280, 720), (1000, 2000), (2560, 1440), (640, 360)])
    func theCropIsTakenAtTheReturnedPixelSize(width: Int, height: Int) async throws {
        let fake = FakeFrameImageProvider(width: width, height: height)
        let sink = await run([person(1, frame: 1, time: 1.0, box: boxA)], provider: fake)
        let rect = try #require(PersonCardCrop.rect(forBox: boxA, imageSize: CGSize(width: width, height: height)))
        let img = try #require(sink.image(1))
        #expect(img.width == Int(rect.width) && img.height == Int(rect.height), "got \(img.width)x\(img.height); want \(rect.size)")
    }

    @Test func theCropKeepsThePixelsOfTheFrame() async throws {
        let fake = FakeFrameImageProvider(width: 1280, height: 720, color: .blue)
        let sink = await run([person(1, frame: 1, time: 1.0)], provider: fake)
        let img = try #require(sink.image(1))
        let ctx = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: -img.width / 2, y: -img.height / 2, width: img.width, height: img.height))
        let px = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        #expect(px[0] < 20 && px[1] < 20 && px[2] > 200, "a blue frame stays blue")
    }

    /// Pins the y-flip and the `-rect.minX` term of the redraw: every crop must come from its own quadrant, at its top
    /// AND bottom rows. Boxes are Vision-style (y up), so a box in the upper half has minY >= 0.5.
    @Test func theCropComesFromTheRightRegion() async throws {
        let size = CGSize(width: 1280, height: 720)
        let yellow = ColorClipWriter.RGB(r: 255, g: 255, b: 0)
        let quads = FakeFrameImageProvider.Quadrants(
            topLeft: .red, topRight: .green, bottomLeft: .blue, bottomRight: yellow)
        let fake = FakeFrameImageProvider()
        fake.setQuadrants(width: 1280, height: 720, quads)

        // Self-check of the fake: the image's first row (data row 0 = top) is red at the left, green at the right.
        let probe = try FakeFrameImageProvider.quadrantImage(width: 1280, height: 720, quads)
        let probeData = try #require(probe.dataProvider?.data as Data?)
        #expect(probeData[0] == 255 && probeData[1] == 0, "fake: top-left is red")
        #expect(probeData[(1279) * 4 + 1] == 255 && probeData[1279 * 4] == 0, "fake: top-right is green")

        // (id, box, expected colour, quadrant rect in top-left pixels)
        let cases: [(TrackID, NormalizedBox, ColorClipWriter.RGB, CGRect)] = [
            // Top-left, clamped at the left edge (minX == 0).
            (1, NormalizedBox(minX: 0.0, minY: 0.70, maxX: 0.04, maxY: 0.82), .red, CGRect(x: 0, y: 0, width: 640, height: 360)),
            // Top-right, clamped at the top edge (maxY == 1).
            (2, NormalizedBox(minX: 0.75, minY: 0.88, maxX: 0.79, maxY: 1.0), .green, CGRect(x: 640, y: 0, width: 640, height: 360)),
            // Bottom-left.
            (3, NormalizedBox(minX: 0.20, minY: 0.18, maxX: 0.24, maxY: 0.30), .blue, CGRect(x: 0, y: 360, width: 640, height: 360)),
            // Bottom-right.
            (4, NormalizedBox(minX: 0.80, minY: 0.18, maxX: 0.84, maxY: 0.30), yellow, CGRect(x: 640, y: 360, width: 640, height: 360)),
        ]
        for (id, box, _, quadrant) in cases {
            let rect = try #require(PersonCardCrop.rect(forBox: box, imageSize: size))
            try #require(quadrant.contains(rect), "setup: person \(id) crop \(rect) lies inside \(quadrant)")
        }
        let people = cases.map { person($0.0, frame: $0.0, time: Double($0.0), box: $0.1) }
        let sink = await run(people, provider: fake)

        for (id, _, want, _) in cases {
            let img = try #require(sink.image(id), "person \(id)")
            for (rowName, row) in [("top", 0), ("bottom", img.height - 1)] {
                for col in [0, img.width - 1] {
                    let got = try pixel(img, row: row, col: col)
                    #expect(
                        abs(got.r - want.r) < 20 && abs(got.g - want.g) < 20 && abs(got.b - want.b) < 20,
                        "person \(id) \(rowName) row, col \(col): got \(got), want \(want)")
                }
            }
        }
    }

    /// The pixel at (`row` from the top, `col` from the left) of `img`, read through a 1x1 sRGB context.
    private func pixel(_ img: CGImage, row: Int, col: Int) throws -> ColorClipWriter.RGB {
        let ctx = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Image row `row` (from the top) spans context y [h-1-row+y0, h-row+y0]; put it on [0, 1].
        ctx.draw(img, in: CGRect(x: -col, y: -(img.height - 1 - row), width: img.width, height: img.height))
        let px = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        return ColorClipWriter.RGB(r: Int(px[0]), g: Int(px[1]), b: Int(px[2]))
    }

    @Test func cardsAreRequestedAtTheCardMaximumDimension() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        _ = await run([person(1, frame: 1, time: 1.0), person(2, frame: 2, time: 2.0)], provider: fake)
        #expect(fake.maximumDimensions == [PersonCardLoader.cardMaximumDimension, PersonCardLoader.cardMaximumDimension])
    }

    @Test func cancellingStopsFurtherCallsAndDeliveries() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        fake.suspendOnCall(2)
        let sink = Sink()
        let people = [person(1, frame: 1, time: 1.0), person(2, frame: 2, time: 2.0), person(3, frame: 3, time: 3.0)]
        let task = Task { @MainActor in _ = await run(people, provider: fake, sink: sink) }
        for _ in 0..<400 where fake.requests.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(fake.requests.count == 2, "setup: the second grab is in flight")
        let before = sink.ids
        task.cancel()
        await task.value
        #expect(fake.requests.count == 2, "no grab after the cancel")
        #expect(before == [1])
        #expect(sink.ids == before, "nothing delivered after the cancel (not even .failed)")
    }

    @Test func aTaskCancelledBeforeStartingMakesNoCalls() async {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let sink = Sink()
        let people = [person(1, frame: 1, time: 1.0), person(2, frame: 2, time: 2.0)]
        let task = Task { @MainActor in
            _ = try? await Task.sleep(for: .seconds(30))  // returns at once: already cancelled
            _ = await run(people, provider: fake, sink: sink)
        }
        task.cancel()
        await task.value
        #expect(fake.requests.isEmpty)
        #expect(sink.delivered.isEmpty)
    }

    // MARK: Full frame

    private func fullFrame(time: TimeInterval?) -> PersonPickerPresentation.FullFrame {
        .init(frameIndex: 4, time: time, people: [person(1, frame: 4, time: time)], focus: 1)
    }

    @Test func fullFrameUsesItsTimeAtTheFullFrameSize() async throws {
        let fake = FakeFrameImageProvider(width: 1280, height: 720)
        let img = await PersonCardLoader.loadFullFrame(fullFrame(time: 3.25), videoURL: url, provider: fake)
        #expect(fake.requests == [.init(playerTime: 3.25, url: url)])
        #expect(fake.maximumDimensions == [1280])
        let got = try #require(img)
        #expect(got.width == 1280 && got.height == 720, "returned whole, not cropped")
    }

    @Test func fullFrameWithNilTimeIsNilWithoutACall() async {
        let fake = FakeFrameImageProvider()
        let img = await PersonCardLoader.loadFullFrame(fullFrame(time: nil), videoURL: url, provider: fake)
        #expect(img == nil)
        #expect(fake.requests.isEmpty)
    }

    @Test func fullFrameErrorIsNil() async {
        let fake = FakeFrameImageProvider(error: FrameImageError.unreadable)
        let img = await PersonCardLoader.loadFullFrame(fullFrame(time: 1), videoURL: url, provider: fake)
        #expect(img == nil)
        #expect(fake.requests.count == 1)
    }
}
