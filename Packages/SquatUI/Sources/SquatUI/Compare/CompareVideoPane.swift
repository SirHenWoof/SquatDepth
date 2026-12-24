import AVFoundation
import SwiftUI

/// One side of the comparison (C17): a compact video with skeleton and depth line that fills the frame its
/// parent gives it. Contract: Tests/SquatUITests/CompareVideoPaneTests.swift.
///
/// - Content and overlay follow the same rules as `PlaybackSection` (it is asked for both), without its strip,
///   controls, legend and view caveat: those belong to the compare screen.
/// - The name and the holding chip sit at the bottom: the canvas puts its own chip (nothing measured, or not
///   analysed) at the top.
/// - One accessibility element. Its label comes from the caller, which says which video it is, that it is holding
///   and that it is unavailable; the pane adds only the loading state, as the value.
struct CompareVideoPane: View {
    let playback: PlaybackModel
    /// Visible side name.
    let name: String
    /// Chip shown while this side holds its first or last frame; nil otherwise.
    let holdingText: String?
    /// The label of the pane's single accessibility element.
    let accessibilityLabel: String
    let topOfKneeOffset: Double
    let contentAspect: Double

    /// Where the player layer actually draws the video (reported by `PlayerSurface`); nil until it reports.
    @State private var reportedVideoRect: CGRect?

    init(
        playback: PlaybackModel, name: String, holdingText: String?, accessibilityLabel: String,
        topOfKneeOffset: Double, contentAspect: Double
    ) {
        self.playback = playback
        self.name = name
        self.holdingText = holdingText
        self.accessibilityLabel = accessibilityLabel
        self.topOfKneeOffset = topOfKneeOffset
        self.contentAspect = contentAspect
    }

    var content: PlaybackSection.Content { section.content }

    /// Never rendered: the single-video rules for this playback (content, presented overlay).
    private var section: PlaybackSection {
        PlaybackSection(playback: playback, topOfKneeOffset: topOfKneeOffset, contentAspect: contentAspect)
    }

    var body: some View {
        let content = content
        ZStack {
            Color.black
            switch content {
            case .loading:
                ProgressView {
                    Text(Copy.loadingVideo)
                }
                .tint(.white)
                .modifier(PaneMessage())
            case .unavailable(let message):
                Label(message, systemImage: "video.slash")
                    .modifier(PaneMessage())
            case .video(let showsOverlay):
                videoLayers(showsOverlay: showsOverlay)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) { chips }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(content == .loading ? Copy.loadingVideo : "")
    }

    private var chips: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let holdingText { chip(holdingText) }
            chip(name)
        }
        .padding(8)
        // Capped: the pane is small and the video under the chips must stay visible.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(OverlayCanvas.Palette.chipText.color)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(OverlayCanvas.Palette.chipBackground.color, in: RoundedRectangle(cornerRadius: 6))
    }

    private func videoLayers(showsOverlay: Bool) -> some View {
        GeometryReader { geometry in
            ZStack {
                PlayerSurface(player: (playback.player as? AVPlayerAdapter)?.player) { reportedVideoRect = $0 }
                if showsOverlay, case .ready(let timeline?) = playback.state,
                   let presentation = section.overlayPresentation {
                    OverlayLayer(
                        playback: playback, timeline: timeline, presentation: presentation,
                        videoRect: videoRect(in: geometry.size))
                }
            }
        }
    }

    /// The layer's reported rect once it has one, else the aspect-fit rect for the analysed image.
    private func videoRect(in size: CGSize) -> CGRect {
        if let reported = reportedVideoRect, reported.width > 0, reported.height > 0 { return reported }
        return OverlayGeometry.videoRect(contentAspect: contentAspect, in: size) ?? .zero
    }
}

/// White text that shrinks rather than overflows a narrow pane (the loading and unavailable states).
private struct PaneMessage: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.5)
            .padding(8)
    }
}
