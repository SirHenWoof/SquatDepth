import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Milestone 5, task P9: `PersonPickerView`, RootView `.choosingPerson` routing, ResultsView "Change person".
//
// CONTRACT (seams on the view; no test runs `.task` / `.onAppear`, so image loading is pinned through the pure
// static `loadImages` and smoke renders get their images through `initialImages`)
//  * `PersonPickerView(presentation:selection:contentAspect:videoURL:isRechoosing:frameImages:initialImages:
//    onChoose:onNoneOfThese:)`. The presentation is built by the caller (RootView) and stored as given; the view
//    never rebuilds it per render.
//  * Text: `title == Copy.personPickerTitle`, `instructions == Copy.personPickerInstructions`,
//    `noneOfTheseLabel == Copy.noneOfTheseButton`, `rechoosingText == Copy.rechoosingLabel`.
//  * `palette`: >= `SubjectSelection.maxPickableTracks` (6) distinct colours; `color(forIndex:)` is
//    `palette[i]` in range and wraps (never traps) outside it. Every outline also gets a number badge, so colour
//    is never the only signal.
//  * `rows` (the VoiceOver path, exactly one per person, presentation order): id, number, label
//    (`Copy.personLabel`), accessibilityLabel (`person.accessibilityLabel` = `Copy.personAccessibilityLabel`),
//    colorIndex, `accessibilityHint == Copy.personNotInPictureHint` iff the person is NOT in the shared frame
//    (else nil), `isEnabled == !isRechoosing`. Outlines are hidden from accessibility (`.accessibilityHidden(true)`).
//  * `select(id)`: `onChoose(id)` once, only when not rechoosing and `id` is one of the people.
//  * `noneOfThese()`: `onNoneOfThese()` once, ALWAYS (also while rechoosing: it drops the re-run);
//    `isNoneOfTheseEnabled` is always true. `showsRechoosingProgress == isRechoosing`.
//  * `imageArea(for:)`: `.loading` -> `.loading`, `.loaded` -> `.image`, `.failed` ->
//    `.unavailable(message: Copy.pickerImageUnavailable)` (the list stays: rows do not depend on the image).
//  * `thumbnailPeople`: the people not in the shared frame, presentation order.
//  * `layout(in: size) == PersonPickerLayout(presentation:selection:viewSize: size, contentAspect:)`; a function of
//    the size, so the view rebuilds it whenever the overlay's size (or the aspect) changes.
//  * Taps: ONE gesture on the overlay covering the whole image area, in the overlay's own coordinate space.
//    `tapTarget(at:in:imageState:) == layout(in: size).hitTest(point)` when the image is loaded and not
//    rechoosing, else nil. NOT clipped to `videoRect` (a 44 pt hit rect can reach into the letterbox).
//    `handleTap` calls `onChoose(tapTarget)` once when non-nil, else nothing.
//  * `badgeCenter(labelPoint:badgeSize:in:)`: the badge rect centred there lies inside the bounds (clamped);
//    a label point well inside keeps its x and moves y by at most the badge height.
//  * `loadImages(for:videoURL:provider:)`: requests the shared `presentation.frameTime` (when non-nil) and each
//    person-not-in-the-shared-frame's own `frameTime` (when non-nil), all from `videoURL`. Shared success ->
//    `.loaded`; shared error or nil time -> `.failed` (no request for a nil time). Thumbnails keyed by track id;
//    a failed thumbnail is simply absent.
//  * RootView: `personPicker` is non-nil exactly in `.choosingPerson`, built from the phase's session with
//    `returnsToResults: returnTo != nil`, the session's video URL and `candidates.imageAspectRatio`, the model's
//    `isRechoosing` and the injected `FrameImageProviding`; `onChoose` -> `model.choosePerson`, `onNoneOfThese` ->
//    `model.dismissChoice`. The temporary auto-dismiss placeholder is gone.
//  * ResultsView: `showsChangePersonButton` iff `presentation.canChangePerson` and an `onChangePerson` action is
//    given; `changePersonLabel == Copy.changePersonButton`; `choiceNoteText == presentation.choiceNote`.
// FAILING FIRST: every seam above is a stub.

