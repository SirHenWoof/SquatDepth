import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import SquatUI

// Compare, task E3 (C17): the compact video pane. What the layer itself draws is iOS only (device check);
// on macOS `PlayerSurface` is a black placeholder, so these render the box, the chips and the overlay.

@MainActor
@Suite("Compare video pane", .timeLimit(.minutes(1)))
struct CompareVideoPaneTests {
    private func pane(
        _ model: PlaybackModel, name: String = "Video A", holding: String? = nil, aspect: Double = 9.0 / 16.0
    ) -> CompareVideoPane {
        CompareVideoPane(
            playback: model, name: name, holdingText: holding, accessibilityLabel: "Video A, pane",
            topOfKneeOffset: 0, contentAspect: aspect)
    }

    /// RGBA8 bytes of the pane rendered at exactly the proposed size (no `.frame`: the pane must fill it).
    private func render(
        _ view: CompareVideoPane, width: CGFloat = 180, height: CGFloat = 320
    ) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: width, height: height)
        renderer.scale = 1
        let image = try #require(renderer.cgImage, "the pane must render something")
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, bytes)
    }

    @Test func contentIsLoadingBeforeTheVideoIsReady() async throws {
        #expect(pane(try await PlaybackRig.model(.idle)).content == .loading)
        let probe = BuildProbe(.mismatch)
        probe.gate(call: 0)
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        #expect(pane(model).content == .loading)
        probe.open(call: 0)
        await model.waitForPendingBuild()
    }

    @Test func contentIsUnavailableWithTheCopyText() async throws {
        let model = try await PlaybackRig.model(.unavailable)
        #expect(pane(model).content == .unavailable(message: Copy.videoUnavailable))
    }

    @Test func contentIsTheVideoWithTheOverlayWhenThereIsOne() async throws {
        let (plain, plainFile) = try await PlaybackRig.ready(.mismatch)
        defer { removeVideoFile(plainFile) }
        #expect(pane(plain).content == .video(showsOverlay: false))

        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        #expect(pane(model).content == .video(showsOverlay: true))
        model.toggleOverlay()
        #expect(pane(model).content == .video(showsOverlay: false))
        model.toggleOverlay()
        model.replaceSession(Fixtures.session(url: file))
        #expect(pane(model).content == .video(showsOverlay: false), "rebuilding keeps the video")
        await model.waitForPendingBuild()
    }

    @Test func rendersAtTheSizeItsParentGivesInEveryState() async throws {
        let (ready, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let models = [try await PlaybackRig.model(.idle), try await PlaybackRig.model(.unavailable), ready]
        for model in models {
            for (width, height) in [(180.0, 320.0), (320.0, 180.0)] {
                for aspect in [9.0 / 16.0, 16.0 / 9.0, 0, .nan] {
                    let image = try render(pane(model, aspect: aspect), width: width, height: height)
                    #expect(image.width == Int(width) && image.height == Int(height), "\(model.state), aspect \(aspect)")
                }
            }
        }
    }

    @Test func theVideoSitsInABlackBox() async throws {
        let (model, file) = try await PlaybackRig.ready(.mismatch)
        defer { removeVideoFile(file) }
        let image = try render(pane(model, aspect: 16.0 / 9.0))
        // Left middle: inside the box, away from the chips and outside the letterboxed video.
        let i = (60 * image.width + 4) * 4
        #expect(image.bytes[i] < 10 && image.bytes[i + 1] < 10 && image.bytes[i + 2] < 10, "black")
        #expect(image.bytes[i + 3] == 255, "opaque")
    }

    @Test func theNameAndTheHoldingChipAreVisible() async throws {
        let (model, file) = try await PlaybackRig.ready(.mismatch)
        defer { removeVideoFile(file) }
        let a = try render(pane(model, name: "Video A"))
        let b = try render(pane(model, name: "Video B"))
        #expect(a.bytes != b.bytes, "the name is drawn as text")
        let held = try render(pane(model, name: "Video A", holding: "Holding last frame"))
        #expect(held.bytes != a.bytes, "the holding chip is drawn")
    }

    @Test func theOverlayIsDrawnOnlyWhenItIsShown() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let shown = try render(pane(model))
        model.toggleOverlay()
        let hidden = try render(pane(model))
        #expect(shown.bytes != hidden.bytes, "skeleton and depth line through OverlayCanvas")
    }

    /// `CopyLintTests` does not scan Compare/; the pane takes every string from its caller or `Copy`.
    @Test func thePaneHasNoHardCodedText() throws {
        let file = CopyLintTests.sources.appendingPathComponent("Compare/CompareVideoPane.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let found = text.components(separatedBy: "\n").flatMap { CopyLintTests.proseLiterals(in: $0) }
        #expect(found.isEmpty, "\(found)")
    }
}
