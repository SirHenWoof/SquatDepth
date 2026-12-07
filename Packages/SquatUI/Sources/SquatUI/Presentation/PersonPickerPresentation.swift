import Foundation
import SquatCore
import SquatPipeline

/// Display-ready person picker (milestone 5, P6). Pure; built from an `AnalysisSession`.
/// Contract: Tests/SquatUITests/PersonPickerPresentationTests.swift.
public struct PersonPickerPresentation: Sendable, Equatable {
    /// Where a person stands relative to the others (relative order, not absolute image thirds).
    public enum Position: Sendable, Equatable { case left, centre, right }

    public struct Person: Sendable, Equatable, Identifiable {
        public var id: TrackID
        /// 1-based, left to right (the `pickableTracks()` order).
        public var number: Int
        /// `Copy.personLabel(number)`.
        public var label: String
        /// `Copy.personAccessibilityLabel(number, position:)`.
        public var accessibilityLabel: String
        public var position: Position?
        /// Palette slot for this person's outline/button: `number - 1`.
        public var colorIndex: Int
        /// Player time of the frame that shows this person: the shared frame when `isInSharedFrame`, else their own
        /// `frame.missing` frame. nil when that index is outside `candidates.times`.
        public var frameTime: TimeInterval?
        /// True exactly when `id` is in `frame.present`.
        public var isInSharedFrame: Bool
        /// This person's own card moment (picker cards, T4): their `SubjectSelection.cardFrames` frame; nil when
        /// the selection gives none for them.
        public var card: Card?

        public init(
            id: TrackID, number: Int, label: String, accessibilityLabel: String, position: Position?, colorIndex: Int,
            frameTime: TimeInterval? = nil, isInSharedFrame: Bool = false, card: Card? = nil
        ) {
            self.card = card
            self.frameTime = frameTime
            self.isInSharedFrame = isInSharedFrame
            self.id = id
            self.number = number
            self.label = label
            self.accessibilityLabel = accessibilityLabel
            self.position = position
            self.colorIndex = colorIndex
        }
    }

    /// A person's card moment: the `SubjectSelection.cardFrames` frame for them.
    public struct Card: Sendable, Equatable {
        public var frameIndex: Int
        /// Player time (`playerTime(frameIndex:in:)`); nil when `frameIndex` is outside `candidates.times`.
        public var time: TimeInterval?
        public var basis: CardFrameBasis
        /// The person's box at `frameIndex`; nil without one.
        public var box: NormalizedBox?

        public init(frameIndex: Int, time: TimeInterval?, basis: CardFrameBasis, box: NormalizedBox?) {
            self.frameIndex = frameIndex
            self.time = time
            self.basis = basis
            self.box = box
        }
    }

    /// The full frame behind one card: everyone detected at that frame.
    public struct FullFrame: Sendable, Equatable {
        public var frameIndex: Int
        public var time: TimeInterval?
        /// Everyone with a detection at `frameIndex`, in presentation order.
        public var people: [Person]
        /// The card person this frame belongs to (always in `people`).
        public var focus: TrackID

        public init(frameIndex: Int, time: TimeInterval?, people: [Person], focus: TrackID) {
            self.frameIndex = frameIndex
            self.time = time
            self.people = people
            self.focus = focus
        }
    }

    /// The full frame behind `personID`'s card: everyone detected at that card frame, in presentation order (the
    /// focus person always included), at the card's time. nil for an unknown id or a person without a card.
    public func fullFrame(for personID: TrackID) -> FullFrame? {
        guard let focus = people.first(where: { $0.id == personID }), let card = focus.card else { return nil }
        let present = Set(presentAtCardFrame[card.frameIndex] ?? [])
        let shown = people.filter { $0.id == personID || present.contains($0.id) }
        return FullFrame(frameIndex: card.frameIndex, time: card.time, people: shown, focus: personID)
    }

    /// Pickable ids with a box at each card frame index (only card frames are stored). Same source as `Card.box`, so
    /// everyone listed in a full frame has an outline there (boxes and detections share keys in `SubjectTrack`).
    private var presentAtCardFrame: [Int: [TrackID]]

    /// Pickable people, left to right.
    public var people: [Person]
    /// `selection.pickerFrame(for: pickable, in: candidates)`; nil when there is nothing to show.
    public var frame: PickerFrame?
    /// Player time of `frame.frameIndex`: `candidates.times[i] + candidates.originalStartTime`; nil without a frame or
    /// when the index is out of bounds.
    public var frameTime: TimeInterval?
    /// "None of these" is offered (always true: dismissing returns to results).
    public var showsNoneOfThese: Bool
    /// True when reached from results ("Change person"), false when reached from an ambiguous run.
    public var returnsToResults: Bool

    public init(session: AnalysisSession, returnsToResults: Bool) {
        // One config for both calls, so the picker frame's minSquatMotion gate matches the pickable rule.
        let config = SubjectSelection.Config()
        let pickable = session.selection.pickableTracks(config: config)
        let candidates = session.candidates
        let frame = pickable.isEmpty ? nil : session.selection.pickerFrame(for: pickable, in: candidates, config: config)
        let sharedTime = frame.flatMap { Self.playerTime(frameIndex: $0.frameIndex, in: candidates) }
        let cardFrames = pickable.isEmpty
            ? [:] : session.selection.cardFrames(for: pickable, in: candidates, config: config)
        let tracks = Dictionary(
            pickable.compactMap { id in session.selection.track(id: id).map { (id, $0) } },
            uniquingKeysWith: { first, _ in first })
        self.people = pickable.enumerated().map { index, id in
            let number = index + 1
            let position = Self.position(index: index, count: pickable.count)
            let inShared = frame?.present.contains(id) ?? false
            let time: TimeInterval?
            if inShared {
                time = sharedTime
            } else {
                time = frame?.missing[id].flatMap { Self.playerTime(frameIndex: $0, in: candidates) }
            }
            let card = cardFrames[id].map { cf in
                Card(
                    frameIndex: cf.frameIndex, time: Self.playerTime(frameIndex: cf.frameIndex, in: candidates),
                    basis: cf.basis, box: tracks[id]?.boxes[cf.frameIndex]?.person)
            }
            return Person(
                id: id, number: number, label: Copy.personLabel(number),
                accessibilityLabel: Copy.personAccessibilityLabel(number, position: position),
                position: position, colorIndex: index, frameTime: time, isInSharedFrame: inShared, card: card)
        }
        var presentAt: [Int: [TrackID]] = [:]
        for index in Set(cardFrames.values.map(\.frameIndex)) {
            presentAt[index] = pickable.filter { tracks[$0]?.boxes[index]?.person != nil }
        }
        self.presentAtCardFrame = presentAt
        self.frame = frame
        self.frameTime = sharedTime
        self.showsNoneOfThese = true
        self.returnsToResults = returnsToResults
    }

    /// Player time of candidate frame `frameIndex`: `candidates.times[frameIndex] + candidates.originalStartTime`;
    /// nil when `frameIndex` is outside `candidates.times`.
    public static func playerTime(frameIndex: Int, in candidates: CandidateSet) -> TimeInterval? {
        guard candidates.times.indices.contains(frameIndex) else { return nil }
        return candidates.times[frameIndex] + candidates.originalStartTime
    }

    /// Relative position of the person at `index` (0-based, left to right) among `count` people.
    /// count < 2 or index out of range -> nil; first -> .left; last -> .right; others -> .centre.
    public static func position(index: Int, count: Int) -> Position? {
        guard count >= 2, (0..<count).contains(index) else { return nil }
        if index == 0 { return .left }
        if index == count - 1 { return .right }
        return .centre
    }
}
