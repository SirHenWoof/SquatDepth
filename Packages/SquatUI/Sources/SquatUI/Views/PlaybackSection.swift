import AVFoundation
import SwiftUI

/// The inline player at the top of Results (D10): `PlayerSurface` + `OverlayCanvas` (via
/// `TimelineView(.animation(minimumInterval: 1/60, paused: !isPlaying))` reading the player's current
/// time) + `RepTimelineStrip` + `PlaybackControls`, plus the legend below.
///
/// Contract (pinned by PlaybackViewContractTests):
/// - `content`: `.idle`/`.loading` -> `.loading`; `.unavailable` -> `.unavailable(message:)` with the
///   "Video unavailable" text from `Copy` (results stay below); `.ready(nil)` -> `.video(showsOverlay: false)`
///   (plain video, toggle disabled); `.ready(t)` -> `.video(showsOverlay: playback.isOverlayEnabled)`;
///   `.rebuilding` (P9, a person change over a video already showing) -> `.video(showsOverlay: false)`: the video
///   stays visible, the controls stay, and seeking is off (`canSeek`) until the new overlay lands.
/// - `overlayPresentation`: `OverlayFormatter.present(t, topOfKneeOffset:)` in `.ready(t)` with `t.markers`
///   replaced by `playback.displayMarkers` (T5: the strip and its VoiceOver labels use DISPLAY times), else nil.
/// - `stripDuration == playback.duration ?? 0` (display duration). `controls(for:allowsScopeSwitch:)` is the
///   `PlaybackControls` the section renders: scope, `canShowFullVideo` (false when `!allowsScopeSwitch`, i.e.
///   history), `canSeek`; its scope button calls `playback.setScope` with the other scope.
/// - `legend`: `overlayPresentation?.legend` only while the overlay is shown, else nil.
/// - `viewCaveat`: `overlayPresentation?.viewCaveat` only while the overlay is shown, else nil (front/rear
///   view; independent of `topOfKneeOffset`). Shown under the legend as symbol + text, its own accessible
///   element (read once).
/// - The canvas draws `t.frame(atPlayerTime:)` into the surface's reported `videoRect`, falling back to
///   `OverlayGeometry.videoRect(contentAspect:in:)` before the layer reports one. Strip markers come from
///   `overlayPresentation.markers` and call `playback.jump(toRep:)`.
/// - Timing (D10): only the overlay layer re-renders per display frame (`TimelineView(.animation)`, paused
///   while the player is paused); the controls read `playback.currentTime` (~10 Hz while playing) in their
///   own subview, so the section body itself does not re-render while playing.
/// - Reduce Motion: no animated transitions between loading / video / unavailable.
struct PlaybackSection: View {
    enum Content: Sendable, Equatable {
        case loading
        case unavailable(message: String)
        case video(showsOverlay: Bool)
    }

    let playback: PlaybackModel
    /// `session.analyzerConfiguration.topOfKneeOffset` (chooses the knee-line label and legend).
    let topOfKneeOffset: Double
    /// Upright width / height of the analysed image (`session.candidates.imageAspectRatio`).
    let contentAspect: Double
    /// T5: false (history detail) never offers the scope button.
    let allowsScopeSwitch: Bool

