import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline
import SwiftUI

/// The person picker (milestone 5, P9, D11; picker cards T5). Contract: Tests/SquatUITests/PersonPickerViewTests.swift.
///
/// Cards mode: a grid (2 columns, 1 at accessibility Dynamic Type sizes) with one card per pickable person, each a
/// 3:4 crop of that person at their own moment (`Person.card`), with a palette-colour border and a number badge (so
/// colour is never the only signal) and the label. Tapping a card chooses that person. Under each card a visible
/// "See full frame" button opens full-frame mode for that card.
///
/// Full-frame mode (in-view `@State fullFrameFor`, not a Phase): the whole frame at the card's time with outlines for
/// everyone detected there (`PersonPickerLayout(people:frameIndex:...)`), a single tap overlay, one button per
/// person present and "Back to people".
///
/// - Accessibility: each card is ONE element (`children: .ignore`, button trait, label from the person, hint,
///   default action = choose, named action "See full frame"); the picture, badge and the visual "See full frame"
///   button are hidden. In full-frame mode the outlines and the tap overlay are hidden; the person buttons and
///   "Back to people" are the VoiceOver path.
/// - Images: `.task` loads every card once through `PersonCardLoader.loadCards` into `@State images.cards`, keyed by
///   track id (delivery order is not guaranteed); `.task(id: fullFrameFor)` loads the open full frame and is
///   cancelled when the mode closes, switches person or the view goes away. Both are seeded by `initialImages` /
///   `initialFullFrameFor` (smoke renders and previews; `.task` is not run by any test).
/// - While re-choosing: cards and taps are disabled (0.5 opacity), "See full frame" does not open, and an inline
///   spinner shows `rechoosingText`. "None of these" is always enabled (it also drops a re-run in flight).
/// - Image failure: a failed card is a dark tile with the badge, the label and `cardUnavailable`, still choosable;
///   a failed full frame shows `cardUnavailable` and keeps the person buttons and "Back to people".
/// - Reduce Motion: no animation is used.
struct PersonPickerView: View {
    /// One card's picture, or the full frame.
    enum ImageState {
        case loading
        case loaded(CGImage)
        case failed
    }

    /// The pictures the view shows.
    struct Images {
        /// One state per person, keyed by track id (delivery order is not guaranteed). A person without an entry is
        /// still loading.
        var cards: [TrackID: ImageState]
        /// The full-frame picture of the open full-frame mode (`.loading` when none is open).
        var fullFrame: ImageState

        init(cards: [TrackID: ImageState] = [:], fullFrame: ImageState = .loading) {
            self.cards = cards
            self.fullFrame = fullFrame
        }
    }

    /// One card per person (also one full-frame person button): the pure model of the grid and the VoiceOver path.
    struct CardItem: Equatable, Identifiable {
        var id: TrackID
        var number: Int
        var label: String
        var accessibilityLabel: String
        var accessibilityHint: String
        var colorIndex: Int
        /// `!isRechoosing`.
        var isEnabled: Bool
        /// Exactly [choose (the default action), named "See full frame"].
        var accessibilityActions: [CardAccessibilityAction]
    }

    enum CardAccessibilityAction: Equatable {
        case choose
        case named(String)
    }

    /// What a card's picture area shows.
    enum CardArea: Equatable {
        case loading
        case image
        case unavailable(label: String)
    }

    let presentation: PersonPickerPresentation
    let selection: SubjectSelection
    let contentAspect: Double
    let videoURL: URL
    let isRechoosing: Bool
    let frameImages: any FrameImageProviding
    let initialImages: Images
    /// Seeds the in-view full-frame mode (smoke renders and previews; `.task`/taps are not run by any test).
    let initialFullFrameFor: TrackID?
    var onChoose: (TrackID) -> Void
    var onNoneOfThese: () -> Void