// MARK: - Scenes

enum PickerScenes {
    /// Two real squatters (ambiguous, both pickable, both in the shared frame).
    static func two(url: URL = URL(fileURLWithPath: "/fake/imports/two.mov")) -> AnalysisSession {
        PersonScenes.session(PersonScenes.ambiguousCandidates, url: url)
    }

    /// Two real squatters who never share a frame: one is listed as missing with a frame of their own.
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

    static let frameIndex = 1

    /// `count` hand-built people side by side, all in the shared frame at `frameIndex`, boxes given explicitly.
    /// `missing` ids are listed but not in the shared frame (their own frame time is `missingTime`).
    static func handBuilt(
        count: Int, aspect: Double = 16.0 / 9.0, missing: Set<TrackID> = [], boxes: [TrackID: NormalizedBox] = [:]
    ) -> (PersonPickerPresentation, SubjectSelection) {
        let ids = Array(0..<count)
        let width = 0.8 / Double(max(count, 1))
        let tracks = ids.map { id -> SubjectTrack in
            let minX = 0.1 + Double(id) * width
            let box = boxes[id] ?? NormalizedBox(minX: minX + 0.01, minY: 0.15, maxX: minX + width - 0.01, maxY: 0.75)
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
            let inShared = !missing.contains(id)
            return PersonPickerPresentation.Person(
                id: id, number: n, label: Copy.personLabel(n),
                accessibilityLabel: Copy.personAccessibilityLabel(n, position: position), position: position,
                colorIndex: id, frameTime: inShared ? sharedTime : missingTime, isInSharedFrame: inShared)
        }
        p.frame = PickerFrame(
            frameIndex: frameIndex, present: ids.filter { !missing.contains($0) },
            missing: Dictionary(uniqueKeysWithValues: ids.filter { missing.contains($0) }.map { ($0, 0) }))
        p.frameTime = sharedTime
        return (p, selection)
    }

    static let sharedTime: TimeInterval = 0.5
    static let missingTime: TimeInterval = 1.25
    static let url = URL(fileURLWithPath: "/fake/imports/picker.mov")

