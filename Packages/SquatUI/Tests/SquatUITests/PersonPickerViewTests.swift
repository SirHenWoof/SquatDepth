import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Picker cards (T5): `PersonPickerView` as a grid of person cards, an in-view full-frame mode, its Copy and its
// accessibility. (History: milestone 5 P9 built the single-frame picker; the shared frame, thumbnails and the
// button list are gone.)
//
// CONTRACT (pure seams on the view; no test runs `.task` / `.onAppear`, so image state is passed in through
// `initialImages` and the full-frame mode through `initialFullFrameFor`; the card loading itself is pinned by
// PersonCardLoaderTests)
//  * `PersonPickerView(presentation:selection:contentAspect:videoURL:isRechoosing:frameImages:initialImages:
//    initialFullFrameFor:onChoose:onNoneOfThese:)`. `initialImages: Images` carries `cards: [TrackID: ImageState]`
//    (keyed by id because delivery order is not guaranteed; a missing key = still loading) and `fullFrame`.
//  * Text: `title`, `instructions == Copy.personPickerInstructions`, `noneOfTheseLabel`, `rechoosingText`,
//    `seeFullFrameLabel == Copy.seeFullFrameButton`, `backToPeopleLabel == Copy.backToPeopleButton`,
//    `fullFrameInstructionsText == Copy.fullFrameInstructions`, `cardUnavailableText == Copy.cardUnavailable`.
//  * `cards: [CardItem]`: exactly one per person, presentation order: id, number, label, accessibilityLabel (from
//    the person), accessibilityHint == `Copy.personCardAccessibilityHint`, colorIndex, `isEnabled == !isRechoosing`,
//    `accessibilityActions == [.choose, .named(Copy.seeFullFrameButton)]` (the default action is choose).
//  * `perform(_:for:)`: `.choose` -> `select(id)`; `.named(Copy.seeFullFrameButton)` -> returns the new full-frame
//    focus (`openedFullFrame`), else nil; nothing while rechoosing.
//  * `select(id)`: `onChoose(id)` once, not while rechoosing, not for an unknown id. A failed card is selectable.
//  * `cardArea(for: id)`: `.loading` (also with no entry) / `.image` / `.unavailable(label: Copy.cardUnavailable)`,
//    independent per id.
//  * Full-frame mode (the view's `@State fullFrameFor`; pure transitions here): `canOpenFullFrame(for:)` is false
//    while rechoosing or for an unknown id / a person without a full frame, and does NOT depend on any image state
//    (opening while loading is fine). `openedFullFrame(id, current:)` -> `id` when it can open, else `current`.
//    `closedFullFrame(from:)` -> nil.
//  * Full frame content: `fullFramePeople(for: focus)` = one `CardItem` per person in `presentation.fullFrame(for:
//    focus).people` (the VoiceOver path); `fullFrameLayout(for:in:)` = `PersonPickerLayout(people: ff.people,
//    frameIndex: ff.frameIndex, selection:, viewSize:, contentAspect:)`; `fullFrameTapTarget`/`handleFullFrameTap`
//    = `hitTest` on that layout, only with a `.loaded` image and no re-run in flight.
//  * Removed: `Copy.personNotInPictureHint`, `Copy.pickerImageUnavailable`, `Person.isInSharedFrame/frameTime`,
//    `presentation.frame/frameTime`, `PersonPickerLayout.init(presentation:...)`, `thumbnailPeople`, `loadImages`,
//    `loadThumbnails`, `loadShared`, `rows`, and the old single-frame `layout(in:)`/`tapTarget`/`handleTap`.
// FAILING FIRST: every new seam above is a stub.

// MARK: - Scenes

enum PickerScenes {
    /// Two real squatters (ambiguous, both pickable).
    static func two(url: URL = URL(fileURLWithPath: "/fake/imports/two.mov")) -> AnalysisSession {
        PersonScenes.session(PersonScenes.ambiguousCandidates, url: url)
    }

    /// Two real squatters who never share a frame: each person's full frame shows only themselves.
    static func split() -> AnalysisSession {
        var a = SyntheticLifter()
        a.cx = 0.25
        a.depths = [0.4, 0.4, 0.4]
        var b = SyntheticLifter()
        b.cx = 0.75
        b.depths = [0.4, 0.4, 0.4]
        let total = a.totalDuration
        a.absent = [(total * 0.55)...(total + 1)]
        b.absent = [0...(total * 0.6)]
        return SyntheticScene.session(SyntheticScene.candidates([a, b], originalStart: 2.5))
    }

    /// `count` real squatters side by side (all in view the whole clip).
    static func real(count: Int) -> AnalysisSession {
        let lifters = (0..<count).map { i -> SyntheticLifter in
            var l = SyntheticLifter()
            l.cx = 0.1 + 0.8 * Double(i) / Double(max(count - 1, 1))
            l.depths = [0.4, 0.4]
            return l
        }
        return SyntheticScene.session(SyntheticScene.candidates(lifters))
    }

    static let frameIndex = 1

