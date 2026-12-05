import AVFoundation
import SwiftUI

#if os(iOS)
import UIKit

/// Hosts an `AVPlayerLayer` (`.resizeAspect`) for `player` (D3: AVFoundation, no AVKit) and reports the
/// layer's `videoRect` (in this view's coordinates) through `onVideoRectChange` whenever it changes.
/// `videoRect` is not documented as KVO-observable, so the rect is re-read on every layout, whenever the
/// layer's `isReadyForDisplay` changes (documented KVO-observable; flips when the item's first frame, and so its
/// presentation size, is known), and on `videoRect` KVO where the system happens to post it.
/// `player == nil` (fake players in tests/previews): an empty black view.
///
/// Reports are delivered on the main actor, deferred to the next main-queue turn (never during a SwiftUI
/// update) and only when the rect actually changed. The rect is in the layer's coordinates, which are the
/// view's own (the layer IS the view's backing layer), so an overlay laid out with the same frame can use it
/// as is. Until the item's first frame is ready the layer reports `.zero`; callers fall back to a computed rect.
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer?
    var onVideoRectChange: (CGRect) -> Void

    init(player: AVPlayer?, onVideoRectChange: @escaping (CGRect) -> Void = { _ in }) {
        self.player = player
        self.onVideoRectChange = onVideoRectChange
    }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.onVideoRectChange = onVideoRectChange
        view.player = player
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        view.onVideoRectChange = onVideoRectChange
        if view.player !== player { view.player = player }
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: ()) {
        view.onVideoRectChange = nil
        view.player = nil
    }
}

/// A `UIView` backed by an `AVPlayerLayer` that reports the layer's `videoRect`.
final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var onVideoRectChange: ((CGRect) -> Void)?

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    /// The backing layer: always an AVPlayerLayer because of `layerClass`; the detached fallback only keeps
    /// this free of a force cast.
    private var playerLayer: AVPlayerLayer {
        (layer as? AVPlayerLayer) ?? fallbackLayer
    }
    private lazy var fallbackLayer = AVPlayerLayer()

    private var videoRectObservation: NSKeyValueObservation?
    private var readyForDisplayObservation: NSKeyValueObservation?
    private var lastReported: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
        isAccessibilityElement = false
        // KVO may fire on any thread: only hop to the main actor there; the rect is re-read on the main actor.
        videoRectObservation = playerLayer.observe(
            \.videoRect, options: [.initial, .new]
        ) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.rereadVideoRect() }
        }
        readyForDisplayObservation = playerLayer.observe(
            \.isReadyForDisplay, options: [.initial, .new]
        ) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.rereadVideoRect() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        scheduleReport(playerLayer.videoRect)
    }

    /// Defers the callback to the next main-queue turn so SwiftUI state is never mutated mid-update.
    private func scheduleReport(_ rect: CGRect) {
        Task { @MainActor [weak self] in self?.report(rect) }
    }

    /// Reads the layer's current `videoRect` (on the main actor) and reports it if it changed.
    private func rereadVideoRect() {
        report(playerLayer.videoRect)
    }

    private func report(_ rect: CGRect) {
        guard rect != lastReported else { return }
        lastReported = rect
        onVideoRectChange?(rect)
    }
}
#else

/// macOS build (only so `swift test` runs): a black placeholder. `ImageRenderer` cannot render an
/// `AVPlayerLayer` anyway; the overlay pixel tests render `OverlayCanvas` directly. Never reports a rect
/// (the section falls back to `OverlayGeometry.videoRect(contentAspect:in:)`).
struct PlayerSurface: View {
    let player: AVPlayer?
    var onVideoRectChange: (CGRect) -> Void

    init(player: AVPlayer?, onVideoRectChange: @escaping (CGRect) -> Void = { _ in }) {
        self.player = player
        self.onVideoRectChange = onVideoRectChange
    }

    var body: some View { Color.black }
}
#endif
