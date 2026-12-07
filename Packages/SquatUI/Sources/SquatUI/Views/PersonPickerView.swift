import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline
import SwiftUI

/// The person picker (milestone 5, P9, D11). Contract: Tests/SquatUITests/PersonPickerViewTests.swift.
///
/// One still frame with every pickable person outlined (palette colour + number badge, so colour is never the only
/// signal), a thumbnail strip for people who are not in that frame, and a button list with one row per person.
/// The list is the VoiceOver path (one element per person); the outlines and the tap overlay are hidden from
/// accessibility. "None of these" is always enabled (it also drops a re-run in flight).
///
/// - Images: loaded once by `.task` through the pure static `loadImages`, into `@State` seeded by
///   `initialImages` (smoke renders and previews pass loaded images; `.task` is not run by any test).
/// - Taps: ONE tap gesture on a clear overlay covering the whole image area, in the overlay's own coordinate
///   space, routed through `handleTap` -> `tapTarget` -> `layout(in:).hitTest`; not clipped to the video rect.
/// - Layout: rebuilt from the GeometryReader size on every render (a function of the size and the aspect).
/// - While re-choosing: the rows and taps are disabled and an inline spinner shows `rechoosingText`.
/// - Image failure: the unavailable message and the list only.
/// - Large Dynamic Type: everything sits in a ScrollView and the picture is capped lower so the list stays reachable.
/// - Reduce Motion: no animation is used.
struct PersonPickerView: View {
    /// The shared picker frame.
    enum ImageState {
        case loading
        case loaded(CGImage)
        case failed
    }

    /// What `loadImages` produced: the shared frame plus thumbnails for people not in it (by track id).
    struct Images {
        var shared: ImageState
        var thumbnails: [TrackID: CGImage]
        /// Picker cards (T5): one state per person, keyed by track id (delivery order is not guaranteed).
        /// A person without an entry is still loading.
        var cards: [TrackID: ImageState]
        /// The full-frame picture of the open full-frame mode.
        var fullFrame: ImageState

        init(
            shared: ImageState = .loading, thumbnails: [TrackID: CGImage] = [:], cards: [TrackID: ImageState] = [:],
            fullFrame: ImageState = .loading
        ) {
            self.shared = shared
            self.thumbnails = thumbnails
            self.cards = cards
            self.fullFrame = fullFrame
        }
    }

    /// What the image area shows.
    enum ImageArea: Equatable {
        case loading
        case image
        case unavailable(message: String)
    }

    /// One list button per person (the VoiceOver path).
    struct Row: Equatable, Identifiable {
        var id: TrackID
        var number: Int
        var label: String
        var accessibilityLabel: String
        var accessibilityHint: String?
        var colorIndex: Int
        var isEnabled: Bool
    }

    /// STUB (T5). One card per person: the pure model of the grid and the VoiceOver path.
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

    var rows: [Row] {
        presentation.people.map { person in
            Row(
                id: person.id, number: person.number, label: person.label,
                accessibilityLabel: person.accessibilityLabel,
                accessibilityHint: person.isInSharedFrame ? nil : Copy.personNotInPictureHint,
                colorIndex: person.colorIndex, isEnabled: !isRechoosing)
        }
    }

    // MARK: Picker cards (T5) -- STUBS, to be implemented

    var seeFullFrameLabel: String { "" }
    var backToPeopleLabel: String { "" }
    var fullFrameInstructionsText: String { "" }
    var cardUnavailableText: String { "" }

    var cards: [CardItem] { [] }

    func cardArea(for id: TrackID) -> CardArea { .loading }

    /// Full-frame mode may be opened for `id`: not while re-choosing, and only for a person with a full frame.
    /// Allowed while the card or the full frame is still loading.
    func canOpenFullFrame(for id: TrackID) -> Bool { false }

    /// The new full-frame focus after "See full frame" on `id` (`current` when it may not open).
    func openedFullFrame(_ id: TrackID, current: TrackID?) -> TrackID? { current }