    /// `count` hand-built people side by side, each with a card at `frameIndex` (time `cardTime`), boxes explicit.
    /// `fullFrame(for:)` of a hand-built presentation lists only the focus person (the rest of its state is private
    /// to the real initializer): use real sessions for multi-person full frames.
    static func handBuilt(
        count: Int, aspect: Double = 16.0 / 9.0, boxes: [TrackID: NormalizedBox] = [:]
    ) -> (PersonPickerPresentation, SubjectSelection) {
        let ids = Array(0..<count)
        let width = 0.8 / Double(max(count, 1))
        var boxOf: [TrackID: NormalizedBox] = [:]
        let tracks = ids.map { id -> SubjectTrack in
            let minX = 0.1 + Double(id) * width
            let box = boxes[id] ?? NormalizedBox(minX: minX + 0.01, minY: 0.15, maxX: minX + width - 0.01, maxY: 0.75)
            boxOf[id] = box
            let cx = (box.minX + box.maxX) / 2, cy = (box.minY + box.maxY) / 2
            let detection = PersonDetection(joints: [
                .leftHip: Keypoint(x: cx - 0.01, y: cy, confidence: 0.9),
                .rightHip: Keypoint(x: cx + 0.01, y: cy, confidence: 0.9),
            ])
            return SubjectTrack(
                id: id, detections: [frameIndex: detection], boxes: [frameIndex: TrackBox(person: box, lowerBody: nil)])
        }
        let selection = SubjectSelection(
            tracks: tracks, scores: [:], autoChoice: nil, status: .ambiguous, imageAspectRatio: aspect)
        var p = PersonPickerPresentation(session: Fixtures.session(status: .ambiguous), returnsToResults: false)
        p.people = ids.map { id in
            let n = id + 1
            let position = PersonPickerPresentation.position(index: id, count: count)
            return PersonPickerPresentation.Person(
                id: id, number: n, label: Copy.personLabel(n),
                accessibilityLabel: Copy.personAccessibilityLabel(n, position: position), position: position,
                colorIndex: id,
                card: .init(frameIndex: frameIndex, time: cardTime, basis: .clearest, box: boxOf[id]))
        }
        return (p, selection)
    }

    static let cardTime: TimeInterval = 0.5
    static let url = URL(fileURLWithPath: "/fake/imports/picker.mov")

    static func image(width: Int = 640, height: Int = 360) -> CGImage {
        // Force-try: a 640x360 sRGB bitmap context cannot fail on macOS.
        try! FakeFrameImageProvider.solidImage(width: width, height: height, color: .blue)
    }

    static func card(_ color: ColorClipWriter.RGB = .blue) -> CGImage {
        try! FakeFrameImageProvider.solidImage(width: 360, height: 480, color: color)
    }

    /// Every person's card loaded.
    static func loadedCards(_ people: [PersonPickerPresentation.Person]) -> [TrackID: PersonPickerView.ImageState] {
        Dictionary(uniqueKeysWithValues: people.map { ($0.id, PersonPickerView.ImageState.loaded(card())) })
    }
}

/// Records the picker's callbacks.
@MainActor
final class PickerCallbacks {
    var chosen: [TrackID] = []
    var dismissed = 0
}

@MainActor
func pickerView(
    _ presentation: PersonPickerPresentation, _ selection: SubjectSelection, aspect: Double = 16.0 / 9.0,
    isRechoosing: Bool = false, images: PersonPickerView.Images = PersonPickerView.Images(),
    fullFrameFor: TrackID? = nil,
    provider: any FrameImageProviding = FakeFrameImageProvider(), callbacks: PickerCallbacks = PickerCallbacks()
) -> PersonPickerView {
    PersonPickerView(
        presentation: presentation, selection: selection, contentAspect: aspect, videoURL: PickerScenes.url,
        isRechoosing: isRechoosing, frameImages: provider, initialImages: images, initialFullFrameFor: fullFrameFor,
        onChoose: { callbacks.chosen.append($0) }, onNoneOfThese: { callbacks.dismissed += 1 })
}

@MainActor
func pickerView(
    session: AnalysisSession, isRechoosing: Bool = false, images: PersonPickerView.Images = PersonPickerView.Images(),
    fullFrameFor: TrackID? = nil, callbacks: PickerCallbacks = PickerCallbacks()
) -> PersonPickerView {
    pickerView(
        PersonPickerPresentation(session: session, returnsToResults: false), session.selection,
        aspect: session.candidates.imageAspectRatio, isRechoosing: isRechoosing, images: images,
        fullFrameFor: fullFrameFor, callbacks: callbacks)
}

private func isLoading(_ s: PersonPickerView.ImageState) -> Bool { if case .loading = s { true } else { false } }

// MARK: - Picker contract

