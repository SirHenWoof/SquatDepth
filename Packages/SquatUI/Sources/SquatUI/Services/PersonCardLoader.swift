import CoreGraphics
import Foundation
import SquatPipeline

/// Loads the cropped card image for each picker person (picker cards, T4). STUBS: not implemented yet.
/// Contract: Tests/SquatUITests/PersonCardLoaderTests.swift.
enum PersonCardLoader {
    static let cardMaximumDimension = 2560

    enum CardImage {
        case loaded(CGImage)
        case failed
    }

    /// STUB: delivers nothing and makes no provider call.
    static func loadCards(
        for people: [PersonPickerPresentation.Person], videoURL: URL, provider: any FrameImageProviding,
        onEach: @MainActor (TrackID, CardImage) -> Void
    ) async {}

    /// STUB: returns nil.
    static func loadFullFrame(
        _ frame: PersonPickerPresentation.FullFrame, videoURL: URL, provider: any FrameImageProviding
    ) async -> CGImage? { nil }
}