    init(playback: PlaybackModel, topOfKneeOffset: Double, contentAspect: Double, allowsScopeSwitch: Bool = true) {
        self.allowsScopeSwitch = allowsScopeSwitch
        self.playback = playback
        self.topOfKneeOffset = topOfKneeOffset
        self.contentAspect = contentAspect
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the player layer actually draws the video (reported by `PlayerSurface`); nil until it reports.
    @State private var reportedVideoRect: CGRect?

    var content: Content {
        switch playback.state {
        case .idle, .loading: .loading
        case .unavailable: .unavailable(message: Copy.videoUnavailable)
        case .ready(nil), .rebuilding: .video(showsOverlay: false)
        case .ready: .video(showsOverlay: playback.isOverlayEnabled)
        }
    }

    /// P9: `playback.canSeek` (the scrubber is disabled while the overlay rebuilds). Contract: PlaybackRebuildTests.
    var canSeek: Bool { playback.canSeek }

    /// The timeline presented with its markers on the DISPLAY timeline (`playback.displayMarkers`: a trimmed
    /// clip's markers move left by the cut gaps; a marker outside the saved video is dropped). The frames are
    /// untouched (they stay in source time; the canvas looks them up through `playback.overlayTime()`).
    var overlayPresentation: OverlayPresentation? {
        guard var timeline else { return nil }
        timeline.markers = playback.displayMarkers
        return OverlayFormatter.present(timeline, topOfKneeOffset: topOfKneeOffset)
    }

    /// The strip's duration: the DISPLAY duration (the trimmed timeline's length in the trimmed scope).
    var stripDuration: TimeInterval { playback.duration ?? 0 }

    /// The controls for `playback` (the same view model `ControlsHost` renders). `allowsScopeSwitch == false`
    /// (history) never shows the scope button.
    static func controls(
        for playback: PlaybackModel, allowsScopeSwitch: Bool = true,
        onPlayPause: @escaping () -> Void = {}, onSeek: @escaping (TimeInterval) -> Void = { _ in },
        onStep: @escaping (OverlayTimeline.Direction) -> Void = { _ in }, onToggleOverlay: @escaping () -> Void = {},
        onToggleScope: @escaping () -> Void = {}, onScrubbingChanged: @escaping (Bool) -> Void = { _ in }
    ) -> PlaybackControls {
        PlaybackControls(
            isPlaying: playback.isPlaying, currentTime: playback.currentTime, duration: playback.duration ?? 0,
            canStepFrames: playback.canJumpToReps, isOverlayAvailable: playback.canJumpToReps,
            isOverlayEnabled: playback.isOverlayEnabled, canSeek: playback.canSeek,
            scope: playback.scope, canShowFullVideo: allowsScopeSwitch && playback.canShowFullVideo,
            onToggleScope: onToggleScope, onPlayPause: onPlayPause, onSeek: onSeek, onStep: onStep,
            onToggleOverlay: onToggleOverlay, onScrubbingChanged: onScrubbingChanged)
    }

    var legend: String? {
        content == .video(showsOverlay: true) ? overlayPresentation?.legend : nil
    }

    var viewCaveat: String? {
        content == .video(showsOverlay: true) ? overlayPresentation?.viewCaveat : nil
    }

    private var timeline: OverlayTimeline? {
        if case .ready(let t?) = playback.state { t } else { nil }
    }

    /// `contentAspect` when usable, else 16:9 (only shapes the box; the layer itself letterboxes correctly).
    private var boxAspect: Double {
        contentAspect.isFinite && contentAspect > 0 ? contentAspect : 16.0 / 9.0
    }

    /// The real AVPlayer behind the model (nil for fakes and the macOS no-op player: black placeholder).
    private var avPlayer: AVPlayer? { (playback.player as? AVPlayerAdapter)?.player }

    var body: some View {
        let content = content
        let presentation = overlayPresentation
        VStack(alignment: .leading, spacing: 8) {
            switch content {
            case .loading:
                videoBox {
                    ProgressView {
                        Text(Copy.loadingVideo)
                    }
                    .tint(.white)
                    .foregroundStyle(.white)
                }
            case .unavailable(let message):
                videoBox {
                    Label(message, systemImage: "video.slash")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding()
                }
                .accessibilityElement(children: .combine)
            case .video(let showsOverlay):
                videoBox { videoLayers(showsOverlay: showsOverlay, presentation: presentation) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Copy.videoAreaLabel)
                if let presentation, !presentation.markers.isEmpty {
                    RepTimelineStrip(markers: presentation.markers, duration: stripDuration) { rep in
                        playback.jump(toRep: rep)
                    }
                }
                ControlsHost(playback: playback, allowsScopeSwitch: allowsScopeSwitch)
                if let legend {
                    Text(legend)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let viewCaveat {
                    // One element: VoiceOver reads the text once (the symbol is decorative).
                    Label(viewCaveat, systemImage: Copy.symbolViewCaveat)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(viewCaveat)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: content)
    }

    /// A full-width black box with the video's aspect, its height capped so a portrait clip leaves room for
    /// the results below (the player layer then pillarboxes inside it).
    private func videoBox(@ViewBuilder _ inner: () -> some View) -> some View {
        VideoBoxLayout(aspect: boxAspect, maximumHeight: Self.maximumVideoHeight) {
            ZStack { inner() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func videoLayers(showsOverlay: Bool, presentation: OverlayPresentation?) -> some View {
        GeometryReader { geometry in
            ZStack {
                PlayerSurface(player: avPlayer) { rect in reportedVideoRect = rect }
                if showsOverlay, let timeline, let presentation {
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

    private static let maximumVideoHeight: CGFloat = 480
}

/// Sizes its content to the proposed width (or `maximumHeight * aspect` without one) and
/// `min(width / aspect, maximumHeight, proposed height)`, then gives the content exactly that size.
struct VideoBoxLayout: Layout {
    let aspect: Double
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let a = CGFloat(aspect)
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? maximumHeight * a
        var height = min(width / a, maximumHeight)
        if let proposed = proposal.height, proposed.isFinite, proposed > 0 { height = min(height, proposed) }
        return CGSize(width: width, height: max(height, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The overlay, re-drawn every display frame while playing (D10). While paused it draws the seek target /
/// pause time, so a seek or frame step shows its frame at once. Also used by `CompareVideoPane`.
struct OverlayLayer: View {
    let playback: PlaybackModel
    let timeline: OverlayTimeline
    let presentation: OverlayPresentation
    let videoRect: CGRect

    var body: some View {
        let isPlaying = playback.isPlaying
        // Read in the body (observed), not only inside the TimelineView closure: a seek or frame step while
        // paused must redraw at once even though the timeline is paused. Not read while playing, so the
        // ~10 Hz readout updates do not re-render this view. `overlayTime()` reads `currentTime` while paused (so
        // this stays observed) and maps the display playhead to the source time of a trimmed timeline (T3).
        let pausedTime: TimeInterval? = isPlaying ? nil : playback.overlayTime()
        // Capped at 60 Hz: the analysed frames are at most 60 fps, so a 120 Hz display gains nothing.
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { _ in
            OverlayCanvas(
                frame: (pausedTime ?? playback.overlayTime()).flatMap(timeline.frame(atPlayerTime:)),
                presentation: presentation, videoRect: videoRect)
        }
    }
}

/// The controls in their own view so the ~10 Hz `currentTime` updates re-render only them.
private struct ControlsHost: View {
    let playback: PlaybackModel
    let allowsScopeSwitch: Bool

    var body: some View {
        PlaybackSection.controls(
            for: playback, allowsScopeSwitch: allowsScopeSwitch,
            onPlayPause: { playback.isPlaying ? playback.pause() : playback.play() },
            onSeek: { playback.seek(toPlayerTime: $0) },
            onStep: { playback.step($0) },
            onToggleOverlay: { playback.toggleOverlay() },
            onToggleScope: { playback.setScope(playback.scope == .trimmed ? .full : .trimmed) },
            onScrubbingChanged: { $0 ? playback.beginScrubbing() : playback.endScrubbing() })
    }
}
