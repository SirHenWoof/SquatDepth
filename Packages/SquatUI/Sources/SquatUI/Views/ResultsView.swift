import SwiftUI

/// The results screen. Order, top to bottom: summary, caveat banners, the person-choice note and "Change person"
/// (milestone 5, only when offered), inline player (`PlaybackSection`, only
/// with a `playback` model), rep rows, footnotes. The summary and the honesty banners come first so they are
/// on screen without scrolling even when a portrait clip makes the player tall. Each row offers "Show in
/// video" while `playback.canJumpToReps` (T5: disabled for a rep outside the saved video,
/// `showInVideoAvailability(forRep:)`); it scrolls so the player's top is visible. History passes
/// `allowsScopeSwitch: false` (no "Show full video") and `trimmedVideoNote` (under the player). Without a `playback`
/// model (previews, older call sites) the player is simply absent. "Share diagnostics" (T4.2) closes the footer,
/// after the footnotes, only when given an action.
struct ResultsView: View {
    let presentation: ResultsPresentation
    /// nil = no player.
    var playback: PlaybackModel?
    /// `session.analyzerConfiguration.topOfKneeOffset`.
    var topOfKneeOffset: Double
    /// `session.candidates.imageAspectRatio` (upright width / height).
    var contentAspect: Double
    var onChooseAnother: () -> Void
    /// P9: "Change person" action (`model.changePerson`); nil = no button. Contract: PersonPickerViewTests.
    var onChangePerson: (() -> Void)?
    /// T3.5: title of the bottom action (default `Copy.chooseAnotherVideo`; history detail uses `Copy.historyDone`).
    var bottomActionTitle: String = Copy.chooseAnotherVideo
    /// T3.5: shown under the summary when the entry was re-measured with the current version; nil = none.
    var remeasuredNote: String?
    /// T3.5: "Video not kept" line shown with the (unavailable) player area; nil = none.
    var videoNotKeptNote: String?
    /// T5: shown (history) under the player when the saved video holds only the analysed part; nil = none.
    var trimmedVideoNote: String?
    var trimmedVideoNoteText: String? { trimmedVideoNote }
    /// T5: false (history detail) never offers the scope button (passed to `PlaybackSection`).
    var allowsScopeSwitch: Bool = true
    /// T5: the player shows "Show full video" / "Show analysed part" (`allowsScopeSwitch && canShowFullVideo`).
    var showsScopeButton: Bool { allowsScopeSwitch && (playback?.canShowFullVideo ?? false) }
    enum ShowInVideoAvailability: Sendable, Equatable { case hidden, disabled, enabled }
    /// T5: hidden when the player cannot jump to reps at all (`!canJumpToReps`, as before), disabled when it can
    /// but not to this rep (its marker is outside the saved video: `!playback.canJump(toRep:)`), else enabled.
    func showInVideoAvailability(forRep repNumber: Int) -> ShowInVideoAvailability {
        showInVideoAvailability(forRep: repNumber, jumpableReps: jumpableReps)
    }

    /// The reps `jump(toRep:)` can reach (`playback.displayMarkers`), computed once per list body; nil = no
    /// jumpable player.
    private var jumpableReps: Set<Int>? {
        guard let playback, playback.canJumpToReps else { return nil }
        return Set(playback.displayMarkers.map(\.repNumber))
    }

    private func showInVideoAvailability(forRep repNumber: Int, jumpableReps: Set<Int>?) -> ShowInVideoAvailability {
        guard let jumpableReps else { return .hidden }
        return jumpableReps.contains(repNumber) ? .enabled : .disabled
    }

    /// T4.2: "Share diagnostics" action (opens the confirmation sheet); nil = no button (history detail passes nil).
    var onShareDiagnostics: (() -> Void)?
    /// T4.2: the footer button shows iff `onShareDiagnostics` is set.
    var showsShareDiagnosticsButton: Bool { onShareDiagnostics != nil }
    /// T4.2: `Copy.diagnosticsShareButton`.
    var shareDiagnosticsLabel: String { Copy.diagnosticsShareButton }

    /// The bottom button's title and accessibility label.
    var bottomActionLabel: String { bottomActionTitle }
    /// Shown under the summary when non-nil.
    var remeasuredNoteText: String? { remeasuredNote }
    /// Shown in place of the player box when non-nil (the playback model is `.unavailable` then).
    var videoNotKeptText: String? { videoNotKeptNote }