@MainActor
@Suite("PersonPickerView")
struct PersonPickerViewTests {
    @Test func textComesFromCopy() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let v = pickerView(p, s)
        #expect(v.title == Copy.personPickerTitle)
        #expect(v.instructions == Copy.personPickerInstructions)
        #expect(v.noneOfTheseLabel == Copy.noneOfTheseButton)
        #expect(v.rechoosingText == Copy.rechoosingLabel)
        #expect(v.seeFullFrameLabel == Copy.seeFullFrameButton)
        #expect(v.backToPeopleLabel == Copy.backToPeopleButton)
        #expect(v.fullFrameInstructionsText == Copy.fullFrameInstructions)
        #expect(v.cardUnavailableText == Copy.cardUnavailable)
        #expect(!v.seeFullFrameLabel.isEmpty && !v.backToPeopleLabel.isEmpty && !v.cardUnavailableText.isEmpty)
    }

    @Test func thePresentationIsStoredAsGiven() {
        let session = PickerScenes.two()
        let p = PersonPickerPresentation(session: session, returnsToResults: true)
        let v = pickerView(p, session.selection)
        #expect(v.presentation == p)
    }

    // MARK: Palette

    @Test func paletteHasAtLeastSixDistinctColours() {
        let palette = PersonPickerView.palette
        #expect(palette.count >= 6)
        #expect(palette.count >= SubjectSelection.maxPickableTracks, "one colour per pickable person")
        #expect(Set(palette).count == palette.count, "colours are distinct")
    }

    @Test func colorForIndexIsThePaletteSlotAndNeverTraps() throws {
        let palette = PersonPickerView.palette
        try #require(!palette.isEmpty)
        for i in palette.indices { #expect(PersonPickerView.color(forIndex: i) == palette[i], "slot \(i)") }
        for i in [-1, -7, palette.count, 100] {
            #expect(palette.contains(PersonPickerView.color(forIndex: i)), "index \(i) wraps into the palette")
        }
        let six = (0..<6).map(PersonPickerView.color(forIndex:))
        #expect(Set(six).count == 6, "six people get six different colours")
    }

    // MARK: Cards (the VoiceOver path)

    @Test func oneCardPerPersonWithTheRightFieldsInOrder() throws {
        for count in [2, 3, 6] {
            let (p, s) = PickerScenes.handBuilt(count: count)
            let cards = pickerView(p, s).cards
            #expect(cards.count == p.people.count, "\(count): exactly one card per person")
            #expect(cards.map(\.id) == p.people.map(\.id))
            #expect(Set(cards.map(\.id)).count == cards.count)
            for (card, person) in zip(cards, p.people) {
                #expect(card.number == person.number)
                #expect(card.label == Copy.personLabel(person.number))
                #expect(card.accessibilityLabel == person.accessibilityLabel)
                #expect(card.accessibilityLabel == Copy.personAccessibilityLabel(person.number, position: person.position))
                #expect(card.accessibilityHint == Copy.personCardAccessibilityHint)
                #expect(!card.accessibilityHint.isEmpty)
                #expect(card.colorIndex == person.colorIndex)
                #expect(card.isEnabled)
            }
        }
    }

    @Test func realScenesGiveOneCardPerPickablePerson() throws {
        let session = PickerScenes.real(count: 3)
        let p = PersonPickerPresentation(session: session, returnsToResults: false)
        try #require(p.people.count == 3, "setup")
        let cards = pickerView(session: session).cards
        #expect(cards.map(\.id) == p.people.map(\.id))
        #expect(cards.map(\.colorIndex) == [0, 1, 2])
    }

    @Test func cardsAreDisabledExactlyWhileRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        #expect(pickerView(p, s, isRechoosing: false).cards.allSatisfy { $0.isEnabled })
        let busy = pickerView(p, s, isRechoosing: true).cards
        #expect(busy.count == 3)
        #expect(busy.allSatisfy { !$0.isEnabled })
    }

    @Test func accessibilityActionsAreExactlyChooseThenSeeFullFrame() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        for card in pickerView(p, s).cards {
            #expect(card.accessibilityActions == [.choose, .named(Copy.seeFullFrameButton)], "\(card.label)")
        }
        #expect(!Copy.seeFullFrameButton.isEmpty)
    }

    @Test func cardsKeepTheirAccessibilityWhileRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let cards = pickerView(p, s, isRechoosing: true).cards
        #expect(cards.map(\.accessibilityLabel) == p.people.map(\.accessibilityLabel))
        #expect(cards.allSatisfy { $0.accessibilityActions.count == 2 })
    }

    // MARK: Actions

    @Test func selectChoosesOnceWhenNotRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, callbacks: calls)
        v.select(1)
        #expect(calls.chosen == [1])
        v.select(99)
        #expect(calls.chosen == [1], "an id that is not one of the people is ignored")
        #expect(calls.dismissed == 0)
    }

    @Test func selectDoesNothingWhileRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        pickerView(p, s, isRechoosing: true, callbacks: calls).select(0)
        #expect(calls.chosen.isEmpty, "no pick while a re-run is in flight")
    }

    @Test func theChooseAccessibilityActionSelectsOnce() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, callbacks: calls)
        #expect(v.perform(.choose, for: 1) == nil, "choosing does not open the full frame")
        #expect(calls.chosen == [1])
    }

    @Test func theSeeFullFrameAccessibilityActionOpensTheFullFrameWithoutChoosing() {
        let session = PickerScenes.real(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(session: session, callbacks: calls)
        let id = v.presentation.people[1].id
        #expect(v.perform(.named(Copy.seeFullFrameButton), for: id) == id)
        #expect(calls.chosen.isEmpty)
        #expect(v.perform(.named("something else"), for: id) == nil, "unknown named actions do nothing")
    }

    @Test func accessibilityActionsDoNothingWhileRechoosing() {
        let session = PickerScenes.real(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(session: session, isRechoosing: true, callbacks: calls)
        let id = v.presentation.people[0].id
        #expect(v.perform(.choose, for: id) == nil)
        #expect(v.perform(.named(Copy.seeFullFrameButton), for: id) == nil)
        #expect(calls.chosen.isEmpty)
    }

    @Test func rechoosingShowsTheSpinnerAndKeepsNoneOfTheseEnabled() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let busy = pickerView(p, s, isRechoosing: true, callbacks: calls)
        #expect(busy.showsRechoosingProgress)
        #expect(busy.isNoneOfTheseEnabled, "None of these stays enabled")
        busy.noneOfThese()
        #expect(calls.dismissed == 1, "None of these drops the re-run")
        #expect(!pickerView(p, s).showsRechoosingProgress)
    }

    @Test func notRechoosingNoneOfTheseWorks() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, callbacks: calls)
        #expect(v.isNoneOfTheseEnabled)
        v.noneOfThese()
        #expect(calls.dismissed == 1)
        #expect(calls.chosen.isEmpty)
    }

    // MARK: Per-card image states

    @Test func eachCardHasItsOwnStateKeyedById() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        let images = PersonPickerView.Images(cards: [0: .loaded(PickerScenes.card()), 1: .failed, 2: .loading])
        let v = pickerView(p, s, images: images)
        #expect(v.cardArea(for: 0) == .image)
        #expect(v.cardArea(for: 1) == .unavailable(label: Copy.cardUnavailable))
        #expect(v.cardArea(for: 2) == .loading)
    }

    @Test func aCardWithNoEntryYetIsLoading() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        // Out-of-order delivery: person 3 (id 2) arrived before person 2 (id 1).
        let v = pickerView(p, s, images: .init(cards: [2: .loaded(PickerScenes.card())]))
        #expect(v.cardArea(for: 0) == .loading)
        #expect(v.cardArea(for: 1) == .loading)
        #expect(v.cardArea(for: 2) == .image)
        #expect(v.cardArea(for: 99) == .loading, "an unknown id is just 'no entry'")
    }

    @Test func oneFailedCardDoesNotAffectTheOthers() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        let v = pickerView(p, s, images: .init(cards: [0: .loaded(PickerScenes.card()), 1: .failed, 2: .loaded(PickerScenes.card())]))
        #expect(v.cardArea(for: 0) == .image && v.cardArea(for: 2) == .image)
        #expect(v.cardArea(for: 1) != .image)
    }

    @Test func aFailedCardIsStillSelectableAndEnabled() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, images: .init(cards: [0: .failed, 1: .failed]), callbacks: calls)
        #expect(v.cards.allSatisfy { $0.isEnabled })
        #expect(v.cards.allSatisfy { $0.accessibilityActions == [.choose, .named(Copy.seeFullFrameButton)] })
        v.select(0)
        #expect(calls.chosen == [0])
        #expect(v.perform(.choose, for: 1) == nil)
        #expect(calls.chosen == [0, 1])
    }

    @Test func theFailedLabelIsACopyString() {
        #expect(!Copy.cardUnavailable.isEmpty)
        #expect(CopySource.containsLiteral(Copy.cardUnavailable))
    }

    // MARK: Full-frame mode

    @Test func openingTheFullFrameSetsTheModeAndBackClearsIt() {
        let session = PickerScenes.real(count: 2)
        let v = pickerView(session: session)
        let a = v.presentation.people[0].id, b = v.presentation.people[1].id
        #expect(v.canOpenFullFrame(for: a))
        #expect(v.openedFullFrame(a, current: nil) == a)
        #expect(v.openedFullFrame(b, current: nil) == b)
        #expect(v.closedFullFrame(from: a) == nil)
        #expect(v.closedFullFrame(from: nil) == nil)
    }

    @Test func openingIsAllowedWhileTheCardOrTheFullFrameIsStillLoading() {
        let session = PickerScenes.real(count: 2)
        let id = PersonPickerPresentation(session: session, returnsToResults: false).people[0].id
        for images in [PersonPickerView.Images(), .init(cards: [id: .loading], fullFrame: .loading),
                       .init(cards: [id: .failed], fullFrame: .failed)] {
            let v = pickerView(session: session, images: images)
            #expect(v.canOpenFullFrame(for: id))
            #expect(v.openedFullFrame(id, current: nil) == id)
        }
    }

    @Test func openingIsDisabledWhileRechoosing() {
        let session = PickerScenes.real(count: 2)
        let v = pickerView(session: session, isRechoosing: true)
        let id = v.presentation.people[0].id
        #expect(!v.canOpenFullFrame(for: id))
        #expect(v.openedFullFrame(id, current: nil) == nil, "stays in cards mode")
    }

    @Test func openingForAnUnknownIdDoesNothing() {
        let v = pickerView(session: PickerScenes.real(count: 2))
        #expect(!v.canOpenFullFrame(for: 999))
        #expect(v.openedFullFrame(999, current: nil) == nil)
    }

    @Test func aPersonWithoutACardCannotOpenAFullFrame() {
        var (p, s) = PickerScenes.handBuilt(count: 2)
        p.people[0].card = nil
        let v = pickerView(p, s)
        #expect(!v.canOpenFullFrame(for: 0))
        #expect(v.canOpenFullFrame(for: 1))
    }

    // MARK: Full-frame content and taps

    @Test func fullFramePeopleAreOneElementPerPersonPresentThere() throws {
        let session = PickerScenes.real(count: 3)
        let v = pickerView(session: session)
        let focus = try #require(v.presentation.people.first?.id)
        let ff = try #require(v.presentation.fullFrame(for: focus))
        try #require(ff.people.count >= 2, "setup: the lifters share the card frame")
        let items = v.fullFramePeople(for: focus)
        #expect(items.map(\.id) == ff.people.map(\.id))
        #expect(items.map(\.accessibilityLabel) == ff.people.map(\.accessibilityLabel))
        #expect(items.map(\.colorIndex) == ff.people.map(\.colorIndex))
        #expect(items.allSatisfy { $0.isEnabled })
        #expect(pickerView(session: session, isRechoosing: true).fullFramePeople(for: focus).allSatisfy { !$0.isEnabled })
    }

    @Test func aFullFrameShowsOnlyThePeopleDetectedAtThatFrame() throws {
        let session = PickerScenes.split()
        let v = pickerView(session: session)
        for person in v.presentation.people {
            #expect(v.fullFramePeople(for: person.id).map(\.id) == [person.id], "the other person is absent there")
            let layout = try #require(v.fullFrameLayout(for: person.id, in: CGSize(width: 390, height: 300)))
            #expect(layout.entries.map(\.id) == [person.id])
        }
    }

    @Test func fullFrameLayoutIsThePeopleAtThatFrameInTheGivenSize() throws {
        let session = PickerScenes.real(count: 2)
        let v = pickerView(session: session)
        let focus = try #require(v.presentation.people.first?.id)
        let ff = try #require(v.presentation.fullFrame(for: focus))
        for size in [CGSize(width: 390, height: 300), CGSize(width: 300, height: 600)] {
            let expected = PersonPickerLayout(
                people: ff.people, frameIndex: ff.frameIndex, selection: session.selection, viewSize: size,
                contentAspect: session.candidates.imageAspectRatio)
            #expect(v.fullFrameLayout(for: focus, in: size) == expected, "\(size)")
            #expect(!expected.entries.isEmpty, "setup")
        }
        #expect(v.fullFrameLayout(for: 999, in: CGSize(width: 390, height: 300)) == nil, "unknown focus")
    }

    @Test func fullFrameTapsPickThePersonUnderThePoint() throws {
        let session = PickerScenes.real(count: 3)
        let calls = PickerCallbacks()
        let v = pickerView(session: session, callbacks: calls)
        let focus = try #require(v.presentation.people.first?.id)
        let size = CGSize(width: 390, height: 300)
        let layout = try #require(v.fullFrameLayout(for: focus, in: size))
        try #require(layout.entries.count >= 2, "setup")
        let loaded = PersonPickerView.ImageState.loaded(PickerScenes.image())
        for entry in layout.entries {
            #expect(v.fullFrameTapTarget(at: entry.anchor, in: size, focus: focus, imageState: loaded) == entry.id)
        }
        let miss = CGPoint(x: 1, y: 1)
        try #require(layout.hitTest(miss) == nil, "setup: corner is outside every outline")
        v.handleFullFrameTap(at: miss, in: size, focus: focus, imageState: loaded)
        #expect(calls.chosen.isEmpty, "a miss does nothing")
        let last = try #require(layout.entries.last)
        v.handleFullFrameTap(at: last.anchor, in: size, focus: focus, imageState: loaded)
        #expect(calls.chosen == [last.id], "a hit chooses exactly that person, once")
    }

    @Test func fullFrameTapsDoNothingWhileRechoosing() throws {
        let session = PickerScenes.real(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(session: session, isRechoosing: true, callbacks: calls)
        let focus = try #require(v.presentation.people.first?.id)
        let size = CGSize(width: 390, height: 300)
        let entry = try #require(v.fullFrameLayout(for: focus, in: size)?.entries.first, "setup")
        let loaded = PersonPickerView.ImageState.loaded(PickerScenes.image())
        #expect(v.fullFrameTapTarget(at: entry.anchor, in: size, focus: focus, imageState: loaded) == nil)
        v.handleFullFrameTap(at: entry.anchor, in: size, focus: focus, imageState: loaded)
        #expect(calls.chosen.isEmpty)
    }

    @Test func fullFrameTapsDoNothingBeforeTheImageHasLoaded() throws {
        let session = PickerScenes.real(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(session: session, callbacks: calls)
        let focus = try #require(v.presentation.people.first?.id)
        let size = CGSize(width: 390, height: 300)
        let entry = try #require(v.fullFrameLayout(for: focus, in: size)?.entries.first, "setup")
        for state in [PersonPickerView.ImageState.loading, .failed] {
            #expect(v.fullFrameTapTarget(at: entry.anchor, in: size, focus: focus, imageState: state) == nil, "\(state)")
            v.handleFullFrameTap(at: entry.anchor, in: size, focus: focus, imageState: state)
        }
        #expect(calls.chosen.isEmpty, "no outlines are drawn, so nothing is tappable")
    }

    @Test func fullFrameTapsAreNotClippedToTheVideoRect() throws {
        // Portrait image (aspect 0.5) in a 400 x 400 overlay: video rect x 100...300. A tiny person at the left edge
        // gets a 44 pt hit rect that reaches into the pillarbox; a tap there must still choose them.
        let tiny = NormalizedBox(minX: 0.0, minY: 0.40, maxX: 0.02, maxY: 0.44)
        let (p, s) = PickerScenes.handBuilt(count: 2, aspect: 0.5, boxes: [0: tiny])
        let calls = PickerCallbacks()
        let v = pickerView(p, s, aspect: 0.5, callbacks: calls)
        let size = CGSize(width: 400, height: 400)
        let layout = try #require(v.fullFrameLayout(for: 0, in: size))
        let videoRect = try #require(layout.videoRect)
        let entry = try #require(layout.entries.first { $0.id == 0 })
        let point = CGPoint(x: entry.hitRect.minX + 1, y: entry.hitRect.midY)
        try #require(point.x < videoRect.minX, "setup: the point is in the pillarbox (\(point), \(videoRect))")
        try #require(layout.hitTest(point) == 0, "setup")
        let loaded = PersonPickerView.ImageState.loaded(PickerScenes.image(width: 360, height: 720))
        #expect(v.fullFrameTapTarget(at: point, in: size, focus: 0, imageState: loaded) == 0)
        v.handleFullFrameTap(at: point, in: size, focus: 0, imageState: loaded)
        #expect(calls.chosen == [0])
    }

    // MARK: Accessibility wiring (source; the modifiers cannot be read back from a view value)

    private func viewSource() throws -> String {
        try String(
            contentsOf: CopyLintTests.sources.appendingPathComponent("Views/PersonPickerView.swift"), encoding: .utf8)
    }

    @Test func cardsAreOneAccessibilityElementWithTheButtonTraitAndTheNamedAction() throws {
        let text = try viewSource()
        #expect(text.contains(".accessibilityElement(children: .ignore)"), "one element per card")
        #expect(text.contains(".isButton"), "the card has the button trait")
        #expect(text.contains(".accessibilityAction(named: Copy.seeFullFrameButton)")
            || text.contains(".accessibilityAction(named: seeFullFrameLabel)"), "'See full frame' is a named action")
        #expect(text.contains("accessibilityHint"), "the card hint is spoken")
    }

    @Test func imagesBadgeOutlinesAndTheVisualFullFrameButtonAreHiddenFromAccessibility() throws {
        let text = try viewSource()
        #expect(text.contains(".accessibilityHidden(true)"))
        #expect(text.components(separatedBy: ".accessibilityHidden(true)").count - 1 >= 3,
                "images/badge, the visual See full frame button and the full-frame outlines are hidden")
    }

    @Test func thePickerIsNoLongerAThumbnailAndListPicker() throws {
        let text = try viewSource()
        for gone in ["thumbnailStrip", "thumbnailPeople", "personList", "loadThumbnails", "loadImages", "loadShared"] {
            #expect(!text.contains(gone), "\(gone) belongs to the removed single-frame picker")
        }
    }

    // MARK: Badge

    @Test func badgeIsClampedOnScreen() {
        let bounds = CGSize(width: 400, height: 300)
        let badge = CGSize(width: 28, height: 20)
        let points = [CGPoint(x: 200, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 300), CGPoint(x: -50, y: -50),
                      CGPoint(x: 450, y: 500), CGPoint(x: 5, y: 150), CGPoint(x: 398, y: 2)]
        for lp in points {
            let c = PersonPickerView.badgeCenter(labelPoint: lp, badgeSize: badge, in: bounds)
            let rect = CGRect(x: c.x - badge.width / 2, y: c.y - badge.height / 2, width: badge.width, height: badge.height)
            #expect(rect.minX >= -1e-9 && rect.minY >= -1e-9 && rect.maxX <= bounds.width + 1e-9
                && rect.maxY <= bounds.height + 1e-9, "label point \(lp) -> badge \(rect) leaves the screen")
        }
        let inside = CGPoint(x: 200, y: 150)
        let c = PersonPickerView.badgeCenter(labelPoint: inside, badgeSize: badge, in: bounds)
        #expect(abs(c.x - inside.x) < 1e-9, "an on-screen badge keeps its x")
        #expect(abs(c.y - inside.y) <= badge.height, "an on-screen badge stays at the outline's top edge")
    }
}