    static func image(width: Int = 640, height: Int = 360) -> CGImage {
        // Force-try: a 640x360 sRGB bitmap context cannot fail on macOS.
        try! FakeFrameImageProvider.solidImage(width: width, height: height, color: .blue)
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
    provider: any FrameImageProviding = FakeFrameImageProvider(), callbacks: PickerCallbacks = PickerCallbacks()
) -> PersonPickerView {
    PersonPickerView(
        presentation: presentation, selection: selection, contentAspect: aspect, videoURL: PickerScenes.url,
        isRechoosing: isRechoosing, frameImages: provider, initialImages: images,
        onChoose: { callbacks.chosen.append($0) }, onNoneOfThese: { callbacks.dismissed += 1 })
}

@MainActor
func pickerView(
    session: AnalysisSession, isRechoosing: Bool = false, images: PersonPickerView.Images = PersonPickerView.Images(),
    callbacks: PickerCallbacks = PickerCallbacks()
) -> PersonPickerView {
    pickerView(
        PersonPickerPresentation(session: session, returnsToResults: false), session.selection,
        aspect: session.candidates.imageAspectRatio, isRechoosing: isRechoosing, images: images, callbacks: callbacks)
}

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
    }

    @Test func thePresentationIsStoredAsGiven() {
        let session = PickerScenes.two()
        let p = PersonPickerPresentation(session: session, returnsToResults: true)
        let v = pickerView(p, session.selection)
        #expect(v.presentation == p)
    }

    @Test func notInPictureHintIsANonEmptyCopyString() {
        #expect(!Copy.personNotInPictureHint.isEmpty)
        #expect(CopySource.containsLiteral(Copy.personNotInPictureHint), "the hint must be a Copy string literal")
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

    // MARK: Rows (VoiceOver path)

    @Test func oneRowPerPersonWithCopyLabelsInOrder() throws {
        for count in [2, 3, 6] {
            let (p, s) = PickerScenes.handBuilt(count: count)
            let rows = pickerView(p, s).rows
            #expect(rows.count == p.people.count, "\(count): exactly one element per person")
            #expect(rows.map(\.id) == p.people.map(\.id))
            #expect(Set(rows.map(\.id)).count == rows.count)
            for (row, person) in zip(rows, p.people) {
                #expect(row.number == person.number)
                #expect(row.label == Copy.personLabel(person.number))
                #expect(row.accessibilityLabel == person.accessibilityLabel)
                #expect(row.accessibilityLabel == Copy.personAccessibilityLabel(person.number, position: person.position))
                #expect(row.colorIndex == person.colorIndex)
                #expect(row.accessibilityHint == nil, "everyone is in the picture")
                #expect(row.isEnabled)
            }
        }
    }

    @Test func peopleNotInThePictureGetTheHint() {
        let (p, s) = PickerScenes.handBuilt(count: 3, missing: [2])
        let rows = pickerView(p, s).rows
        #expect(rows.count == 3)
        #expect(rows.map(\.accessibilityHint) == [nil, nil, Copy.personNotInPictureHint])
    }

    @Test func realSplitSceneHintsExactlyTheMissingPerson() throws {
        let session = PickerScenes.split()
        let p = PersonPickerPresentation(session: session, returnsToResults: false)
        try #require(p.people.count == 2 && p.people.filter(\.isInSharedFrame).count == 1, "setup: one missing")
        let rows = pickerView(session: session).rows
        #expect(rows.count == 2, "one row per person, missing or not")
        for (row, person) in zip(rows, p.people) {
            #expect(row.accessibilityHint == (person.isInSharedFrame ? nil : Copy.personNotInPictureHint))
        }
    }

    @Test func outlinesAreHiddenFromAccessibility() throws {
        let text = try String(
            contentsOf: CopyLintTests.sources.appendingPathComponent("Views/PersonPickerView.swift"), encoding: .utf8)
        #expect(text.contains(".accessibilityHidden(true)"),
                "outlines must be hidden from VoiceOver (the list is the VoiceOver path)")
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

    @Test func whileRechoosingButtonsAndTapsAreDisabledButNoneOfTheseIsNot() throws {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, isRechoosing: true, callbacks: calls)
        #expect(v.rows.count == 2)
        #expect(v.rows.allSatisfy { !$0.isEnabled }, "person buttons disabled")
        #expect(v.showsRechoosingProgress)
        #expect(v.isNoneOfTheseEnabled, "None of these stays enabled")
        v.select(0)
        #expect(calls.chosen.isEmpty, "no pick while a re-run is in flight")

        let size = CGSize(width: 390, height: 300)
        let entry = try #require(v.layout(in: size).entries.first)
        let point = CGPoint(x: entry.hitRect.midX, y: entry.hitRect.midY)
        #expect(v.tapTarget(at: point, in: size, imageState: .loaded(PickerScenes.image())) == nil)
        v.handleTap(at: point, in: size, imageState: .loaded(PickerScenes.image()))
        #expect(calls.chosen.isEmpty)

        v.noneOfThese()
        #expect(calls.dismissed == 1, "None of these drops the re-run")
    }

    @Test func notRechoosingShowsNoSpinnerAndNoneOfTheseWorks() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let calls = PickerCallbacks()
        let v = pickerView(p, s, callbacks: calls)
        #expect(!v.showsRechoosingProgress)
        #expect(v.isNoneOfTheseEnabled)
        v.noneOfThese()
        #expect(calls.dismissed == 1)
        #expect(calls.chosen.isEmpty)
    }

    // MARK: Image area

    @Test func imageAreaFollowsTheImageState() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let v = pickerView(p, s)
        #expect(v.imageArea(for: .loading) == .loading)
        #expect(v.imageArea(for: .loaded(PickerScenes.image())) == .image)
        #expect(v.imageArea(for: .failed) == .unavailable(message: Copy.pickerImageUnavailable))
        #expect(v.rows.count == 2, "the list stays when the image fails")
    }

    @Test func thumbnailPeopleAreThoseNotInTheSharedFrame() {
        let (p, s) = PickerScenes.handBuilt(count: 4, missing: [1, 3])
        #expect(pickerView(p, s).thumbnailPeople.map(\.id) == [1, 3])
        let (all, s2) = PickerScenes.handBuilt(count: 4)
        #expect(pickerView(all, s2).thumbnailPeople.isEmpty)
    }

    // MARK: Layout and taps

    @Test func layoutIsRebuiltForTheGivenSizeAndAspect() {
        let session = PickerScenes.two()
        let p = PersonPickerPresentation(session: session, returnsToResults: false)
        let aspect = session.candidates.imageAspectRatio
        let v = pickerView(p, session.selection, aspect: aspect)
        let sizes = [CGSize(width: 390, height: 300), CGSize(width: 300, height: 600), CGSize(width: 844, height: 390)]
        for size in sizes {
            let expected = PersonPickerLayout(
                presentation: p, selection: session.selection, viewSize: size, contentAspect: aspect)
            #expect(v.layout(in: size) == expected, "\(size)")
        }
        #expect(v.layout(in: sizes[0]) != v.layout(in: sizes[1]), "a new size gives a new layout")
        #expect(!v.layout(in: sizes[0]).entries.isEmpty, "setup: both people are outlined")

        let other = pickerView(p, session.selection, aspect: 1)
        #expect(other.layout(in: sizes[0])
            == PersonPickerLayout(presentation: p, selection: session.selection, viewSize: sizes[0], contentAspect: 1),
                "the view's own aspect is used")
    }

    @Test func tapsRouteThroughTheLayoutHitTest() throws {
        let session = PickerScenes.two()
        let calls = PickerCallbacks()
        let v = pickerView(session: session, callbacks: calls)
        let size = CGSize(width: 390, height: 300)
        let layout = v.layout(in: size)
        try #require(layout.entries.count == 2, "setup: two outlines")
        let loaded = PersonPickerView.ImageState.loaded(PickerScenes.image())
        for entry in layout.entries {
            let point = entry.anchor
            #expect(v.tapTarget(at: point, in: size, imageState: loaded) == layout.hitTest(point))
            #expect(v.tapTarget(at: point, in: size, imageState: loaded) == entry.id)
        }
        let miss = CGPoint(x: 1, y: 1)
        try #require(layout.hitTest(miss) == nil, "setup: corner is outside every outline")
        #expect(v.tapTarget(at: miss, in: size, imageState: loaded) == nil)

        v.handleTap(at: miss, in: size, imageState: loaded)
        #expect(calls.chosen.isEmpty, "a miss does nothing")
        v.handleTap(at: layout.entries[1].anchor, in: size, imageState: loaded)
        #expect(calls.chosen == [layout.entries[1].id], "a hit chooses exactly that person, once")
    }

    @Test func noTapTargetsWithoutALoadedImage() throws {
        let session = PickerScenes.two()
        let calls = PickerCallbacks()
        let v = pickerView(session: session, callbacks: calls)
        let size = CGSize(width: 390, height: 300)
        let entry = try #require(v.layout(in: size).entries.first)
        for state in [PersonPickerView.ImageState.loading, .failed] {
            #expect(v.tapTarget(at: entry.anchor, in: size, imageState: state) == nil, "\(state)")
            v.handleTap(at: entry.anchor, in: size, imageState: state)
        }
        #expect(calls.chosen.isEmpty, "no outlines are drawn, so nothing is tappable")
    }

    @Test func tapsAreNotClippedToTheVideoRect() throws {
        // Portrait image (aspect 0.5) in a 400 x 400 overlay: video rect x 100...300. A tiny person at the left edge
        // gets a 44 pt hit rect that reaches into the pillarbox; a tap there must still choose them.
        let tiny = NormalizedBox(minX: 0.0, minY: 0.40, maxX: 0.02, maxY: 0.44)
        let (p, s) = PickerScenes.handBuilt(count: 2, aspect: 0.5, boxes: [0: tiny])
        let calls = PickerCallbacks()
        let v = pickerView(p, s, aspect: 0.5, callbacks: calls)
        let size = CGSize(width: 400, height: 400)
        let layout = v.layout(in: size)
        let videoRect = try #require(layout.videoRect)
        let entry = try #require(layout.entries.first { $0.id == 0 })
        let point = CGPoint(x: entry.hitRect.minX + 1, y: entry.hitRect.midY)
        try #require(point.x < videoRect.minX, "setup: the point is in the pillarbox (\(point), \(videoRect))")
        try #require(layout.hitTest(point) == 0, "setup")
        #expect(v.tapTarget(at: point, in: size, imageState: .loaded(PickerScenes.image())) == 0)
        v.handleTap(at: point, in: size, imageState: .loaded(PickerScenes.image()))
        #expect(calls.chosen == [0])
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

// MARK: - Image loading (pure)

@MainActor
@Suite("PersonPickerView image loading", .timeLimit(.minutes(1)))
struct PersonPickerImageLoadingTests {
    @Test func everyoneInTheSharedFrameRequestsOnlyTheSharedFrame() async throws {
        let (p, _) = PickerScenes.handBuilt(count: 3)
        let provider = FakeFrameImageProvider(width: 640, height: 360)
        let images = await PersonPickerView.loadImages(for: p, videoURL: PickerScenes.url, provider: provider)
        #expect(provider.requests == [.init(playerTime: PickerScenes.sharedTime, url: PickerScenes.url)])
        guard case .loaded(let image) = images.shared else {
            Issue.record("expected .loaded, got \(images.shared)"); return
        }
        #expect(image.width == 640 && image.height == 360)
        #expect(images.thumbnails.isEmpty)
    }

    @Test func missingPeopleGetThumbnailsFromTheirOwnFrame() async throws {
        let (p, _) = PickerScenes.handBuilt(count: 3, missing: [2])
        let provider = FakeFrameImageProvider()
        let images = await PersonPickerView.loadImages(for: p, videoURL: PickerScenes.url, provider: provider)
        #expect(Set(provider.requests.map(\.playerTime)) == [PickerScenes.sharedTime, PickerScenes.missingTime])
        #expect(provider.requests.count == 2)
        #expect(provider.requests.allSatisfy { $0.url == PickerScenes.url })
        #expect(Set(images.thumbnails.keys) == [2])
        if case .loaded = images.shared {} else { Issue.record("expected .loaded, got \(images.shared)") }
    }

    @Test func realSplitSceneUsesThePresentationTimes() async throws {
        let session = PickerScenes.split()
        let p = PersonPickerPresentation(session: session, returnsToResults: false)
        let missing = try #require(p.people.first { !$0.isInSharedFrame })
        let shared = try #require(p.frameTime)
        let missingTime = try #require(missing.frameTime)
        let provider = FakeFrameImageProvider()
        let images = await PersonPickerView.loadImages(for: p, videoURL: session.videoURL, provider: provider)
        #expect(Set(provider.requests.map(\.playerTime)) == [shared, missingTime],
                "player times as given (they already include originalStartTime)")
        #expect(Set(images.thumbnails.keys) == [missing.id])
    }

    @Test func aFailingProviderGivesFailedAndNoThumbnails() async {
        let (p, _) = PickerScenes.handBuilt(count: 3, missing: [2])
        let provider = FakeFrameImageProvider(error: FrameImageError.unreadable)
        let images = await PersonPickerView.loadImages(for: p, videoURL: PickerScenes.url, provider: provider)
        if case .failed = images.shared {} else { Issue.record("expected .failed, got \(images.shared)") }
        #expect(images.thumbnails.isEmpty)
    }

    @Test func noSharedFrameTimeFailsWithoutARequest() async {
        var (p, _) = PickerScenes.handBuilt(count: 2)
        p.frameTime = nil
        let provider = FakeFrameImageProvider()
        let images = await PersonPickerView.loadImages(for: p, videoURL: PickerScenes.url, provider: provider)
        if case .failed = images.shared {} else { Issue.record("expected .failed, got \(images.shared)") }
        #expect(!provider.requests.contains { $0.playerTime == PickerScenes.sharedTime }, "got \(provider.requests)")
    }

    /// An already-cancelled load (the picker went away) makes no thumbnail requests and returns no thumbnails.
    /// The shared request may be attempted (the provider itself throws on cancellation); it must not be `.loaded`.
    @Test func anAlreadyCancelledLoadMakesNoThumbnailRequests() async {
        let (p, _) = PickerScenes.handBuilt(count: 4, missing: [1, 3])
        let provider = FakeFrameImageProvider()
        let url = PickerScenes.url
        let task = Task { () -> PersonPickerView.Images in
            withUnsafeCurrentTask { $0?.cancel() }
            return await PersonPickerView.loadImages(for: p, videoURL: url, provider: provider)
        }
        let images = await task.value
        #expect(!provider.requests.contains { $0.playerTime == PickerScenes.missingTime },
                "no thumbnail requests once cancelled; got \(provider.requests)")
        #expect(images.thumbnails.isEmpty)
        if case .loaded = images.shared { Issue.record("a cancelled load must not report a loaded image") }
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

extension ViewSmokeTests {
    @Test func personPickerRendersForEveryImageState() {
        let (p, s) = PickerScenes.handBuilt(count: 2)
        let states: [(String, PersonPickerView.Images)] = [
            ("loading", .init(shared: .loading)),
            ("loaded", .init(shared: .loaded(PickerScenes.image()))),
            ("failed (list only)", .init(shared: .failed)),
        ]
        for (name, images) in states { smoke(pickerView(p, s, images: images), name) }
    }

    @Test func personPickerRendersTwoAndSixPeople() {
        for count in [2, 6] {
            let (p, s) = PickerScenes.handBuilt(count: count)
            smoke(pickerView(p, s, images: .init(shared: .loaded(PickerScenes.image()))), "\(count) people")
            smoke(pickerView(p, s, aspect: 9.0 / 16.0, images: .init(shared: .loaded(PickerScenes.image(width: 360, height: 640)))),
                  "\(count) people, portrait")
        }
    }

    @Test func personPickerRendersMissingPersonThumbnails() {
        let (p, s) = PickerScenes.handBuilt(count: 4, missing: [1, 3])
        let thumbs: [TrackID: CGImage] = [1: PickerScenes.image(width: 90, height: 160), 3: PickerScenes.image(width: 90, height: 160)]
        smoke(pickerView(p, s, images: .init(shared: .loaded(PickerScenes.image()), thumbnails: thumbs)), "thumbnails")
        smoke(pickerView(p, s, images: .init(shared: .loaded(PickerScenes.image()))), "thumbnails not loaded")
        smoke(pickerView(p, s, images: .init(shared: .failed, thumbnails: thumbs)), "shared failed, thumbnails loaded")
    }

    @Test func personPickerRendersWhileRechoosing() {
        let (p, s) = PickerScenes.handBuilt(count: 3)
        smoke(pickerView(p, s, isRechoosing: true, images: .init(shared: .loaded(PickerScenes.image()))), "rechoosing")
        smoke(pickerView(p, s, isRechoosing: true, images: .init(shared: .failed)), "rechoosing, image failed")
    }

    @Test func personPickerRendersRealScenes() {
        smoke(pickerView(session: PickerScenes.two(), images: .init(shared: .loaded(PickerScenes.image()))), "real two")
        smoke(pickerView(session: PickerScenes.split(), images: .init(shared: .loaded(PickerScenes.image()))), "real split")
    }

    @Test func resultsViewRendersWithChangePersonAndChoiceNote() {
        let p = ResultsPresentation(
            summary: "s", banners: [], rows: [], footnotes: [], choiceNote: Copy.manualChoiceNote, canChangePerson: true)
        smoke(ResultsView(presentation: p, onChooseAnother: {}, onChangePerson: {}))
    }
}