    /// P9: the button shows iff `presentation.canChangePerson` and `onChangePerson` is set.
    var showsChangePersonButton: Bool { presentation.canChangePerson && onChangePerson != nil }
    /// P9: `Copy.changePersonButton`.
    var changePersonLabel: String { Copy.changePersonButton }
    /// P9: `presentation.choiceNote`, shown on screen when non-nil.
    var choiceNoteText: String? { presentation.choiceNote }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        presentation: ResultsPresentation, playback: PlaybackModel? = nil, topOfKneeOffset: Double = 0,
        contentAspect: Double = 16.0 / 9.0, onChooseAnother: @escaping () -> Void,
        onChangePerson: (() -> Void)? = nil, bottomActionTitle: String = Copy.chooseAnotherVideo,
        remeasuredNote: String? = nil, videoNotKeptNote: String? = nil,
        onShareDiagnostics: (() -> Void)? = nil, trimmedVideoNote: String? = nil, allowsScopeSwitch: Bool = true
    ) {
        self.trimmedVideoNote = trimmedVideoNote
        self.allowsScopeSwitch = allowsScopeSwitch
        self.onShareDiagnostics = onShareDiagnostics
        self.bottomActionTitle = bottomActionTitle
        self.remeasuredNote = remeasuredNote
        self.videoNotKeptNote = videoNotKeptNote
        self.onChangePerson = onChangePerson
        self.presentation = presentation
        self.playback = playback
        self.topOfKneeOffset = topOfKneeOffset
        self.contentAspect = contentAspect
        self.onChooseAnother = onChooseAnother
    }

    private enum ScrollTarget: Hashable { case player }

    private func symbol(for kind: ResultsPresentation.Banner.Kind) -> String {
        switch kind {
        case .frontView: "camera.viewfinder"
        case .lowConfidence: "exclamationmark.triangle.fill"
        case .ambiguousSubject: "person.2.fill"
        case .noSubject: "person.fill.questionmark"
        case .untrackable: "eye.slash.fill"
        }
    }

    /// The row's "Show in video" action, only when the player can jump to reps.
    private func showInVideo(_ repNumber: Int, scroll: ScrollViewProxy) -> (() -> Void)? {
        guard let playback, playback.canJumpToReps else { return nil }
        return {
            playback.jump(toRep: repNumber)
            if reduceMotion {
                scroll.scrollTo(ScrollTarget.player, anchor: .top)
            } else {
                withAnimation { scroll.scrollTo(ScrollTarget.player, anchor: .top) }
            }
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if let note = videoNotKeptText {
                        videoNotKeptBox(note)
                    } else if let playback {
                        PlaybackSection(
                            playback: playback, topOfKneeOffset: topOfKneeOffset, contentAspect: contentAspect,
                            allowsScopeSwitch: allowsScopeSwitch)
                            .id(ScrollTarget.player)
                        if let note = trimmedVideoNoteText { trimmedVideoNoteLabel(note) }
                    }
                    list(scroll: scroll)
                }
                .padding()
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(bottomActionLabel, action: onChooseAnother)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel(bottomActionLabel)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .onAppear {
            // Banners carry caveats the user must not miss; read them out when the results appear.
            let messages = presentation.banners.map(\.message)
            if !messages.isEmpty {
                AccessibilityNotification.Announcement(messages.joined(separator: " ")).post()
            }
        }
    }

    /// Summary and caveat banners, above the player.
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(presentation.summary)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)

            if let note = remeasuredNoteText {
                Label(note, systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(note)
            }

            ForEach(Array(presentation.banners.enumerated()), id: \.offset) { _, banner in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol(for: banner.kind))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(banner.message).font(.callout)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .combine)
            }

            if choiceNoteText != nil || showsChangePersonButton {
                personChoice
            }
        }
    }

    /// History entry saved without its video (D3): a short box instead of the player; the results stay.
    private func videoNotKeptBox(_ note: String) -> some View {
        Label(note, systemImage: "video.slash")
            .font(.headline)
            .foregroundStyle(.secondary)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(note)
    }

    /// History entry whose video holds only the analysed part (T5, D2): a note under the player, one element.
    private func trimmedVideoNoteLabel(_ note: String) -> some View {
        Label(note, systemImage: "scissors")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(note)
    }

    /// "You chose who to analyze." and the "Change person" button (milestone 5).
    private var personChoice: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                choiceNote
                Spacer(minLength: 0)
                changePersonButton
            }
            VStack(alignment: .leading, spacing: 8) {
                choiceNote
                changePersonButton
            }
        }
    }

    @ViewBuilder private var choiceNote: some View {
        if let note = choiceNoteText {
            Label(note, systemImage: "person.crop.circle.badge.checkmark")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(note)
        }
    }

    @ViewBuilder private var changePersonButton: some View {
        if showsChangePersonButton, let onChangePerson {
            Button(changePersonLabel, systemImage: "person.2", action: onChangePerson)
                .buttonStyle(.bordered)
                .accessibilityLabel(changePersonLabel)
        }
    }

    /// Rows and footnotes, below the player (lazy: there can be many rows).
    private func list(scroll: ScrollViewProxy) -> some View {
        let jumpable = jumpableReps
        return LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(presentation.rows) { row in
                Divider()
                RepRowView(
                    row: row, onShowInVideo: showInVideo(row.repNumber, scroll: scroll),
                    isShowInVideoEnabled: showInVideoAvailability(forRep: row.repNumber, jumpableReps: jumpable) != .disabled)
            }

            Divider()
            ForEach(Array(presentation.footnotes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if showsShareDiagnosticsButton, let onShareDiagnostics {
                Button(shareDiagnosticsLabel, systemImage: "square.and.arrow.up", action: onShareDiagnostics)
                    .buttonStyle(.bordered)
                    .accessibilityLabel(shareDiagnosticsLabel)
                    .padding(.top, 4)
            }
        }
    }
}
