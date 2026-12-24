import SwiftUI

/// The one transport that drives both videos (C18). Times (and marker times) are SHARED times.
/// Contract: Tests/SquatUITests/CompareViewTests.swift. COMPILE-ONLY STUB.
///
/// - Two marker rows labelled "Video A" and "Video B"; marker shapes are `OverlayFormatter.symbol(for:)`.
///   Each marker is its own 44 pt button: label `CompareAccessibilityFormatter.marker`, value the verdict text.
/// - `!isEnabled` disables everything. An unusable duration (0, negative, not finite) disables the scrubber.
struct CompareTransportBar: View {
    struct Item: Sendable, Equatable, Identifiable {
        var side: CompareSide
        var repNumber: Int
        var symbol: String
        var verdictText: String
        var accessibilityLabel: String
        /// 0...1 over the strip (`RepTimelineStrip.fraction`).
        var fraction: Double
        /// Where a tap seeks: the marker's time clamped into `0...scrubberUpperBound`.
        var time: TimeInterval
        var id: String { "\(side)-\(repNumber)" }  // copy-ok
    }

    static let minimumTargetSize: CGFloat = CompareLayout.minimumTarget

    let isPlaying: Bool
    let time: TimeInterval
    let duration: TimeInterval
    let markersA: [RepMarker]
    let markersB: [RepMarker]
    let isEnabled: Bool
    let isOverlayEnabled: Bool
    var onPlayPause: () -> Void
    var onSeek: (TimeInterval) -> Void
    var onScrubbingChanged: (Bool) -> Void
    var onStep: (OverlayTimeline.Direction) -> Void
    var onToggleOverlay: () -> Void

    init(
        isPlaying: Bool, time: TimeInterval, duration: TimeInterval, markersA: [RepMarker], markersB: [RepMarker],
        isEnabled: Bool, isOverlayEnabled: Bool, onPlayPause: @escaping () -> Void,
        onSeek: @escaping (TimeInterval) -> Void, onScrubbingChanged: @escaping (Bool) -> Void,
        onStep: @escaping (OverlayTimeline.Direction) -> Void, onToggleOverlay: @escaping () -> Void
    ) {
        self.isPlaying = isPlaying
        self.time = time
        self.duration = duration
        self.markersA = markersA
        self.markersB = markersB
        self.isEnabled = isEnabled
        self.isOverlayEnabled = isOverlayEnabled
        self.onPlayPause = onPlayPause
        self.onSeek = onSeek
        self.onScrubbingChanged = onScrubbingChanged
        self.onStep = onStep
        self.onToggleOverlay = onToggleOverlay
    }

    var playPauseLabel: String { "" }
    /// `duration` when finite and positive, else 0.
    var scrubberUpperBound: TimeInterval { 0 }
    /// `time` clamped into `0...scrubberUpperBound` (0 when not finite).
    var scrubberValue: TimeInterval { 0 }
    var isScrubberEnabled: Bool { false }
    /// The visible row label of a side.
    func rowLabel(_ side: CompareSide) -> String { "" }
    /// One per marker of that side, same order.
    func items(for side: CompareSide) -> [Item] { [] }
    /// A marker tap: `onSeek(item.time)` when enabled.
    func select(_ item: Item) {}

    var body: some View { EmptyView() }
}
