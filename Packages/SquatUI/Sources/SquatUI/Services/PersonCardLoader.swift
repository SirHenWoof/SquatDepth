import CoreGraphics
import Foundation
import SquatPipeline

/// Loads the cropped card image for each picker person (picker cards, T4).
/// Contract: Tests/SquatUITests/PersonCardLoaderTests.swift.
///
/// - Each distinct `card.frameIndex` is grabbed once, at `cardMaximumDimension`, in presentation order; every card on
///   that frame is cropped from the one grab.
/// - Each crop is redrawn into its own 8-bit sRGB bitmap (`CGImage.cropping(to:)` would keep the whole parent frame
///   alive), and the full frame is released before the next grab, so at most one full frame is held at a time.
/// - Failures are per card: no card, nil time, nil box, an unusable crop rect or a provider error give `.failed`.
/// - Cancellation is checked before every grab and every delivery; nothing is delivered after a cancel.
enum PersonCardLoader {
    static let cardMaximumDimension = 2560
    /// Long-side cap for the on-demand full frame: the provider's own default (1280), not a second copy of it.
    static let fullFrameMaximumDimension = Int(LiveFrameImageProvider.maximumDimension)

    enum CardImage {
        case loaded(CGImage)
        case failed
    }

    /// Delivery order is NOT guaranteed to be presentation order: everyone on a shared frame is delivered together,
    /// right after the first of them (people 1 and 3 on one frame deliver 1, 3, 2). Consumers must key by `TrackID`.
    static func loadCards(
        for people: [PersonPickerPresentation.Person], videoURL: URL, provider: any FrameImageProviding,
        onEach: @MainActor (TrackID, CardImage) -> Void
    ) async {
        // People that share a frame, keyed by frame index (only cards that can be grabbed).
        var groups: [Int: [PersonPickerPresentation.Person]] = [:]
        for person in people {
            guard let card = person.card, card.time != nil else { continue }
            groups[card.frameIndex, default: []].append(person)
        }
        var grabbed: Set<Int> = []
        // Walk people in presentation order. A person whose frame was already grabbed was delivered with it.
        for person in people {
            guard let card = person.card, let time = card.time else {
                if Task.isCancelled { return }
                await onEach(person.id, .failed)
                continue
            }
            guard grabbed.insert(card.frameIndex).inserted else { continue }
            let group = groups[card.frameIndex] ?? [person]
            if Task.isCancelled { return }
            let results: [(TrackID, CardImage)]
            do {
                let frame = try await provider.image(at: time, in: videoURL, maximumDimension: cardMaximumDimension)
                results = group.map { ($0.id, crop(frame, box: $0.card?.box)) }
                // `frame` goes out of scope here: only the crops survive.
            } catch {
                if Task.isCancelled { return }
                results = group.map { ($0.id, .failed) }
            }
            for (id, image) in results {
                if Task.isCancelled { return }
                await onEach(id, image)
            }
        }
    }

    /// One grab of the whole frame at `frame.time` at 1280; nil for a nil time, an error or a cancel.
    static func loadFullFrame(
        _ frame: PersonPickerPresentation.FullFrame, videoURL: URL, provider: any FrameImageProviding
    ) async -> CGImage? {
        guard let time = frame.time, !Task.isCancelled else { return nil }
        let image = try? await provider.image(at: time, in: videoURL, maximumDimension: fullFrameMaximumDimension)
        return Task.isCancelled ? nil : image
    }

    /// Crops `box` out of `image` (at its actual pixel size) into a fresh bitmap of exactly the rect's size.
    static func crop(_ image: CGImage, box: NormalizedBox?) -> CardImage {
        guard let box,
              let rect = PersonCardCrop.rect(
                forBox: box, imageSize: CGSize(width: image.width, height: image.height)),
              rect.width >= 1, rect.height >= 1
        else { return .failed }
        let w = Int(rect.width), h = Int(rect.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .failed }
        // `rect` has a top-left origin; CGContext is bottom-left. Place the full image so the rect fills the context.
        let drawRect = CGRect(
            x: -rect.minX, y: rect.maxY - CGFloat(image.height), width: CGFloat(image.width),
            height: CGFloat(image.height))
        ctx.interpolationQuality = .none
        ctx.draw(image, in: drawRect)
        guard let out = ctx.makeImage() else { return .failed }
        return .loaded(out)
    }
}
