import SwiftUI

/// The one transport that drives both videos (C18). Times (and marker times) are SHARED times.
/// Contract: Tests/SquatUITests/CompareViewTests.swift.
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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The thumb position while the user drags the scrubber, so late playhead updates cannot pull it back.
    @State private var dragValue: TimeInterval?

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

    var playPauseLabel: String { isPlaying ? Copy.pause : Copy.play }
    /// `duration` when finite and positive, else 0.
    var scrubberUpperBound: TimeInterval { duration.isFinite && duration > 0 ? duration : 0 }
    /// `time` clamped into `0...scrubberUpperBound` (0 when not finite).
    var scrubberValue: TimeInterval { clamped(time) }
    var isScrubberEnabled: Bool { isEnabled && scrubberUpperBound > 0 }

    private func clamped(_ time: TimeInterval) -> TimeInterval {
        time.isFinite ? min(max(time, 0), scrubberUpperBound) : 0
    }

    /// The visible row label of a side.
    func rowLabel(_ side: CompareSide) -> String {
        switch side {
        case .a: Copy.compareVideoA
        case .b: Copy.compareVideoB
        }
    }

    /// One per marker of that side, same order.
    func items(for side: CompareSide) -> [Item] {
        (side == .a ? markersA : markersB).map { marker in
            let time = clamped(marker.bottomTime)
            return Item(
                side: side, repNumber: marker.repNumber, symbol: OverlayFormatter.symbol(for: marker.kind),
                verdictText: OverlayFormatter.verdictText(for: marker.kind),
                accessibilityLabel: CompareAccessibilityFormatter.marker(
                    videoName: rowLabel(side), repNumber: marker.repNumber, time: ResultsFormatter.formatTime(time)),
                fraction: RepTimelineStrip.fraction(forPlayerTime: marker.bottomTime, duration: duration),
                time: time)
        }
    }

    /// A marker tap: `onSeek(item.time)` when enabled.
    func select(_ item: Item) {
        if isEnabled { onSeek(item.time) }
    }

    // MARK: Body

    private var displayedValue: TimeInterval { dragValue ?? scrubberValue }
    private var currentText: String { ResultsFormatter.formatTime(displayedValue) }
    private var durationText: String { ResultsFormatter.formatTime(scrubberUpperBound) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            scrubber
            Text(Copy.playbackTime(current: currentText, duration: durationText))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)  // the scrubber's value says the same
            markerRow(.a)
            markerRow(.b)
            buttons
        }
        .disabled(!isEnabled)
    }

    /// One control per line with its words at the accessibility text sizes, as in `PlaybackControls`. Below those,
    /// one row, or the overlay toggle on its own line when the row does not fit (narrow phone, larger text).
    @ViewBuilder private var buttons: some View {
        if PlaybackControls.usesVerticalLayout(dynamicTypeSize) {
            VStack(alignment: .leading, spacing: 12) {
                playPauseButton
                stepButton(.previous)
                stepButton(.next)
                overlayToggle
            }
            .labelStyle(.titleAndIcon)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    transportButtons
                    Spacer(minLength: 12)
                    overlayToggle.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) { transportButtons }
                    overlayToggle
                }
            }
            .labelStyle(.iconOnly)
        }
    }

    @ViewBuilder private var transportButtons: some View {
        stepButton(.previous)
        playPauseButton
        stepButton(.next)
    }

    private var scrubber: some View {
        Slider(
            value: Binding(
                get: { displayedValue },
                set: { value in
                    if dragValue != nil { dragValue = value }
                    onSeek(value)
                }),
            in: 0...(scrubberUpperBound > 0 ? scrubberUpperBound : 1)
        ) {
            Text(Copy.scrubber)
        } onEditingChanged: { editing in
            dragValue = editing ? scrubberValue : nil
            onScrubbingChanged(editing)
        }
        .labelsHidden()
        .frame(minHeight: Self.minimumTargetSize)
        .disabled(!isScrubberEnabled)
        .accessibilityLabel(Copy.scrubber)
        .accessibilityValue(Copy.playbackPosition(current: currentText, duration: durationText))
    }

    private func markerRow(_ side: CompareSide) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(rowLabel(side))
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)  // the strip and every marker say which video
            GeometryReader { geometry in
                ZStack {
                    Capsule()
                        .fill(.secondary.opacity(0.3))
                        .frame(height: 4)
                        .accessibilityHidden(true)
                    ForEach(items(for: side)) { item in
                        markerButton(item)
                            .position(
                                x: RepTimelineStrip.markerX(fraction: item.fraction, width: geometry.size.width),
                                y: geometry.size.height / 2)
                    }
                }
            }
            .frame(height: Self.minimumTargetSize)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Copy.compareLabelled(rowLabel(side), Copy.repMarkersLabel))
        }
    }

    private func markerButton(_ item: Item) -> some View {
        Button { select(item) } label: {
            Image(systemName: item.symbol)
                .font(.title3)
                .foregroundStyle(RepTimelineStrip.tint(forSymbol: item.symbol))
                .frame(width: Self.minimumTargetSize, height: Self.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)  // the symbol stays inside its 44 pt target
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityValue(item.verdictText)
    }

    private var playPauseButton: some View {
        controlButton(playPauseLabel, systemImage: isPlaying ? "pause.fill" : "play.fill", action: onPlayPause)
    }

    private func stepButton(_ direction: OverlayTimeline.Direction) -> some View {
        switch direction {
        case .previous:
            controlButton(Copy.previousFrame, systemImage: "backward.frame.fill") { onStep(.previous) }
        case .next:
            controlButton(Copy.nextFrame, systemImage: "forward.frame.fill") { onStep(.next) }
        }
    }

    private var overlayToggle: some View {
        Toggle(isOn: Binding(get: { isOverlayEnabled }, set: { _ in onToggleOverlay() })) {
            Text(Copy.overlayToggle)
        }
        .frame(minHeight: Self.minimumTargetSize)
    }

    private func controlButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(minWidth: Self.minimumTargetSize, minHeight: Self.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }
}