    /// The new full-frame focus after "Back to people" (nil: cards mode).
    func closedFullFrame(from current: TrackID?) -> TrackID? { current }

    /// What a card's accessibility action does: `.choose` = `select(id)`; `.named(Copy.seeFullFrameButton)` opens
    /// the full frame (returns the new focus, or nil when it did not open).
    func perform(_ action: CardAccessibilityAction, for id: TrackID) -> TrackID? { nil }

    /// One element per person present in `focus`'s full frame (the VoiceOver path in full-frame mode).
    func fullFramePeople(for focus: TrackID) -> [CardItem] { [] }

    /// Outlines of everyone present at `focus`'s card frame (`PersonPickerLayout(people:frameIndex:...)`).
    func fullFrameLayout(for focus: TrackID, in size: CGSize) -> PersonPickerLayout? { nil }

    func fullFrameTapTarget(at point: CGPoint, in size: CGSize, focus: TrackID, imageState: ImageState) -> TrackID? { nil }

    func handleFullFrameTap(at point: CGPoint, in size: CGSize, focus: TrackID, imageState: ImageState) {}

    var thumbnailPeople: [PersonPickerPresentation.Person] {
        presentation.people.filter { !$0.isInSharedFrame }
    }

    func imageArea(for state: ImageState) -> ImageArea {
        switch state {
        case .loading: .loading
        case .loaded: .image
        case .failed: .unavailable(message: Copy.pickerImageUnavailable)
        }
    }

    func layout(in size: CGSize) -> PersonPickerLayout {
        PersonPickerLayout(presentation: presentation, selection: selection, viewSize: size, contentAspect: contentAspect)
    }

    /// The person under `point` (overlay coordinates), only with a loaded image and no re-run in flight.
    func tapTarget(at point: CGPoint, in size: CGSize, imageState: ImageState) -> TrackID? {
        guard case .loaded = imageState, !isRechoosing else { return nil }
        return layout(in: size).hitTest(point)
    }

    func handleTap(at point: CGPoint, in size: CGSize, imageState: ImageState) {
        guard let id = tapTarget(at: point, in: size, imageState: imageState) else { return }
        onChoose(id)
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

    /// The shared frame at `presentation.frameTime` (nil time or any error -> `.failed`, no request for a nil time)
    /// and one thumbnail per person not in it, from their own `frameTime` (a failed thumbnail is simply absent).
    static func loadImages(
        for presentation: PersonPickerPresentation, videoURL: URL, provider: any FrameImageProviding
    ) async -> Images {
        var result = Images(shared: await loadShared(for: presentation, videoURL: videoURL, provider: provider))
        await loadThumbnails(for: presentation, videoURL: videoURL, provider: provider) { id, image in
            result.thumbnails[id] = image
        }
        return result
    }

    /// The shared frame alone: `.loaded` on success; `.failed` for a nil `frameTime` (no request) or any error.
    static func loadShared(
        for presentation: PersonPickerPresentation, videoURL: URL, provider: any FrameImageProviding
    ) async -> ImageState {
        guard let time = presentation.frameTime, let image = try? await provider.image(at: time, in: videoURL)
        else { return .failed }
        return .loaded(image)
    }

    /// One thumbnail per person not in the shared frame, from their own `frameTime`, delivered to `onEach` as each
    /// one decodes (presentation order). A failed thumbnail is skipped; cancellation stops further requests.
    static func loadThumbnails(
        for presentation: PersonPickerPresentation, videoURL: URL, provider: any FrameImageProviding,
        onEach: (TrackID, CGImage) -> Void
    ) async {
        for person in presentation.people where !person.isInSharedFrame {
            guard !Task.isCancelled else { return }
            guard let time = person.frameTime, let image = try? await provider.image(at: time, in: videoURL)
            else { continue }
            guard !Task.isCancelled else { return }
            onEach(person.id, image)
        }
    }

    // MARK: Body

    /// Badge size in points (fixed: it sits on the picture and is hidden from accessibility).
    private static let badgeSize = CGSize(width: 30, height: 24)
    private static let maximumImageHeight: CGFloat = 420
    private static let maximumImageHeightLargeText: CGFloat = 240
    private static let thumbnailHeight: CGFloat = 120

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
                Text(instructions)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                imageSection
                if !thumbnailPeople.isEmpty { thumbnailStrip }
                if showsRechoosingProgress { rechoosingIndicator }
                personList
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
        .task {
            guard case .loading = images.shared else { return }
            // Two steps: the shared picture (and its outlines) appears as soon as it decodes, then the thumbnails
            // for people not in it fill in one by one.
            let shared = await Self.loadShared(for: presentation, videoURL: videoURL, provider: frameImages)
            guard !Task.isCancelled else { return }
            images.shared = shared
            await Self.loadThumbnails(for: presentation, videoURL: videoURL, provider: frameImages) { id, image in
                images.thumbnails[id] = image
            }
        }
    }

