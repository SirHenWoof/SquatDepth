import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P6: `PersonPickerPresentation` (pure) and the picker's Copy.
//
// CONTRACT
//  * `PersonPickerPresentation(session:returnsToResults:)`.
//  * `people`: one per `session.selection.pickableTracks()` id, in that order (P1: left to right by median anchor x).
//      - `number` 1-based in that order; `label = Copy.personLabel(number)`;
//      - `position = PersonPickerPresentation.position(index: number - 1, count: people.count)`;
//      - `accessibilityLabel = Copy.personAccessibilityLabel(number, position:)`;
//      - `colorIndex = number - 1` (distinct, 0..<maxPickableTracks).
//    Fewer than 2 pickable -> `people == []` and `frame == nil` (nothing to choose).
//  * `frame == session.selection.pickerFrame(for: pickable, in: session.candidates)` (P1).
//  * `showsNoneOfThese` is ALWAYS true (dismissing always lands on results); `returnsToResults` is passed through.
//  * Position (chosen and pinned): RELATIVE order, not absolute image thirds. count < 2 or index out of range ->
//    nil; first -> .left; last -> .right; any other -> .centre. Reason: two people standing in the same third
//    would otherwise both read "on the left"; relative order always matches the left-to-right numbering and has
//    no threshold to flicker across.
//  * Copy: "Change person", "Who's lifting?", "Tap the person to analyze.", "Person N",
//    "Person N, on the left" / "in the centre" / "on the right" (nil position -> "Person N"), "None of these",
//    "Couldn't load a frame from the video. Choose from the list.", rechoosing label == `Copy.analyzing`.
// FAILING FIRST: the stub builds no people, no frame, `showsNoneOfThese == false`, `position == nil`, empty Copy.

@Suite("PersonPickerPresentation")
struct PersonPickerPresentationTests {
    func lifter(cx: Double, depths: [Double] = [0.4, 0.4]) -> SyntheticLifter {
        var l = SyntheticLifter()
        l.cx = cx
        l.depths = depths
        return l
    }

    func scene(
        _ people: [SyntheticLifter], expecting count: Int, originalStart: TimeInterval = 0,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (AnalysisSession, [TrackID]) {
        let s = SyntheticScene.session(SyntheticScene.candidates(people, originalStart: originalStart))
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == count, "setup: \(count) pickable; got \(pickable)", sourceLocation: sourceLocation)
        return (s, pickable)
    }

    // MARK: People