// MARK: - Copy and removed API

@Suite("Picker cards copy and removed API")
struct PickerCardsCopyTests {
    @Test func newAndChangedStrings() {
        #expect(Copy.personPickerInstructions == "Tap a person to analyze.")
        #expect(Copy.seeFullFrameButton == "See full frame")
        #expect(Copy.backToPeopleButton == "Back to people")
        for (name, s) in [("fullFrameInstructions", Copy.fullFrameInstructions), ("cardUnavailable", Copy.cardUnavailable),
                          ("personCardAccessibilityHint", Copy.personCardAccessibilityHint)] {
            #expect(!s.trimmingCharacters(in: .whitespaces).isEmpty, "\(name) is empty")
        }
    }

    @Test func everyNewStringIsALiteralInCopy() {
        for s in [Copy.personPickerInstructions, Copy.seeFullFrameButton, Copy.backToPeopleButton,
                  Copy.fullFrameInstructions, Copy.cardUnavailable, Copy.personCardAccessibilityHint] {
            #expect(CopySource.containsLiteral(s), "'\(s)' must be a literal in Copy.swift")
        }
    }

    @Test func fullFrameInstructionsTellTheUserToTapAPersonAndTheHintMentionsTheAction() {
        #expect(Copy.fullFrameInstructions.lowercased().contains("tap"))
        #expect(Copy.cardUnavailable.count <= 40, "a short label for a failed card")
    }

