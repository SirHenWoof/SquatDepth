import SwiftUI

/// One rep. The verdict is always symbol + text (colour only reinforces it); a front/rear-view row adds the
/// `viewCaveat` line (warning symbol + text) under the header. The row's information is a
/// single VoiceOver element using the formatter's string, and the header stacks vertically when the text is
/// too large to sit beside the badge. The optional "Show in video" button is a separate, sibling accessible
/// element (not inside the combined one), so VoiceOver, Voice Control ("Tap Show in video"), Switch Control
/// and Full Keyboard Access can all reach it.
struct RepRowView: View {
    let row: ResultsPresentation.RepRow
    /// Milestone 4 (D10): when non-nil the row shows a "Show in video" button (text from `Copy`) as its own
    /// accessible element right after the row's combined element; nil = no button. There is deliberately NO
    /// duplicate VoiceOver custom action on the combined element: the real button is the next swipe stop, and
    /// offering the same action twice (rotor action + button) on adjacent stops is redundant. The button's
    /// accessibility value is the rep label ("Rep 3") so VoiceOver can tell the buttons of different rows
    /// apart. `ResultsView` passes it only when `playback.canJumpToReps` (wired to
    /// `playback.jump(toRep: row.repNumber)`). Defaults to nil, so `RepRowView(row:)` keeps compiling.
    var onShowInVideo: (() -> Void)? = nil
    /// T5: false = the button is shown but disabled (the rep's marker is outside the saved video, so the player
    /// has nowhere to go: `!PlaybackModel.canJump(toRep:)`). `ResultsView.showInVideoAvailability(forRep:)`.
    var isShowInVideoEnabled: Bool = true
    /// The button exists and may be tapped.
    var isShowInVideoButtonEnabled: Bool { showsShowInVideoButton && isShowInVideoEnabled }

    /// Minimum height (pt) of the "Show in video" button's hit target (HIG: 44 pt), applied to the button's
    /// label with a rectangular content shape so the whole 44 pt area is tappable.
    nonisolated static let minimumTargetHeight: CGFloat = 44

    var showsShowInVideoButton: Bool { onShowInVideo != nil }
    var showInVideoLabel: String { Copy.showInVideo }

    private var verdictColor: Color {
        switch row.verdictSymbol {
        case Copy.symbolPass: .green
        case Copy.symbolFail: .red
        default: .orange
        }
    }

    private var title: some View {
        Text(Copy.repLabel(row.repNumber)).font(.headline)
    }

    @ViewBuilder private var badge: some View {
        if row.showsVerdictBadge, let symbol = row.verdictSymbol {
            Label(row.verdictLabel, systemImage: symbol)
                .font(.subheadline.bold())
                .foregroundStyle(verdictColor)
        } else {
            Text(row.verdictLabel)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// Everything except the button: ONE combined VoiceOver element with the formatter's label.
    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 12)
                    badge
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    badge
                }
            }
            if let caveat = row.viewCaveat {
                // Front/rear view: visible symbol + text (not colour alone). Already in `accessibilityLabel`
                // right after the verdict, so hidden here to avoid VoiceOver reading it twice.
                Label(caveat, systemImage: Copy.symbolViewCaveat)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if let reason = row.uncertainReason {
                Text(reason).font(.subheadline)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.angleText)
                Text(row.bottomTimeText)
                Text(row.durationText)
                Text(row.confidenceText)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            info
            if let onShowInVideo {
                // Sibling of `info`, never inside it: a real, focusable button for every assistive technology.
                Button(action: onShowInVideo) {
                    Label(showInVideoLabel, systemImage: "play.rectangle")
                        .frame(minHeight: Self.minimumTargetHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .disabled(!isShowInVideoButtonEnabled)
                .accessibilityLabel(showInVideoLabel)
                .accessibilityValue(Copy.repLabel(row.repNumber))
                .accessibilityInputLabels([showInVideoLabel])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .opacity(row.isDimmed ? 0.6 : 1)
        .accessibilityElement(children: .contain)
    }
}
