import SwiftUI

/// Custom playback controls (D3: no AVKit; D10).
///
/// Contract (pinned by PlaybackViewContractTests):
/// - `visibleControls`: always `.playPause`, `.scrubber`, `.overlayToggle`; `.previousFrame` and
///   `.nextFrame` ONLY when `canStepFrames` (== `PlaybackModel.canJumpToReps`); hidden, not disabled.
/// - `isOverlayToggleEnabled == isOverlayAvailable` (a timeline exists); the toggle is shown but disabled
///   for plain video (mismatch / ambiguous / no subject). Its on-state is `isOverlayEnabled`.
/// - Labels (all from `Copy`, non-empty, never literals in this file): `playPauseLabel` is the "play" text
///   when `!isPlaying` and a DIFFERENT "pause" text when playing; `previousFrameLabel` != `nextFrameLabel`;
///   `scrubberLabel`; `overlayToggleLabel` (one fixed label; the toggle's value says on/off).
/// - The scrubber is an adjustable `Slider` over `0...max(duration, 0)` (VoiceOver increment/decrement),
///   calling `onSeek(playerTime)`; play/pause calls `onPlayPause`, the step buttons `onStep(.previous/.next)`,
///   the toggle `onToggleOverlay`. Vertical layout at the largest Dynamic Type sizes.
/// - Dragging the scrubber: `onScrubbingChanged(true)` when the drag starts and `(false)` when it ends
///   (`PlaybackModel` pauses for the drag and resumes afterwards if it was playing); every value during the
///   drag is still passed to `onSeek` (zero-tolerance seeks). While dragging, the thumb and readout show the
///   drag position rather than `currentTime`, so late playhead updates cannot pull the thumb back.
/// - The scrubber's accessibility value is "<current> of <duration>" (`Copy.playbackPosition`); a visible
///   readout shows the same times. With no usable duration (0, negative, NaN) the scrubber is disabled.
/// - P9: `isScrubberEnabled == canSeek && usable duration`; while `!canSeek` (the overlay is rebuilding after a
///   person change) the scrubber and play/pause stay visible but disabled (the model ignores them meanwhile).
/// - T5 scope button (TrimmedPlaybackViewTests): `.scopeToggle` is in `visibleControls` iff `showsScopeButton`
///   (== `canShowFullVideo`, false in history), after the overlay toggle (`rowOrder`; also in the accessibility
///   VStack). At the compact sizes it has its own full-width line below the transport row
///   (`compactButtonLines`); untrimmed clips keep today's single row. Enabled iff `canSeek`. Label "Show full video" (trimmed) / "Show analysed part" (full), a hint per
///   scope, a value naming the current scope; a tap calls `onToggleScope` and posts
///   `scopeAnnouncement(switchingTo:)`. Hit target `minimumTargetSize` (44 pt); vertical layout iff
///   `usesVerticalLayout(dynamicTypeSize)` (accessibility sizes). Times are DISPLAY times (the trimmed timeline).
/// - `currentTime` comes from `PlaybackModel.currentTime` (~10 Hz while playing, immediate on seeks), so these
///   controls do not re-render every display frame.
struct PlaybackControls: View {
    enum Control: Sendable, Hashable, CaseIterable {
        case playPause, scrubber, previousFrame, nextFrame, overlayToggle, scopeToggle
    }

    let isPlaying: Bool
    /// Current PLAYER time in seconds.
    let currentTime: TimeInterval
    /// Clip duration in seconds (PLAYER timeline).
    let duration: TimeInterval
    /// `PlaybackModel.canJumpToReps`: analysed frames exist to step between.
    let canStepFrames: Bool
    /// An overlay timeline exists (`.ready(non-nil)`).
    let isOverlayAvailable: Bool
    let isOverlayEnabled: Bool
    /// P9: `PlaybackModel.canSeek`; false disables the scrubber (overlay rebuilding). Contract: PlaybackRebuildTests.
    var canSeek: Bool = true
    /// T5: the current playback scope and whether the clip was trimmed (`PlaybackModel.scope` / `canShowFullVideo`).
    var scope: PlaybackModel.Scope = .trimmed
    var canShowFullVideo: Bool = false
    var onToggleScope: () -> Void = {}
    var onPlayPause: () -> Void
    var onSeek: (TimeInterval) -> Void
    var onStep: (OverlayTimeline.Direction) -> Void
    var onToggleOverlay: () -> Void
    var onScrubbingChanged: (Bool) -> Void