    @Test func twoPeopleAreNumberedLeftToRightWithLeftAndRight() throws {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/imports/a.mov"))
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == 2, "setup")
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.people.map(\.id) == pickable, "P1 order")
        #expect(p.people.map(\.number) == [1, 2])
        #expect(p.people.map(\.label) == ["Person 1", "Person 2"])
        #expect(p.people.map(\.position) == [.left, .right])
        #expect(p.people.map(\.accessibilityLabel) == ["Person 1, on the left", "Person 2, on the right"])
        #expect(p.people.map(\.colorIndex) == [0, 1])
    }

    @Test func threePeopleGetLeftCentreRight() throws {
        let (s, pickable) = try scene([lifter(cx: 0.2), lifter(cx: 0.5), lifter(cx: 0.8)], expecting: 3)
        let p = PersonPickerPresentation(session: s, returnsToResults: true)
        #expect(p.people.map(\.id) == pickable)
        #expect(p.people.map(\.number) == [1, 2, 3])
        #expect(p.people.map(\.position) == [.left, .centre, .right])
        #expect(p.people.map(\.accessibilityLabel)
            == ["Person 1, on the left", "Person 2, in the centre", "Person 3, on the right"])
        #expect(p.people.map(\.colorIndex) == [0, 1, 2])
    }

    /// Pins relative order over absolute thirds: both people stand in the left third of the image.
    @Test func twoPeopleInTheSameThirdStillReadLeftAndRight() throws {
        let (s, _) = try scene([lifter(cx: 0.1), lifter(cx: 0.27)], expecting: 2)
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.people.map(\.position) == [.left, .right])
        #expect(Set(p.people.map(\.accessibilityLabel)).count == 2, "VoiceOver labels must tell the two apart")
    }

    @Test func everyPersonIsConsistentWithCopyAndPosition() throws {
        let (s, _) = try scene([lifter(cx: 0.15), lifter(cx: 0.4), lifter(cx: 0.62), lifter(cx: 0.88)], expecting: 4)
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        try #require(p.people.count == 4)
        for (i, person) in p.people.enumerated() {
            #expect(person.number == i + 1)
            #expect(person.label == Copy.personLabel(i + 1))
            #expect(person.position == PersonPickerPresentation.position(index: i, count: 4))
            #expect(person.accessibilityLabel == Copy.personAccessibilityLabel(i + 1, position: person.position))
            #expect(person.colorIndex == i)
        }
        #expect(p.people.map(\.position) == [.left, .centre, .centre, .right])
        #expect(Set(p.people.map(\.colorIndex)).count == 4)
        #expect(p.people.allSatisfy { (0..<SubjectSelection.maxPickableTracks).contains($0.colorIndex) })
    }

    @Test func noChoiceMeansNoPeopleAndNoFrame() throws {
        for s in [Fixtures.session(status: .ambiguous), SyntheticScene.session(SyntheticScene.candidates([lifter(cx: 0.5)]))] {
            try #require(s.selection.pickableTracks().count < 2, "setup")
            let p = PersonPickerPresentation(session: s, returnsToResults: false)
            #expect(p.people.isEmpty)
            #expect(p.frame == nil)
            #expect(p.showsNoneOfThese, "the user can always leave the picker")
        }
    }

    // MARK: Frame

    @Test func frameIsTheP1PickerFrame() throws {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/imports/a.mov"))
        let pickable = s.selection.pickableTracks()
        let expected = try #require(s.selection.pickerFrame(for: pickable, in: s.candidates), "setup")
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.frame == expected)
        #expect(p.frame?.present == pickable, "both lifters are in view the whole clip")
        #expect(p.frame?.missing.isEmpty == true)
    }

    @Test func aPersonMissingFromThePickerFrameKeepsTheirOwnFrame() throws {
        // The left lifter leaves at 55% of the clip; the right one only arrives at 60%. No frame shows both at once,
        // so one of them is listed as missing with a frame of their own.
        var a = lifter(cx: 0.25, depths: [0.4, 0.4, 0.4])
        var b = lifter(cx: 0.75, depths: [0.4, 0.4, 0.4])
        let total = a.totalDuration
        a.absent = [(total * 0.55)...(total + 1)]
        b.absent = [0...(total * 0.6)]
        let (s, pickable) = try scene([a, b], expecting: 2)
        let expected = try #require(s.selection.pickerFrame(for: pickable, in: s.candidates))
        try #require(expected.missing.count == 1, "setup: one person not in the shown frame; got \(expected)")
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.frame == expected)
        #expect(p.people.map(\.id) == pickable, "a missing person is still offered")
    }

    // MARK: Frame times (reviewer follow-up)

    /// Non-zero on purpose: a time computed without the offset is off by exactly this much.
    static let offset: TimeInterval = 2.5

    /// The scene where nobody shares a frame with the other person, with a non-zero `originalStartTime`.
    func splitScene(sourceLocation: SourceLocation = #_sourceLocation) throws -> (AnalysisSession, PickerFrame) {
        var a = lifter(cx: 0.25, depths: [0.4, 0.4, 0.4])
        var b = lifter(cx: 0.75, depths: [0.4, 0.4, 0.4])
        let total = a.totalDuration
        a.absent = [(total * 0.55)...(total + 1)]
        b.absent = [0...(total * 0.6)]
        let (s, pickable) = try scene([a, b], expecting: 2, originalStart: Self.offset, sourceLocation: sourceLocation)
        try #require(s.candidates.originalStartTime == Self.offset, "setup: offset applied", sourceLocation: sourceLocation)
        let frame = try #require(s.selection.pickerFrame(for: pickable, in: s.candidates), sourceLocation: sourceLocation)
        try #require(frame.present.count == 1 && frame.missing.count == 1, "setup: one present, one missing; got \(frame)",
                     sourceLocation: sourceLocation)
        return (s, frame)
    }

    @Test(arguments: [0.0, 2.5, -0.5])
    func playerTimeIsCandidateTimePlusOriginalStart(offset: TimeInterval) {
        let set = CandidateSet(
            times: [0, 1.0 / 30, 2.0 / 30, 0.5], candidates: Array(repeating: [], count: 4), imageAspectRatio: 0.5625,
            originalStartTime: offset)
        for (i, t) in set.times.enumerated() {
            #expect(PersonPickerPresentation.playerTime(frameIndex: i, in: set) == t + offset, "frame \(i)")
        }
    }

    @Test func playerTimeIsNilOutOfBounds() {
        let set = CandidateSet(
            times: [0, 0.1], candidates: [[], []], imageAspectRatio: 0.5625, originalStartTime: Self.offset)
        for i in [-1, 2, 3, Int.max, Int.min] {
            #expect(PersonPickerPresentation.playerTime(frameIndex: i, in: set) == nil, "index \(i)")
        }
        let empty = CandidateSet(times: [], candidates: [], imageAspectRatio: 0.5625, originalStartTime: 0)
        #expect(PersonPickerPresentation.playerTime(frameIndex: 0, in: empty) == nil)
    }

    @Test func sharedFrameTimeIncludesTheOriginalStartOffset() throws {
        let (s, frame) = try splitScene()
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        let want = s.candidates.times[frame.frameIndex] + Self.offset
        #expect(p.frameTime == want, "got \(String(describing: p.frameTime)); without the offset it would be \(want - Self.offset)")
    }

    @Test func presentPeopleGetTheSharedTimeAndMissingPeopleTheirOwn() throws {
        let (s, frame) = try splitScene()
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        try #require(p.people.count == 2)
        let shared = s.candidates.times[frame.frameIndex] + Self.offset
        for person in p.people {
            if frame.present.contains(person.id) {
                #expect(person.isInSharedFrame, "Person \(person.number) is in the shared frame")
                #expect(person.frameTime == shared, "Person \(person.number)")
            } else {
                let own = try #require(frame.missing[person.id], "setup: missing person has a frame")
                #expect(!person.isInSharedFrame, "Person \(person.number) is not in the shared frame")
                #expect(person.frameTime == s.candidates.times[own] + Self.offset, "Person \(person.number): own frame time")
                #expect(person.frameTime != shared)
            }
        }
        #expect(p.people.filter(\.isInSharedFrame).map(\.id) == frame.present)
    }

    @Test func everyoneInTheSharedFrameWhenAllAreInView() throws {
        let (s, _) = try scene([lifter(cx: 0.2), lifter(cx: 0.5), lifter(cx: 0.8)], expecting: 3, originalStart: Self.offset)
        let frame = try #require(s.selection.pickerFrame(for: s.selection.pickableTracks(), in: s.candidates))
        try #require(frame.missing.isEmpty, "setup: all three in view")
        let p = PersonPickerPresentation(session: s, returnsToResults: true)
        let shared = s.candidates.times[frame.frameIndex] + Self.offset
        #expect(p.frameTime == shared)
        #expect(p.people.count == 3)
        #expect(p.people.allSatisfy { $0.isInSharedFrame && $0.frameTime == shared })
    }

    @Test func frameIndexOutsideTheCandidateTimesGivesNilTimes() throws {
        // A malformed session: the tracks index frames the candidate set no longer has.
        let (full, _) = try splitScene()
        var s = full
        s.candidates = CandidateSet(
            times: [], candidates: [], imageAspectRatio: full.candidates.imageAspectRatio, originalStartTime: Self.offset)
        let frame = try #require(s.selection.pickerFrame(for: s.selection.pickableTracks(), in: s.candidates))
        try #require(frame.missing.count == 1, "setup: one missing person; got \(frame)")
        let p = PersonPickerPresentation(session: s, returnsToResults: false)  // must not trap
        #expect(p.frame == frame)
        #expect(p.frameTime == nil)
        #expect(p.people.count == 2)
        #expect(p.people.allSatisfy { $0.frameTime == nil })
        #expect(p.people.filter(\.isInSharedFrame).map(\.id) == frame.present, "membership still follows the frame")
    }

    @Test func noFrameMeansNoTimes() {
        let p = PersonPickerPresentation(session: Fixtures.session(status: .ambiguous), returnsToResults: false)
        #expect(p.frame == nil)
        #expect(p.frameTime == nil)
    }

    // MARK: Cards (picker cards, T4)
    // CONTRACT: `person.card` = `Card(frameIndex, time, basis, box)` from `selection.cardFrames(for: pickable, in:
    // candidates, config: Config())` (same config as pickableTracks): `time = playerTime(frameIndex:in:)` (nil out of
    // range), `box = track.boxes[frameIndex]?.person`. `fullFrame(for:)` lists everyone with a detection at that card
    // frame (presentation order), `focus` = the asked id; nil for an unknown id. Numbers/colours are unchanged.

    /// Two squatters whose deepest reps are 1 s apart, so their card frames differ; non-zero start offset.
    func twoSquatters() throws -> (AnalysisSession, [TrackID]) {
        var a = lifter(cx: 0.25, depths: [0.4, 0.4])
        var b = lifter(cx: 0.75, depths: [0.4, 0.4])
        a.holdBefore = 1.0
        b.holdBefore = 2.0
        return try scene([a, b], expecting: 2, originalStart: Self.offset)
    }

    @Test func cardFrameIsTheSelectionsCardFrameWithTimeBoxAndBasis() throws {
        let (s, pickable) = try twoSquatters()
        let frames = s.selection.cardFrames(for: pickable, in: s.candidates)
        try #require(frames.count == 2, "setup")
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        for person in p.people {
            let want = try #require(frames[person.id])
            let card = try #require(person.card, "Person \(person.number) has a card")
            #expect(card.frameIndex == want.frameIndex)
            #expect(card.basis == want.basis)
            #expect(card.time == s.candidates.times[want.frameIndex] + Self.offset)
            #expect(card.box == s.selection.track(id: person.id)?.boxes[want.frameIndex]?.person)
            #expect(card.box != nil)
        }
        if case .deepestRep = p.people[0].card?.basis {} else { Issue.record("a squatter's card is its deepest rep") }
    }

    @Test func twoSquattersGetDifferentFramesAndTimes() throws {
        let (s, _) = try twoSquatters()
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        let cards = p.people.compactMap(\.card)
        try #require(cards.count == 2)
        #expect(cards[0].frameIndex != cards[1].frameIndex)
        #expect(cards[0].time != cards[1].time)
    }

    @Test func cardTimeIsNilWhenTheFrameIsOutsideTheCandidateTimes() throws {
        var s = try twoSquatters().0
        s.candidates = CandidateSet(
            times: [], candidates: [], imageAspectRatio: s.candidates.imageAspectRatio, originalStartTime: Self.offset)
        let p = PersonPickerPresentation(session: s, returnsToResults: false)  // must not trap
        try #require(p.people.count == 2)
        for person in p.people {
            let card = try #require(person.card, "the card still exists")
            #expect(card.time == nil)
        }
    }

    @Test func numbersAndColoursAreUnchangedByCards() throws {
        let (s, pickable) = try twoSquatters()
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.people.map(\.id) == pickable)
        #expect(p.people.map(\.number) == [1, 2])
        #expect(p.people.map(\.colorIndex) == [0, 1])
        #expect(p.people.map(\.label) == ["Person 1", "Person 2"])
        #expect(p.people.map(\.position) == [.left, .right])
    }

    @Test func fullFrameListsExactlyThePeopleDetectedThere() throws {
        // Left lifter leaves at 55% of the clip, right arrives at 60%: never together. Each card frame has one person.
        var a = lifter(cx: 0.25, depths: [0.4, 0.4, 0.4])
        var b = lifter(cx: 0.75, depths: [0.4, 0.4, 0.4])
        let total = a.totalDuration
        a.absent = [(total * 0.55)...(total + 1)]
        b.absent = [0...(total * 0.6)]
        let (s, _) = try scene([a, b], expecting: 2, originalStart: Self.offset)
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        for person in p.people {
            let card = try #require(person.card)
            let ff = try #require(p.fullFrame(for: person.id))
            #expect(ff.frameIndex == card.frameIndex)
            #expect(ff.time == card.time)
            #expect(ff.focus == person.id)
            let detected = p.people.filter { s.selection.track(id: $0.id)?.detections[card.frameIndex] != nil }
            #expect(ff.people == detected, "presentation order, same numbers and colours")
            #expect(ff.people.map(\.id).contains(person.id), "the focus person is always included")
            #expect(ff.people.count == 1, "the other person is absent at this frame")
        }
    }

    @Test func fullFrameIncludesEveryoneWhenAllAreInView() throws {
        let (s, pickable) = try scene([lifter(cx: 0.2), lifter(cx: 0.5), lifter(cx: 0.8)], expecting: 3)
        let p = PersonPickerPresentation(session: s, returnsToResults: true)
        for id in pickable {
            let ff = try #require(p.fullFrame(for: id))
            #expect(ff.people.map(\.id) == pickable)
            #expect(ff.people.map(\.colorIndex) == [0, 1, 2])
            #expect(ff.focus == id)
        }
    }

    @Test func fullFrameForAnUnknownIdIsNil() throws {
        let (s, pickable) = try twoSquatters()
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.fullFrame(for: (pickable.max() ?? 0) + 100) == nil)
    }

    @Test func fewerThanTwoPickableHasNoPeopleAndNoFullFrame() throws {
        let s = SyntheticScene.session(SyntheticScene.candidates([lifter(cx: 0.5)]))
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        #expect(p.people.isEmpty)
        for id in s.selection.tracks.map(\.id) { #expect(p.fullFrame(for: id) == nil) }
    }

    // MARK: Flags

    @Test func noneOfTheseIsAlwaysOfferedAndReturnToIsPassedThrough() {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/imports/a.mov"))
        let fromRun = PersonPickerPresentation(session: s, returnsToResults: false)
        let fromResults = PersonPickerPresentation(session: s, returnsToResults: true)
        #expect(fromRun.showsNoneOfThese && fromResults.showsNoneOfThese)
        #expect(!fromRun.returnsToResults)
        #expect(fromResults.returnsToResults)
        #expect(fromRun.people == fromResults.people && fromRun.frame == fromResults.frame)
    }

    // MARK: Position rule

    @Test(arguments: [
        (0, 0, nil), (0, 1, nil), (1, 1, nil), (-1, 2, nil), (2, 2, nil),
        (0, 2, PersonPickerPresentation.Position.left), (1, 2, .right),
        (0, 3, .left), (1, 3, .centre), (2, 3, .right),
        (0, 6, .left), (1, 6, .centre), (4, 6, .centre), (5, 6, .right),
    ] as [(Int, Int, PersonPickerPresentation.Position?)])
    func positionIsRelativeOrder(index: Int, count: Int, expected: PersonPickerPresentation.Position?) {
        #expect(PersonPickerPresentation.position(index: index, count: count) == expected)
    }
}