    /// Non-comment source lines of every file under Sources/SquatUI.
    private func codeLines() throws -> [(file: String, text: String)] {
        let root = CopyLintTests.sources
        var out: [(String, String)] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("//") { continue }
                out.append((url.lastPathComponent, line))
            }
        }
        return out
    }

    @Test func removedMembersAreGoneFromTheSources() throws {
        let lines = try codeLines()
        for gone in ["personNotInPictureHint", "pickerImageUnavailable", "isInSharedFrame", "thumbnailPeople",
                     "loadThumbnails"] {
            let hits = lines.filter { $0.text.contains(gone) }.map(\.file)
            #expect(hits.isEmpty, "\(gone) must be removed; still in \(Set(hits))")
        }
        let frameTime = lines.filter { $0.text.range(of: #"\bframeTime\b"#, options: .regularExpression) != nil }
        #expect(frameTime.isEmpty, "Person.frameTime / presentation.frameTime must be removed; in \(Set(frameTime.map(\.file)))")
        let frame = lines.filter {
            $0.file == "PersonPickerPresentation.swift"
                && $0.text.range(of: #"\bvar frame\b|\bframe: PickerFrame|\bpresentation\.frame\b"#, options: .regularExpression) != nil
        }
        #expect(frame.isEmpty, "presentation.frame must be removed: \(frame.map(\.text))")
    }

    @Test func theOldLayoutInitWrapperIsGone() throws {
        let url = CopyLintTests.sources.appendingPathComponent("Overlay/PersonPickerLayout.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("presentation: PersonPickerPresentation"), "init(presentation:...) must be removed")
    }

    /// The copy-lint test does not flag dead Copy entries, so pin the picker's: each is used by a view.
    @Test func everyPickerStringIsUsedByAView() throws {
        let views = CopyLintTests.sources.appendingPathComponent("Views")
        var all = ""
        for url in try FileManager.default.contentsOfDirectory(at: views, includingPropertiesForKeys: nil)
        where url.pathExtension == "swift" {
            all += try String(contentsOf: url, encoding: .utf8)
        }
        for name in ["personPickerTitle", "personPickerInstructions", "noneOfTheseButton", "rechoosingLabel",
                     "seeFullFrameButton", "backToPeopleButton", "fullFrameInstructions", "cardUnavailable",
                     "personCardAccessibilityHint"] {
            #expect(all.contains("Copy.\(name)"), "Copy.\(name) is not used by any view (dead entry)")
        }
    }
}

// MARK: - RootView routing

@MainActor
@Suite("RootView person picker routing", .timeLimit(.minutes(1)))
struct RootViewPersonPickerTests {
    struct Rig {
        let model: AnalysisViewModel
        let importer: FakeImporter
        let provider: FakeFrameImageProvider
        let session: AnalysisSession
        @MainActor var root: RootView { RootView(viewModel: model, store: importer, frameImages: provider) }
    }

    func ambiguousRig(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Rig {
        let importer = FakeImporter()
        let analyzer = FakeAnalyzer()
        let model = AnalysisViewModel(analyzer: analyzer, importer: importer,
                                      playback: PlaybackModel(player: FakePlayer(), buildTimeline: { _ in .mismatch }))
        let amb = PickerScenes.two(url: importer.copyURL(1))
        try #require(amb.selection.status == .ambiguous && amb.selection.pickableTracks().count >= 2, "setup",
                     sourceLocation: sourceLocation)
        model.importVideo(from: URL(fileURLWithPath: "/fake/source.mov"))
        await analyzer.waitForCalls(1)
        analyzer.complete(amb)
        let ok = await waitForPhase(model, "person picker") { $0.isChoosingPerson || $0.session != nil }
        try #require(ok && model.phase.isChoosingPerson, "setup: an ambiguous run opens the picker",
                     sourceLocation: sourceLocation)
        return Rig(model: model, importer: importer, provider: FakeFrameImageProvider(), session: amb)
    }

    @Test func choosingPersonBuildsThePickerFromThePhase() async throws {
        let rig = try await ambiguousRig()
        let picker = try #require(rig.root.personPicker, "the picker is shown in .choosingPerson")
        #expect(picker.presentation == PersonPickerPresentation(session: rig.session, returnsToResults: false))
        #expect(picker.selection == rig.session.selection)
        #expect(picker.videoURL == rig.session.videoURL)
        #expect(picker.contentAspect == rig.session.candidates.imageAspectRatio)
        #expect(!picker.isRechoosing)
        #expect((picker.frameImages as? FakeFrameImageProvider) === rig.provider, "the injected provider is used")
        await rig.model.waitForInFlightWork()
    }

    @Test func pickerActionsDriveTheModel() async throws {
        let rig = try await ambiguousRig()
        let picker = try #require(rig.root.personPicker)
        let id = try #require(picker.presentation.people.last?.id)
        picker.onChoose(id)
        #expect(rig.model.isRechoosing, "onChoose -> model.choosePerson")
        #expect(rig.root.personPicker?.isRechoosing == true, "the picker reflects isRechoosing")
        rig.root.personPicker?.onNoneOfThese()
        #expect(rig.model.phase.session != nil, "onNoneOfThese -> model.dismissChoice (back to results)")
        #expect(!rig.model.isRechoosing)
        #expect(rig.root.personPicker == nil, "no picker outside .choosingPerson")
        await rig.model.waitForInFlightWork()
    }

    @Test func changePersonFromResultsReturnsToResults() async throws {
        let rig = try await ambiguousRig()
        rig.model.dismissChoice()
        try #require(rig.model.canChangePerson, "setup: results with two pickable people")
        rig.model.changePerson()
        let picker = try #require(rig.root.personPicker)
        #expect(picker.presentation.returnsToResults, "reached from results")
        await rig.model.waitForInFlightWork()
    }

    @Test func noPickerInOtherPhases() {
        let importer = FakeImporter()
        let model = AnalysisViewModel(analyzer: FakeAnalyzer(), importer: importer)
        #expect(RootView(viewModel: model, store: importer, frameImages: FakeFrameImageProvider()).personPicker == nil)
    }

    @Test func rendersThePickerAndNeverAutoDismisses() async throws {
        let rig = try await ambiguousRig()
        let root = rig.root
        _ = root.body
        let renderer = ImageRenderer(content: root.frame(width: 390, height: 844))
        renderer.scale = 1
        #expect(renderer.cgImage != nil)
        #expect(rig.model.phase.isChoosingPerson, "rendering leaves the picker open")
        await rig.model.waitForInFlightWork()
    }

    @Test func theAutoDismissPlaceholderIsGone() throws {
        let text = try String(
            contentsOf: CopyLintTests.sources.appendingPathComponent("Views/RootView.swift"), encoding: .utf8)
        #expect(!text.contains("Color.clear.onAppear"), "the P5 placeholder must be replaced")
        #expect(!text.contains("onAppear { model.dismissChoice() }"), "RootView must not dismiss the picker by itself")
        #expect(text.contains("PersonPickerView("), "RootView shows PersonPickerView in .choosingPerson")
        #expect(text.contains("model.changePerson"), "RootView wires ResultsView's Change person to the model")
    }
}

// MARK: - ResultsView: Change person and the choice note

@MainActor
@Suite("ResultsView person choice")
struct ResultsViewPersonChoiceTests {
    func presentation(canChange: Bool, note: String? = nil) -> ResultsPresentation {
        ResultsPresentation(summary: "s", banners: [], rows: [], footnotes: [], choiceNote: note, canChangePerson: canChange)
    }

    @Test func changePersonShowsIffCanChangePerson() {
        var tapped = 0
        let on = ResultsView(presentation: presentation(canChange: true), onChooseAnother: {}, onChangePerson: { tapped += 1 })
        #expect(on.showsChangePersonButton)
        #expect(on.changePersonLabel == Copy.changePersonButton)
        on.onChangePerson?()
        #expect(tapped == 1)

        let off = ResultsView(presentation: presentation(canChange: false), onChooseAnother: {}, onChangePerson: {})
        #expect(!off.showsChangePersonButton, "hidden when the presentation does not offer it")

        let noAction = ResultsView(presentation: presentation(canChange: true), onChooseAnother: {})
        #expect(!noAction.showsChangePersonButton, "hidden without an action")
    }

    @Test func choiceNoteIsShownWhenPresent() {
        let with = ResultsView(presentation: presentation(canChange: true, note: Copy.manualChoiceNote), onChooseAnother: {})
        #expect(with.choiceNoteText == Copy.manualChoiceNote)
        let without = ResultsView(presentation: presentation(canChange: false), onChooseAnother: {})
        #expect(without.choiceNoteText == nil)
    }

    @Test func realManualChoiceSessionShowsBoth() {
        var session = PickerScenes.two()
        session.choice = .track(session.selection.pickableTracks()[0])
        let p = ResultsFormatter.present(session)
        let v = ResultsView(presentation: p, onChooseAnother: {}, onChangePerson: {})
        #expect(v.showsChangePersonButton == p.canChangePerson)
        #expect(p.canChangePerson, "setup: two pickable")
        #expect(v.choiceNoteText == Copy.manualChoiceNote)
    }
}

// MARK: - Smoke renders

/// `smoke` evaluates `body` directly, which a modifier wrapper does not allow: wrap in a view of our own.
private struct LargeText<Content: View>: View {
    let content: Content
    var body: some View { content.environment(\.dynamicTypeSize, .accessibility5) }
}

extension ViewSmokeTests {
    @Test func personPickerRendersCardsInEveryImageState() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        let states: [(String, PersonPickerView.Images)] = [
            ("loading", .init()),
            ("loaded", .init(cards: PickerScenes.loadedCards(p.people))),
            ("mixed", .init(cards: [0: .loaded(PickerScenes.card()), 1: .failed])),
        ]
        for (name, images) in states { smoke(pickerView(p, s, images: images), name) }
    }

    @Test func personPickerRendersAtTheLargestDynamicType() {
        let (p, s) = PickerScenes.handBuilt(count: 6)
        let view = pickerView(p, s, images: .init(cards: PickerScenes.loadedCards(p.people)))
        smoke(LargeText(content: view), "accessibility5, 6 people")
    }

    @Test func personPickerRendersWhileRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        smoke(pickerView(p, s, isRechoosing: true, images: .init(cards: PickerScenes.loadedCards(p.people))), "rechoosing")
    }

    @Test func personPickerRendersWhenEveryCardFailed() {
        let (p, s) = PickerScenes.handBuilt(count: 4)
        let failed = Dictionary(uniqueKeysWithValues: p.people.map { ($0.id, PersonPickerView.ImageState.failed) })
        smoke(pickerView(p, s, images: .init(cards: failed)), "all failed")
    }

    @Test func personPickerRendersTwoAndSixPeople() {
        for count in [2, 6] {
            let (p, s) = PickerScenes.handBuilt(count: count)
            smoke(pickerView(p, s, images: .init(cards: PickerScenes.loadedCards(p.people))), "\(count) people")
        }
        let real = PickerScenes.real(count: 6)
        smoke(pickerView(session: real), "6 real people, cards loading")
    }

    @Test func personPickerRendersInFullFrameMode() {
        let session = PickerScenes.real(count: 3)
        let p = PersonPickerPresentation(session: session, returnsToResults: false)
        guard let focus = p.people.first?.id else { Issue.record("setup: no people"); return }
        for fullFrame in [PersonPickerView.ImageState.loading, .loaded(PickerScenes.image()), .failed] {
            smoke(pickerView(session: session, images: .init(cards: PickerScenes.loadedCards(p.people), fullFrame: fullFrame),
                             fullFrameFor: focus), "full frame \(fullFrame)")
        }
        smoke(pickerView(session: session, isRechoosing: true, images: .init(fullFrame: .loaded(PickerScenes.image())),
                         fullFrameFor: focus), "full frame, rechoosing")
        let split = PickerScenes.split()
        if let id = PersonPickerPresentation(session: split, returnsToResults: false).people.first?.id {
            smoke(pickerView(session: split, images: .init(fullFrame: .loaded(PickerScenes.image())), fullFrameFor: id),
                  "full frame, one person present")
        }
    }

    @Test func resultsViewRendersWithChangePersonAndChoiceNote() {
        let p = ResultsPresentation(
            summary: "s", banners: [], rows: [], footnotes: [], choiceNote: Copy.manualChoiceNote, canChangePerson: true)
        smoke(ResultsView(presentation: p, onChooseAnother: {}, onChangePerson: {}))
    }
}