    // MARK: Picture

    @ViewBuilder private var imageSection: some View {
        let state = images.shared
        switch imageArea(for: state) {
        case .loading:
            pictureBox {
                ProgressView()
                    .tint(.white)
            }
        case .image:
            if case .loaded(let image) = state {
                pictureBox {
                    GeometryReader { geometry in
                        picture(image, size: geometry.size)
                    }
                }
            }
        case .unavailable(let message):
            // The list below is the way to choose; no empty black box.
            Label(message, systemImage: "photo.badge.exclamationmark")
                .font(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(message)
        }
    }

    /// A full-width black box with the video's aspect, its height capped so the list stays reachable.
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
    private func picture(_ image: CGImage, size: CGSize) -> some View {
        let layout = layout(in: size)
        let rect = layout.videoRect ?? CGRect(origin: .zero, size: size)
        return ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            outlines(layout, size: size)
                .accessibilityHidden(true)
            // The single tap target, in its own (= the image area's) coordinate space; not clipped to `rect`.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    handleTap(at: point, in: size, imageState: images.shared)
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

    // MARK: Thumbnails (people not in the shared frame)

    private var thumbnailStrip: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(thumbnailPeople) { person in
                    Button { select(person.id) } label: {
                        thumbnail(for: person)
                    }
                    .buttonStyle(.plain)
                    .disabled(isRechoosing)
                }
            }
        }
        // The list below is the VoiceOver path (one element per person); the strip would duplicate it.
        .accessibilityHidden(true)
    }

    private func thumbnail(for person: PersonPickerPresentation.Person) -> some View {
        let color = Self.color(forIndex: person.colorIndex)
        let width = Self.thumbnailHeight * CGFloat(boxAspect)
        return VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let image = images.thumbnails[person.id] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Color.black
                    }
                }
                .frame(width: width, height: Self.thumbnailHeight)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 3))
                NumberBadge(number: person.number, color: color)
                    .frame(width: Self.badgeSize.width, height: Self.badgeSize.height)
                    .padding(4)
            }
            Text(person.label)
                .font(.caption)
        }
        .opacity(isRechoosing ? 0.5 : 1)
    }

    // MARK: Re-run and list

    private var rechoosingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(rechoosingText)
                .font(.callout)
        }
        .accessibilityElement(children: .combine)
    }

    private var personList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                Button { select(row.id) } label: {
                    HStack(spacing: 12) {
                        NumberBadge(number: row.number, color: Self.color(forIndex: row.colorIndex))
                            .frame(width: Self.badgeSize.width, height: Self.badgeSize.height)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.label)
                                .font(.body)
                            if let hint = row.accessibilityHint {
                                Text(hint)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .disabled(!row.isEnabled)
                .accessibilityLabel(row.accessibilityLabel)
                .accessibilityHint(ifPresent: row.accessibilityHint)
            }
        }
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

private extension View {
    /// `.accessibilityHint(hint)` only when there is one (no empty hint otherwise).
    @ViewBuilder func accessibilityHint(ifPresent hint: String?) -> some View {
        if let hint { accessibilityHint(hint) } else { self }
    }
}