    init(
        isPlaying: Bool, currentTime: TimeInterval, duration: TimeInterval, canStepFrames: Bool,
        isOverlayAvailable: Bool, isOverlayEnabled: Bool, canSeek: Bool = true,
        scope: PlaybackModel.Scope = .trimmed, canShowFullVideo: Bool = false, onToggleScope: @escaping () -> Void = {},
        onPlayPause: @escaping () -> Void = {}, onSeek: @escaping (TimeInterval) -> Void = { _ in },
        onStep: @escaping (OverlayTimeline.Direction) -> Void = { _ in }, onToggleOverlay: @escaping () -> Void = {},
        onScrubbingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = duration
        self.canStepFrames = canStepFrames
        self.isOverlayAvailable = isOverlayAvailable
        self.isOverlayEnabled = isOverlayEnabled
        self.canSeek = canSeek
        self.scope = scope
        self.canShowFullVideo = canShowFullVideo
        self.onToggleScope = onToggleScope
        self.onPlayPause = onPlayPause
        self.onSeek = onSeek
        self.onStep = onStep
        self.onToggleOverlay = onToggleOverlay
        self.onScrubbingChanged = onScrubbingChanged
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The thumb position while the user drags the scrubber; nil otherwise.
    @State private var dragValue: TimeInterval?

    /// Listed explicitly (not `Control.allCases`): `.scopeToggle` only when `showsScopeButton`.
    var visibleControls: Set<Control> {
        var controls: Set<Control> = [.playPause, .scrubber, .overlayToggle]
        if canStepFrames { controls.formUnion([.previousFrame, .nextFrame]) }
        if showsScopeButton { controls.insert(.scopeToggle) }
        return controls
    }
    var isOverlayToggleEnabled: Bool { isOverlayAvailable }

    // MARK: Scope button (T5; contract: TrimmedPlaybackViewTests)

    /// Minimum hit target (HIG: 44 pt) of the buttons in the row, the scope button included.
    static let minimumTargetSize: CGFloat = 44
    /// One control per line at the accessibility text sizes (what `body` does).
    static func usesVerticalLayout(_ size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }
    /// Announced (VoiceOver) after the scope button switched to `scope`.
    static func scopeAnnouncement(switchingTo scope: PlaybackModel.Scope) -> String {
        switch scope {
        case .trimmed: Copy.scopeAnnouncementTrimmed
        case .full: Copy.scopeAnnouncementFull
        }
    }
    /// Shown only for a trimmed clip (the caller passes false in history).
    var showsScopeButton: Bool { canShowFullVideo }
    /// Visible but disabled while the player is not ready (loading, `.rebuilding`).
    var isScopeButtonEnabled: Bool { canSeek }
    /// Names where the tap goes: "Show full video" in the trimmed scope, "Show analysed part" in the full one.
    var scopeButtonLabel: String {
        switch scope {
        case .trimmed: Copy.showFullVideo
        case .full: Copy.showAnalysedPart
        }
    }
    var scopeButtonHint: String {
        switch scope {
        case .trimmed: Copy.showFullVideoHint
        case .full: Copy.showAnalysedPartHint
        }
    }
    /// The current scope (the state, not the action).
    var scopeButtonValue: String {
        switch scope {
        case .trimmed: Copy.scopeValueTrimmed
        case .full: Copy.scopeValueFull
        }
    }
    private var otherScope: PlaybackModel.Scope { scope == .trimmed ? .full : .trimmed }
    /// The buttons of the controls area in reading order; the scope button after the overlay toggle.
    var rowOrder: [Control] {
        var row: [Control] = []
        if visibleControls.contains(.previousFrame) { row.append(.previousFrame) }
        row.append(.playPause)
        if visibleControls.contains(.nextFrame) { row.append(.nextFrame) }
        row.append(.overlayToggle)
        if visibleControls.contains(.scopeToggle) { row.append(.scopeToggle) }
        return row
    }
    /// The button lines below the scrubber at the compact (non-accessibility) sizes. The transport row
    /// (prev / play / next, spacer, overlay toggle) is today's single row; the scope button, when shown, gets
    /// its own full-width line below it, because the row plus the button does not fit a 288-361 pt wide phone.
    var compactButtonLines: [[Control]] {
        let transport = rowOrder.filter { $0 != .scopeToggle }
        return showsScopeButton ? [transport, [.scopeToggle]] : [transport]
    }
    /// P9: `canSeek` and a usable duration. Contract: PlaybackRebuildTests.
    var isScrubberEnabled: Bool { canSeek && scrubberUpperBound > 0 }
    /// P9: play/pause is disabled while the overlay rebuilds (`!canSeek`). Contract: PlaybackRebuildTests.
    var isPlayPauseEnabled: Bool { canSeek }
    var playPauseLabel: String { isPlaying ? Copy.pause : Copy.play }
    var previousFrameLabel: String { Copy.previousFrame }
    var nextFrameLabel: String { Copy.nextFrame }
    var scrubberLabel: String { Copy.scrubber }
    var overlayToggleLabel: String { Copy.overlayToggle }

    /// Upper end of the scrubber: `duration` when finite and positive, else 0 (scrubber disabled).
    var scrubberUpperBound: TimeInterval { duration.isFinite && duration > 0 ? duration : 0 }
    /// `currentTime` clamped into `0...scrubberUpperBound` (0 when not finite).
    var scrubberValue: TimeInterval {
        guard currentTime.isFinite else { return 0 }
        return min(max(currentTime, 0), scrubberUpperBound)
    }

    /// What the thumb and readout show: the drag position while dragging, else `scrubberValue`.
    private var displayedValue: TimeInterval { dragValue ?? scrubberValue }
    private var currentText: String { ResultsFormatter.formatTime(displayedValue) }
    private var durationText: String { ResultsFormatter.formatTime(scrubberUpperBound) }

    var body: some View {
        if Self.usesVerticalLayout(dynamicTypeSize) {
            // Largest text sizes: one control per line so nothing truncates.
            VStack(alignment: .leading, spacing: 12) {
                scrubber
                timeReadout
                playPauseButton
                if visibleControls.contains(.previousFrame) { previousFrameButton }
                if visibleControls.contains(.nextFrame) { nextFrameButton }
                overlayToggle
                if visibleControls.contains(.scopeToggle) { scopeButton }
            }
            .labelStyle(.titleAndIcon)
        } else {
            VStack(spacing: 4) {
                HStack(spacing: 12) {
                    scrubber
                    timeReadout
                }
                HStack(spacing: 8) {
                    if visibleControls.contains(.previousFrame) { previousFrameButton }
                    playPauseButton
                    if visibleControls.contains(.nextFrame) { nextFrameButton }
                    Spacer(minLength: 12)
                    overlayToggle.fixedSize()
                }
                .labelStyle(.iconOnly)
                // Own full-width line (`compactButtonLines`): never pushed off a narrow screen.
                if compactButtonLines.contains([.scopeToggle]) {
                    scopeButton.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// A visible text button (not icon-only: the label says what the tap does), after the overlay toggle.
    private var scopeButton: some View {
        let announcement = Self.scopeAnnouncement(switchingTo: otherScope)
        return Button {
            onToggleScope()
            AccessibilityNotification.Announcement(announcement).post()
        } label: {
            Text(scopeButtonLabel)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: Self.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!isScopeButtonEnabled)
        .accessibilityLabel(scopeButtonLabel)
        .accessibilityHint(scopeButtonHint)
        .accessibilityValue(scopeButtonValue)
    }

    private var scrubber: some View {
        let upper = scrubberUpperBound
        let usable = upper > 0
        let enabled = isScrubberEnabled
        return Slider(
            value: Binding(
                get: { displayedValue },
                set: { value in
                    if dragValue != nil { dragValue = value }
                    onSeek(value)
                }),
            in: 0...(usable ? upper : 1)
        ) {
            Text(scrubberLabel)
        } onEditingChanged: { editing in
            if editing {
                dragValue = scrubberValue
                onScrubbingChanged(true)
            } else {
                dragValue = nil
                onScrubbingChanged(false)
            }
        }
        .disabled(!enabled)
        .accessibilityLabel(scrubberLabel)
        .accessibilityValue(Copy.playbackPosition(current: currentText, duration: durationText))
    }

    private var timeReadout: some View {
        Text(Copy.playbackTime(current: currentText, duration: durationText))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)  // the scrubber's value says the same
    }

    private var playPauseButton: some View {
        controlButton(playPauseLabel, systemImage: isPlaying ? "pause.fill" : "play.fill", action: onPlayPause)
            .disabled(!isPlayPauseEnabled)
    }

    private var previousFrameButton: some View {
        controlButton(previousFrameLabel, systemImage: "backward.frame.fill") { onStep(.previous) }
    }

    private var nextFrameButton: some View {
        controlButton(nextFrameLabel, systemImage: "forward.frame.fill") { onStep(.next) }
    }

    private var overlayToggle: some View {
        Toggle(isOn: Binding(get: { isOverlayEnabled }, set: { _ in onToggleOverlay() })) {
            Text(overlayToggleLabel)
        }
        .disabled(!isOverlayToggleEnabled)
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