    @State private var images: Images
    /// The card whose full frame is open; nil = cards mode.
    @State private var fullFrameFor: TrackID?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        presentation: PersonPickerPresentation, selection: SubjectSelection, contentAspect: Double, videoURL: URL,
        isRechoosing: Bool, frameImages: any FrameImageProviding, initialImages: Images = Images(),
        initialFullFrameFor: TrackID? = nil,
        onChoose: @escaping (TrackID) -> Void, onNoneOfThese: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.selection = selection
        self.contentAspect = contentAspect
        self.videoURL = videoURL
        self.isRechoosing = isRechoosing
        self.frameImages = frameImages
        self.initialImages = initialImages
        self.initialFullFrameFor = initialFullFrameFor
        self.onChoose = onChoose
        self.onNoneOfThese = onNoneOfThese
        _images = State(initialValue: initialImages)
        _fullFrameFor = State(initialValue: initialFullFrameFor)
    }

    /// The picker of a model in `.choosingPerson`; nil in every other phase.
    init?(choosingIn model: AnalysisViewModel, frameImages: any FrameImageProviding) {
        guard case .choosingPerson(let session, let returnTo) = model.phase else { return nil }
        self.init(
            presentation: PersonPickerPresentation(session: session, returnsToResults: returnTo != nil),
            selection: session.selection, contentAspect: session.candidates.imageAspectRatio,
            videoURL: session.videoURL, isRechoosing: model.isRechoosing, frameImages: frameImages,
            onChoose: { model.choosePerson($0) }, onNoneOfThese: { model.dismissChoice() })
    }

    // MARK: Pinned seams

    /// Outline / badge colours, one per pickable person (bright, so they read on typical gym footage). Each outline
    /// also carries a number badge, so colour is never the only signal (Differentiate Without Color).
    static let palette: [Color] = [.cyan, .orange, .green, .pink, .yellow, .purple, .mint, .indigo]

    /// `palette[index]`, wrapping (never trapping) for any index.
    static func color(forIndex index: Int) -> Color {
        let n = palette.count
        return palette[((index % n) + n) % n]
    }

    var title: String { Copy.personPickerTitle }
    var instructions: String { Copy.personPickerInstructions }
    var noneOfTheseLabel: String { Copy.noneOfTheseButton }
    var isNoneOfTheseEnabled: Bool { true }
    var showsRechoosingProgress: Bool { isRechoosing }
    var rechoosingText: String { Copy.rechoosingLabel }
    var seeFullFrameLabel: String { Copy.seeFullFrameButton }
    var backToPeopleLabel: String { Copy.backToPeopleButton }
    var fullFrameInstructionsText: String { Copy.fullFrameInstructions }
    var cardUnavailableText: String { Copy.cardUnavailable }

    var cards: [CardItem] { presentation.people.map(cardItem) }

    private func cardItem(_ person: PersonPickerPresentation.Person) -> CardItem {
        CardItem(
            id: person.id, number: person.number, label: person.label, accessibilityLabel: person.accessibilityLabel,
            accessibilityHint: Copy.personCardAccessibilityHint, colorIndex: person.colorIndex,
            isEnabled: !isRechoosing, accessibilityActions: [.choose, .named(Copy.seeFullFrameButton)])
    }

    /// The card picture state for `id`: no entry (also an unknown id) = loading.
    func cardArea(for id: TrackID) -> CardArea {
        switch images.cards[id] {
        case nil, .loading: .loading
        case .loaded: .image
        case .failed: .unavailable(label: Copy.cardUnavailable)
        }
    }

    /// Full-frame mode may be opened for `id`: not while re-choosing, and only for a person with a full frame.
    /// Allowed while the card or the full frame is still loading (never looks at image state).
    func canOpenFullFrame(for id: TrackID) -> Bool {
        !isRechoosing && presentation.fullFrame(for: id) != nil
    }

    /// The new full-frame focus after "See full frame" on `id` (`current` when it may not open).
    func openedFullFrame(_ id: TrackID, current: TrackID?) -> TrackID? {
        canOpenFullFrame(for: id) ? id : current
    }

    /// The new full-frame focus after "Back to people" (nil: cards mode).
    func closedFullFrame(from current: TrackID?) -> TrackID? { nil }

    /// What a card's accessibility action does: `.choose` = `select(id)`; `.named(Copy.seeFullFrameButton)` opens
    /// the full frame (returns the new focus, or nil when it did not open). Unknown named actions do nothing.
    func perform(_ action: CardAccessibilityAction, for id: TrackID) -> TrackID? {
        switch action {
        case .choose:
            select(id)
            return nil
        case .named(let name):
            guard name == Copy.seeFullFrameButton else { return nil }
            return openedFullFrame(id, current: nil)
        }
    }

    /// One element per person present in `focus`'s full frame (the VoiceOver path in full-frame mode).
    func fullFramePeople(for focus: TrackID) -> [CardItem] {
        presentation.fullFrame(for: focus)?.people.map(cardItem) ?? []
    }

    /// Outlines of everyone present at `focus`'s card frame; nil for an unknown focus or one without a card.
    func fullFrameLayout(for focus: TrackID, in size: CGSize) -> PersonPickerLayout? {
        guard let frame = presentation.fullFrame(for: focus) else { return nil }
        return PersonPickerLayout(
            people: frame.people, frameIndex: frame.frameIndex, selection: selection, viewSize: size,
            contentAspect: contentAspect)
    }

    /// The person under `point` (overlay coordinates), only with a loaded image and no re-run in flight.
    func fullFrameTapTarget(at point: CGPoint, in size: CGSize, focus: TrackID, imageState: ImageState) -> TrackID? {
        guard case .loaded = imageState, !isRechoosing else { return nil }
        return fullFrameLayout(for: focus, in: size)?.hitTest(point)
    }

    func handleFullFrameTap(at point: CGPoint, in size: CGSize, focus: TrackID, imageState: ImageState) {
        guard let id = fullFrameTapTarget(at: point, in: size, focus: focus, imageState: imageState) else { return }
        select(id)
    }

    func select(_ id: TrackID) {
        guard !isRechoosing, presentation.people.contains(where: { $0.id == id }) else { return }
        onChoose(id)
    }

    func noneOfThese() {
        onNoneOfThese()
    }

    /// Centre of a `badgeSize` badge at `labelPoint`, clamped so the badge stays inside `bounds`.
    static func badgeCenter(labelPoint: CGPoint, badgeSize: CGSize, in bounds: CGSize) -> CGPoint {
        func clamp(_ value: CGFloat, half: CGFloat, extent: CGFloat) -> CGFloat {
            guard value.isFinite, extent >= 2 * half else { return extent / 2 }
            return min(max(value, half), extent - half)
        }
        return CGPoint(
            x: clamp(labelPoint.x, half: badgeSize.width / 2, extent: bounds.width),
            y: clamp(labelPoint.y, half: badgeSize.height / 2, extent: bounds.height))
    }

    // MARK: Mode changes (view state)

    /// "See full frame" (button or accessibility action): opens `id`'s full frame when allowed. A new focus starts
    /// from `.loading` (the old picture is released and never shown with the new outlines).
    private func openFullFrame(_ id: TrackID) {
        let next = openedFullFrame(id, current: fullFrameFor)
        guard next != fullFrameFor else { return }
        images.fullFrame = .loading
        fullFrameFor = next
    }

    /// "Back to people": cards mode; the full frame is released and its load cancelled (`.task(id:)`).
    private func closeFullFrame() {
        fullFrameFor = closedFullFrame(from: fullFrameFor)
        images.fullFrame = .loading
    }

    /// The open full frame's focus, only while its person still has a full frame (else cards mode).
    private var openFocus: TrackID? {
        guard let focus = fullFrameFor, presentation.fullFrame(for: focus) != nil else { return nil }
        return focus
    }

    // MARK: Loading

    /// Loads every card that has no picture yet, once. Cards arrive keyed by id, in any order.
    private func loadCards() async {
        let pending = presentation.people.filter { person in
            switch images.cards[person.id] {
            case nil, .loading: true
            case .loaded, .failed: false
            }
        }
        guard !pending.isEmpty else { return }
        await PersonCardLoader.loadCards(for: pending, videoURL: videoURL, provider: frameImages) { id, image in
            switch image {
            case .loaded(let cg): images.cards[id] = .loaded(cg)
            case .failed: images.cards[id] = .failed
            }
        }
    }

    /// Loads the open full frame (nothing when closed or already loaded/failed, e.g. seeded by a preview).
    private func loadFullFrame() async {
        guard let focus = fullFrameFor, case .loading = images.fullFrame else { return }
        guard let frame = presentation.fullFrame(for: focus) else {
            images.fullFrame = .failed
            return
        }
        let image = await PersonCardLoader.loadFullFrame(frame, videoURL: videoURL, provider: frameImages)
        // A cancelled load (closed, switched person, view gone) never writes.
        guard !Task.isCancelled, fullFrameFor == focus else { return }
        images.fullFrame = image.map(ImageState.loaded) ?? .failed
    }

    // MARK: Body

    /// Badge size in points (fixed: it sits on the picture and is hidden from accessibility).
    private static let badgeSize = CGSize(width: 30, height: 24)
    private static let maximumImageHeight: CGFloat = 420
    private static let maximumImageHeightLargeText: CGFloat = 240
    /// Card picture aspect (width / height), the `PersonCardCrop` aspect.
    private static let cardAspect = CGFloat(PersonCardCrop.cardAspect)
    /// In the 1-column (accessibility size) grid a card is capped so a few still fit on screen.
    private static let maximumSingleColumnCardWidth: CGFloat = 280

    /// `contentAspect` when usable, else 16:9 (only shapes the box).
    private var boxAspect: Double {
        contentAspect.isFinite && contentAspect > 0 ? contentAspect : 16.0 / 9.0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let focus = openFocus {
                    fullFrameSection(focus)
                } else {
                    cardsSection
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button(noneOfTheseLabel, action: noneOfThese)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!isNoneOfTheseEnabled)
                .accessibilityLabel(noneOfTheseLabel)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        // Once per view identity: a re-render does not restart it, leaving the picker cancels it.
        .task { await loadCards() }
        // Restarted (and the previous load cancelled) whenever the open full frame changes or closes.
        .task(id: fullFrameFor) { await loadFullFrame() }
    }

    // MARK: Cards mode

    @ViewBuilder private var cardsSection: some View {
        Text(instructions)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if showsRechoosingProgress { rechoosingIndicator }
        let singleColumn = dynamicTypeSize.isAccessibilitySize
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: singleColumn ? 1 : 2)
        LazyVGrid(columns: columns, alignment: .center, spacing: 20) {
            ForEach(cards) { item in
                card(item)
                    .frame(maxWidth: singleColumn ? Self.maximumSingleColumnCardWidth : .infinity)
            }
        }
    }

    private func card(_ item: CardItem) -> some View {
        VStack(spacing: 4) {
            Button { select(item.id) } label: {
                cardFace(item)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.accessibilityLabel)
            .accessibilityHint(item.accessibilityHint)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { _ = perform(.choose, for: item.id) }
            .accessibilityAction(named: Copy.seeFullFrameButton) {
                if perform(.named(Copy.seeFullFrameButton), for: item.id) != nil { openFullFrame(item.id) }
            }
            // After the accessibility element is formed, so VoiceOver still reports it as dimmed while re-choosing.
            .disabled(!item.isEnabled)
            // The named action above is the VoiceOver path; this visible button would duplicate it.
            Button(seeFullFrameLabel) { openFullFrame(item.id) }
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .disabled(!canOpenFullFrame(for: item.id))
                .accessibilityHidden(true)
        }
        .opacity(isRechoosing ? 0.5 : 1)
    }

    /// The 3:4 picture (crop, spinner or the unavailable tile), the colour border, the badge and the label.
    private func cardFace(_ item: CardItem) -> some View {
        let color = Self.color(forIndex: item.colorIndex)
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(spacing: 6) {
            Color.black
                .aspectRatio(Self.cardAspect, contentMode: .fit)
                .overlay { cardPicture(item.id) }
                .clipShape(shape)
                .overlay(shape.stroke(color, lineWidth: 3))
                .overlay(alignment: .topLeading) {
                    NumberBadge(number: item.number, color: color)
                        .frame(width: Self.badgeSize.width, height: Self.badgeSize.height)
                        .padding(6)
                }
                .accessibilityHidden(true)
            Text(item.label)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func cardPicture(_ id: TrackID) -> some View {
        switch cardArea(for: id) {
        case .loading:
            ProgressView()
                .tint(.white)
        case .image:
            if case .loaded(let image) = images.cards[id] {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        case .unavailable(let label):
            unavailableTile(label)
        }
    }

    private func unavailableTile(_ label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.title2)
            Text(label)
                .font(.caption)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(8)
    }

    // MARK: Full-frame mode

    @ViewBuilder private func fullFrameSection(_ focus: TrackID) -> some View {
        Button(action: closeFullFrame) {
            Label(backToPeopleLabel, systemImage: "chevron.backward")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(backToPeopleLabel)
        Text(fullFrameInstructionsText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        fullFramePicture(focus)
        if showsRechoosingProgress { rechoosingIndicator }
        fullFramePersonButtons(focus)
    }

    @ViewBuilder private func fullFramePicture(_ focus: TrackID) -> some View {
        let state = images.fullFrame
        pictureBox {
            switch state {
            case .loading:
                ProgressView()
                    .tint(.white)
            case .loaded(let image):
                GeometryReader { geometry in
                    picture(image, focus: focus, size: geometry.size)
                }
            case .failed:
                // The person buttons below and "Back to people" keep working.
                unavailableTile(cardUnavailableText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cardUnavailableText)
            }
        }
    }

    /// A full-width black box with the video's aspect, its height capped so the buttons stay reachable.
    private func pictureBox(@ViewBuilder _ inner: () -> some View) -> some View {
        let cap = dynamicTypeSize.isAccessibilitySize ? Self.maximumImageHeightLargeText : Self.maximumImageHeight
        return VideoBoxLayout(aspect: boxAspect, maximumHeight: cap) {
            ZStack { inner() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// The frame drawn into the layout's video rect, the outlines on top, and one tap overlay over the whole area.
    private func picture(_ image: CGImage, focus: TrackID, size: CGSize) -> some View {
        let layout = fullFrameLayout(for: focus, in: size)
        let rect = layout?.videoRect ?? CGRect(origin: .zero, size: size)
        return ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .accessibilityHidden(true)
            if let layout {
                outlines(layout, size: size)
                    .accessibilityHidden(true)
            }
            // The single tap target, in its own (= the image area's) coordinate space; not clipped to `rect`.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    handleFullFrameTap(at: point, in: size, focus: focus, imageState: images.fullFrame)
                }
                .allowsHitTesting(!isRechoosing)
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height)
    }

    private func outlines(_ layout: PersonPickerLayout, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.entries) { entry in
                let color = Self.color(forIndex: entry.colorIndex)
                // A dark halo under the coloured stroke keeps it visible on light and dark backgrounds.
                Rectangle()
                    .stroke(.black.opacity(0.6), lineWidth: 5)
                    .frame(width: entry.outline.width, height: entry.outline.height)
                    .position(x: entry.outline.midX, y: entry.outline.midY)
                Rectangle()
                    .stroke(color, lineWidth: 3)
                    .frame(width: entry.outline.width, height: entry.outline.height)
                    .position(x: entry.outline.midX, y: entry.outline.midY)
                let centre = Self.badgeCenter(labelPoint: entry.labelPoint, badgeSize: Self.badgeSize, in: size)
                NumberBadge(number: entry.number, color: color)
                    .frame(width: Self.badgeSize.width, height: Self.badgeSize.height)
                    .position(centre)
            }
        }
        .frame(width: size.width, height: size.height)
        .opacity(isRechoosing ? 0.5 : 1)
    }

    /// One button per person present in the full frame (the VoiceOver path in full-frame mode).
    private func fullFramePersonButtons(_ focus: TrackID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(fullFramePeople(for: focus)) { item in
                Button { select(item.id) } label: {
                    HStack(spacing: 12) {
                        NumberBadge(number: item.number, color: Self.color(forIndex: item.colorIndex))
                            .frame(width: Self.badgeSize.width, height: Self.badgeSize.height)
                        Text(item.label)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .disabled(!item.isEnabled)
                .accessibilityLabel(item.accessibilityLabel)
            }
        }
    }

    // MARK: Re-run

    private var rechoosingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(rechoosingText)
                .font(.callout)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A number on a dark disc with a coloured ring: readable on any palette colour and any picture.
private struct NumberBadge: View {
    let number: Int
    let color: Color

    var body: some View {
        Text(String(number))
            .font(.system(size: 14, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(.black.opacity(0.75)))
            .overlay(Capsule().stroke(color, lineWidth: 2))
    }
}