@Suite("Person picker copy")
struct PersonPickerCopyTests {
    @Test func fixedStrings() {
        #expect(Copy.changePersonButton == "Change person")
        #expect(Copy.personPickerTitle == "Who's lifting?")
        #expect(Copy.personPickerInstructions == "Tap the person to analyze.")
        #expect(Copy.noneOfTheseButton == "None of these")
        #expect(Copy.pickerImageUnavailable == "Couldn't load a frame from the video. Choose from the list.")
        #expect(Copy.manualChoiceNote == "You chose who to analyze.")
        // Deviation from the brief's "Analyzing…" (ellipsis character): the app already says "Analyzing..." with
        // three dots, and the re-run should read the same.
        #expect(Copy.rechoosingLabel == Copy.analyzing)
    }

    @Test func everyNewStringIsNonEmptyAndLivesInCopy() {
        let fixed = [
            Copy.changePersonButton, Copy.personPickerTitle, Copy.personPickerInstructions, Copy.noneOfTheseButton,
            Copy.pickerImageUnavailable, Copy.rechoosingLabel, Copy.manualChoiceNote, Copy.ambiguousBanner,
            Copy.ambiguousBannerNoChoice,
        ]
        for s in fixed {
            #expect(!s.trimmingCharacters(in: .whitespaces).isEmpty, "empty string in the picker copy")
            #expect(CopySource.containsLiteral(s), "'\(s)' must be a literal in Copy.swift")
        }
        #expect(!Copy.personLabel(1).isEmpty)
        #expect(!Copy.personAccessibilityLabel(1, position: .left).isEmpty)
    }

    @Test func personLabel() {
        #expect(Copy.personLabel(1) == "Person 1")
        #expect(Copy.personLabel(6) == "Person 6")
    }

    @Test func personAccessibilityLabel() {
        #expect(Copy.personAccessibilityLabel(1, position: .left) == "Person 1, on the left")
        #expect(Copy.personAccessibilityLabel(2, position: .centre) == "Person 2, in the centre")
        #expect(Copy.personAccessibilityLabel(2, position: .right) == "Person 2, on the right")
        #expect(Copy.personAccessibilityLabel(1, position: nil) == "Person 1", "no position: just the label")
        for n in 1...6 {
            for position in [PersonPickerPresentation.Position.left, .centre, .right] {
                #expect(Copy.personAccessibilityLabel(n, position: position).hasPrefix(Copy.personLabel(n) + ", "))
            }
        }
    }
}
