import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P8: `PersonPickerLayout` (pure) - tappable person outlines over the picker frame.
//
// CONTRACT
//  * `PersonPickerLayout(presentation:selection:viewSize:contentAspect:)`; `contentAspect` is the picker image's
//    width / height. `videoRect == OverlayGeometry.videoRect(contentAspect:in: viewSize)`.
//  * `entries`: one per `presentation.people` element (in that order) whose id is in `presentation.frame.present`,
//    whose track exists in `selection` (`track(id:)`) and has a finite box at `frame.frameIndex`. No frame, no
//    video rect, a person missing from the shared frame, an unknown track, a missing box or a non-finite box ->
//    no entry (never a crash).
//      - `id`, `number`, `colorIndex` copied from the presentation person.
//      - `outline`: `TrackBox.person` at the picker frame, padded `padFraction` (6%) of its width on the left and
//        right and 6% of its height top and bottom, plus `headroomFraction` (12%) of its height extra on top;
//        clamped to 0...1 (the video rect); mapped via `OverlayGeometry.videoRect`/`viewPoint` (y-up flip there).
//      - `hitRect`: outline grown to at least 44 x 44 pt per axis, same centre (never shrunk).
//      - `labelPoint`: `(outline.midX, outline.minY)` (badge on the top edge; chosen here, not in the brief).
//      - `anchor`: `SubjectTracking.anchor` of the picker-frame detection (hips, else knees, else shoulders/neck,
//        else ankles; mean of the present joints), mapped like the outline; outline centre when there is none.
//  * `hitTest(_:)`: in exactly one hit rect -> that id; in several -> nearest anchor by view-space (point)
//    distance, which is aspect-correct; exact ties -> the earlier entry (left to right); outside all -> nil.
// FAILING FIRST: the stub returns no entries, a nil video rect and a nil hit test.
//
// NOTE for the engineer: `SubjectTracking.anchor(of:)` is internal to SquatPipeline. These tests compute the
// expected anchor by hand (mean of the hips), so either a public wrapper or a local copy satisfies them.

private func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 1e-6) -> Bool { abs(a - b) <= eps }

private func close(_ a: CGRect?, _ b: CGRect, _ eps: CGFloat = 1e-6) -> Bool {
    guard let a else { return false }
    return close(a.minX, b.minX, eps) && close(a.minY, b.minY, eps) && close(a.width, b.width, eps)
        && close(a.height, b.height, eps)
}

private func close(_ a: CGPoint?, _ b: CGPoint, _ eps: CGFloat = 1e-6) -> Bool {
    guard let a else { return false }
    return close(a.x, b.x, eps) && close(a.y, b.y, eps)
}

/// Hand-built picker scenes: tracks with explicit boxes/detections, a presentation with explicit people/frame.
private enum PickerLayoutScene {
    struct Spec {
        var id: TrackID
        /// Person box at the picker frame (nil -> no box entry for that frame).
        var box: NormalizedBox?
        /// Hip midpoint at the picker frame (both hips at this point); nil -> a nose-only detection (no anchor).
        var hip: (x: Double, y: Double)?
        var present = true
        var number: Int? = nil
        var colorIndex: Int? = nil
    }

    static let pickerFrame = 1

    static func hips(_ x: Double, _ y: Double) -> PersonDetection {
        PersonDetection(joints: [
            .leftHip: Keypoint(x: x - 0.015625, y: y, confidence: 0.9),
            .rightHip: Keypoint(x: x + 0.015625, y: y, confidence: 0.9),
        ])
    }

    static func track(_ s: Spec) -> SubjectTrack {
        // Frame 0 is a decoy far away so using the wrong frame is caught.
        let decoyBox = NormalizedBox(minX: 0.0, minY: 0.0, maxX: 0.05, maxY: 0.05)
        var detections: [Int: PersonDetection] = [0: hips(0.02, 0.02)]
        var boxes: [Int: TrackBox] = [0: TrackBox(person: decoyBox, lowerBody: nil)]
        if let h = s.hip {
            detections[pickerFrame] = hips(h.x, h.y)
        } else {
            detections[pickerFrame] = PersonDetection(joints: [.nose: Keypoint(x: 0.5, y: 0.9, confidence: 0.9)])
        }
        if let b = s.box { boxes[pickerFrame] = TrackBox(person: b, lowerBody: nil) }
        return SubjectTrack(id: s.id, detections: detections, boxes: boxes)
    }

    static func selection(_ specs: [Spec], aspect: Double) -> SubjectSelection {
        SubjectSelection(
            tracks: specs.map(track), scores: [:], autoChoice: nil, status: .ambiguous, imageAspectRatio: aspect)
    }

    static func presentation(_ specs: [Spec]) -> PersonPickerPresentation {
        var p = PersonPickerPresentation(session: Fixtures.session(status: .ambiguous), returnsToResults: false)
        p.people = specs.enumerated().map { i, s in
            let n = s.number ?? i + 1
            return PersonPickerPresentation.Person(
                id: s.id, number: n, label: Copy.personLabel(n), accessibilityLabel: Copy.personLabel(n),
                position: nil, colorIndex: s.colorIndex ?? i, frameTime: 0, isInSharedFrame: s.present)
        }
        p.frame = PickerFrame(
            frameIndex: pickerFrame, present: specs.filter(\.present).map(\.id),
            missing: Dictionary(uniqueKeysWithValues: specs.filter { !$0.present }.map { ($0.id, 0) }))
        return p
    }

    static func layout(_ specs: [Spec], view: CGSize, aspect: Double) -> PersonPickerLayout {
        PersonPickerLayout(
            presentation: presentation(specs), selection: selection(specs, aspect: aspect), viewSize: view,
            contentAspect: aspect)
    }
}

private typealias Spec = PickerLayoutScene.Spec

/// A standard box: x 0.4...0.6 (w 0.2), y 0.2...0.7 (h 0.5). Padded: x 0.388...0.612, y 0.17...0.79.
private let standardBox = NormalizedBox(minX: 0.4, minY: 0.2, maxX: 0.6, maxY: 0.7)

@Suite("PersonPickerLayout: outlines")
struct PersonPickerLayoutOutlineTests {
    @Test func portraitImageInLandscapeViewIsPillarboxed() throws {
        // 9:16 image in 844 x 390: video rect x 312.3125, y 0, w 219.375, h 390.
        let l = PickerLayoutScene.layout(
            [Spec(id: 7, box: standardBox, hip: (0.5, 0.45))], view: CGSize(width: 844, height: 390), aspect: 9.0 / 16.0)
        #expect(close(l.videoRect, CGRect(x: 312.3125, y: 0, width: 219.375, height: 390)), "got \(String(describing: l.videoRect))")
        let e = try #require(l.entries.first)
        #expect(l.entries.count == 1)
        let expected = CGRect(
            x: 312.3125 + 0.388 * 219.375, y: (1 - 0.79) * 390, width: 0.224 * 219.375, height: 0.62 * 390)
        #expect(close(e.outline, expected), "got \(e.outline), want \(expected)")
        #expect(close(e.labelPoint, CGPoint(x: expected.midX, y: expected.minY)))
        #expect(close(e.anchor, CGPoint(x: 312.3125 + 0.5 * 219.375, y: (1 - 0.45) * 390)), "hip mean at frame 1")
    }

    @Test func landscapeImageInPortraitViewIsLetterboxed() throws {
        // 16:9 image in 390 x 844: video rect x 0, y 312.3125, w 390, h 219.375.
        let l = PickerLayoutScene.layout(
            [Spec(id: 3, box: standardBox, hip: (0.5, 0.45))], view: CGSize(width: 390, height: 844), aspect: 16.0 / 9.0)
        #expect(close(l.videoRect, CGRect(x: 0, y: 312.3125, width: 390, height: 219.375)), "got \(String(describing: l.videoRect))")
        let e = try #require(l.entries.first)
        let expected = CGRect(
            x: 0.388 * 390, y: 312.3125 + (1 - 0.79) * 219.375, width: 0.224 * 390, height: 0.62 * 219.375)
        #expect(close(e.outline, expected), "got \(e.outline), want \(expected)")
        #expect(close(e.anchor, CGPoint(x: 0.5 * 390, y: 312.3125 + 0.55 * 219.375)))
    }

    @Test func paddingIsSixPercentEachSideAndHeadroomTwelvePercentMore() throws {
        // Square image filling a 1000 x 1000 view: 1 normalized unit = 1000 pt.
        let box = NormalizedBox(minX: 0.3, minY: 0.1, maxX: 0.5, maxY: 0.6)  // w 0.2, h 0.5
        let l = PickerLayoutScene.layout([Spec(id: 1, box: box, hip: (0.4, 0.35))], view: CGSize(width: 1000, height: 1000), aspect: 1)
        let e = try #require(l.entries.first)
        let rawLeft: CGFloat = 300, rawRight: CGFloat = 500, rawTop: CGFloat = 400, rawBottom: CGFloat = 900
        #expect(close(rawLeft - e.outline.minX, 0.06 * 200), "left pad = 6% of width")
        #expect(close(e.outline.maxX - rawRight, 0.06 * 200), "right pad = 6% of width")
        #expect(close(e.outline.maxY - rawBottom, 0.06 * 500), "bottom pad = 6% of height")
        #expect(close(rawTop - e.outline.minY, (0.06 + 0.12) * 500), "top pad = 6% + 12% headroom of height")
        #expect(PersonPickerLayout.padFraction == 0.06)
        #expect(PersonPickerLayout.headroomFraction == 0.12)
    }

    @Test func outlineIsClampedToTheVideoRect() throws {
        // 1:1 image in a 600 x 400 view: video rect x 100, y 0, 400 x 400.
        let left = NormalizedBox(minX: 0.0, minY: 0.0, maxX: 0.1, maxY: 0.95)
        let right = NormalizedBox(minX: 0.9, minY: 0.3, maxX: 1.0, maxY: 0.6)
        let l = PickerLayoutScene.layout(
            [Spec(id: 1, box: left, hip: (0.05, 0.5)), Spec(id: 2, box: right, hip: (0.95, 0.45))],
            view: CGSize(width: 600, height: 400), aspect: 1)
        try #require(l.entries.count == 2)
        let vr = CGRect(x: 100, y: 0, width: 400, height: 400)
        // left: x -0.006 -> 0 ... 0.106; y -0.057 -> 0 ... 0.95 + 0.057 + 0.114 = 1.121 -> 1.
        #expect(close(l.entries[0].outline, CGRect(x: 100, y: 0, width: 0.106 * 400, height: 400)), "got \(l.entries[0].outline)")
        // right: x 0.894 ... 1.006 -> 1; y 0.282 ... 0.654.
        #expect(close(l.entries[1].outline, CGRect(x: 100 + 0.894 * 400, y: (1 - 0.654) * 400, width: 0.106 * 400, height: 0.372 * 400)),
                "got \(l.entries[1].outline)")
        for e in l.entries {
            #expect(e.outline.minX >= vr.minX - 1e-9 && e.outline.maxX <= vr.maxX + 1e-9)
            #expect(e.outline.minY >= vr.minY - 1e-9 && e.outline.maxY <= vr.maxY + 1e-9)
        }
    }

    @Test func tinyDistantPersonGetsA44PointHitRectCentredOnTheOutline() throws {
        // 400 x 400 square: box w 0.02 (8 pt), h 0.04 (16 pt) -> outline 8.96 x 19.84 pt.
        let tiny = NormalizedBox(minX: 0.50, minY: 0.40, maxX: 0.52, maxY: 0.44)
        let l = PickerLayoutScene.layout([Spec(id: 9, box: tiny, hip: (0.51, 0.42))], view: CGSize(width: 400, height: 400), aspect: 1)
        let e = try #require(l.entries.first)
        #expect(close(e.outline, CGRect(x: 0.4988 * 400, y: (1 - 0.4472) * 400, width: 0.0224 * 400, height: 0.0496 * 400)),
                "got \(e.outline)")
        #expect(close(e.hitRect.width, 44) && close(e.hitRect.height, 44), "got \(e.hitRect)")
        #expect(close(e.hitRect.midX, e.outline.midX) && close(e.hitRect.midY, e.outline.midY), "centred on the outline")
        #expect(PersonPickerLayout.minHitSide == 44)
    }

    @Test func hitRectGrowsOnlyTheShortAxisAndNeverShrinks() throws {
        // 1000 x 1000: box w 0.02 (20 pt) h 0.5 -> outline 22.4 x 590 pt.
        let thin = NormalizedBox(minX: 0.5, minY: 0.2, maxX: 0.52, maxY: 0.7)
        let l = PickerLayoutScene.layout(
            [Spec(id: 1, box: thin, hip: (0.51, 0.45)), Spec(id: 2, box: NormalizedBox(minX: 0.1, minY: 0.1, maxX: 0.3, maxY: 0.6), hip: (0.2, 0.35))],
            view: CGSize(width: 1000, height: 1000), aspect: 1)
        try #require(l.entries.count == 2)
        let a = l.entries[0]
        #expect(close(a.hitRect.width, 44) && close(a.hitRect.height, a.outline.height), "got \(a.hitRect) for \(a.outline)")
        #expect(close(a.hitRect.midX, a.outline.midX) && close(a.hitRect.midY, a.outline.midY))
        #expect(close(l.entries[1].hitRect, l.entries[1].outline), "a big outline is its own hit rect")
    }
}

@Suite("PersonPickerLayout: entries")
struct PersonPickerLayoutEntryTests {
    @Test func numberAndColourComeFromThePresentationAndMissingPeopleHaveNoEntry() {
        let l = PickerLayoutScene.layout(
            [
                Spec(id: 11, box: NormalizedBox(minX: 0.05, minY: 0.2, maxX: 0.2, maxY: 0.7), hip: (0.12, 0.45)),
                Spec(id: 12, box: NormalizedBox(minX: 0.4, minY: 0.2, maxX: 0.55, maxY: 0.7), hip: (0.47, 0.45), present: false),
                Spec(id: 13, box: NormalizedBox(minX: 0.7, minY: 0.2, maxX: 0.85, maxY: 0.7), hip: (0.77, 0.45)),
            ],
            view: CGSize(width: 800, height: 450), aspect: 16.0 / 9.0)
        #expect(l.entries.map(\.id) == [11, 13], "the person missing from the shared frame is list-only")
        #expect(l.entries.map(\.number) == [1, 3])
        #expect(l.entries.map(\.colorIndex) == [0, 2])
    }

    @Test func numbersAreCopiedNotRecomputed() {
        let l = PickerLayoutScene.layout(
            [
                Spec(id: 5, box: NormalizedBox(minX: 0.1, minY: 0.2, maxX: 0.3, maxY: 0.7), hip: (0.2, 0.45), number: 4, colorIndex: 5),
                Spec(id: 2, box: NormalizedBox(minX: 0.6, minY: 0.2, maxX: 0.8, maxY: 0.7), hip: (0.7, 0.45), number: 2, colorIndex: 3),
            ],
            view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.entries.map(\.id) == [5, 2], "presentation order, not id order")
        #expect(l.entries.map(\.number) == [4, 2])
        #expect(l.entries.map(\.colorIndex) == [5, 3])
    }

    @Test func missingBoxOrUnknownTrackGivesNoEntry() {
        let specs = [
            Spec(id: 1, box: nil, hip: (0.2, 0.45)),
            Spec(id: 2, box: NormalizedBox(minX: 0.6, minY: 0.2, maxX: 0.8, maxY: 0.7), hip: (0.7, 0.45)),
        ]
        let l = PickerLayoutScene.layout(specs, view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.entries.map(\.id) == [2], "no box at the picker frame -> no entry")

        // Presentation names a track the selection does not have.
        var p = PickerLayoutScene.presentation(specs + [Spec(id: 99, box: standardBox, hip: (0.5, 0.45))])
        p.frame?.present = [1, 2, 99]
        let l2 = PersonPickerLayout(
            presentation: p, selection: PickerLayoutScene.selection(specs, aspect: 1),
            viewSize: CGSize(width: 400, height: 400), contentAspect: 1)
        #expect(l2.entries.map(\.id) == [2])
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func nonFiniteBoxIsSkippedWithoutCrashing(bad: Double) {
        let good = NormalizedBox(minX: 0.6, minY: 0.2, maxX: 0.8, maxY: 0.7)
        for broken in [
            NormalizedBox(minX: bad, minY: 0.2, maxX: 0.3, maxY: 0.7),
            NormalizedBox(minX: 0.1, minY: bad, maxX: 0.3, maxY: 0.7),
            NormalizedBox(minX: 0.1, minY: 0.2, maxX: bad, maxY: 0.7),
            NormalizedBox(minX: 0.1, minY: 0.2, maxX: 0.3, maxY: bad),
        ] {
            let l = PickerLayoutScene.layout(
                [Spec(id: 1, box: broken, hip: (0.2, 0.45)), Spec(id: 2, box: good, hip: (0.7, 0.45))],
                view: CGSize(width: 400, height: 400), aspect: 1)
            #expect(l.entries.map(\.id) == [2], "broken box \(broken)")
            for e in l.entries {
                #expect(e.outline.origin.x.isFinite && e.outline.origin.y.isFinite && e.outline.width.isFinite && e.outline.height.isFinite)
            }
        }
    }

    @Test func noFrameOrUnusableGeometryGivesNoEntries() {
        let specs = [Spec(id: 1, box: standardBox, hip: (0.5, 0.45))]
        var p = PickerLayoutScene.presentation(specs)
        p.frame = nil
        let sel = PickerLayoutScene.selection(specs, aspect: 1)
        #expect(PersonPickerLayout(presentation: p, selection: sel, viewSize: CGSize(width: 400, height: 400), contentAspect: 1).entries.isEmpty)
        for (size, aspect) in [(CGSize.zero, 1.0), (CGSize(width: 400, height: 400), 0), (CGSize(width: 400, height: 400), .nan)] {
            let l = PersonPickerLayout(
                presentation: PickerLayoutScene.presentation(specs), selection: sel, viewSize: size, contentAspect: aspect)
            #expect(l.entries.isEmpty)
            #expect(l.videoRect == nil)
            #expect(l.hitTest(CGPoint(x: 200, y: 200)) == nil)
        }
    }

    @Test func missingAnchorFallsBackToTheOutlineCentre() throws {
        let l = PickerLayoutScene.layout([Spec(id: 1, box: standardBox, hip: nil)], view: CGSize(width: 400, height: 400), aspect: 1)
        let e = try #require(l.entries.first, "a nose-only detection still has a box and gets an entry")
        #expect(close(e.anchor, CGPoint(x: e.outline.midX, y: e.outline.midY)))
    }

    @Test func realTwoPersonSessionLaysOutBothLeftToRightInsideTheVideoRect() throws {
        let s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/imports/a.mov"))
        let p = PersonPickerPresentation(session: s, returnsToResults: false)
        try #require(p.people.count == 2 && p.frame?.present.count == 2, "setup")
        let view = CGSize(width: 390, height: 844)
        let l = PersonPickerLayout(presentation: p, selection: s.selection, viewSize: view, contentAspect: s.candidates.imageAspectRatio)
        let vr = try #require(OverlayGeometry.videoRect(contentAspect: s.candidates.imageAspectRatio, in: view))
        #expect(close(l.videoRect, vr))
        #expect(l.entries.map(\.id) == p.people.map(\.id))
        #expect(l.entries.count == 2)
        if l.entries.count == 2 { #expect(l.entries[0].outline.midX < l.entries[1].outline.midX, "left to right") }
        for e in l.entries {
            #expect(e.outline.minX >= vr.minX - 1e-6 && e.outline.maxX <= vr.maxX + 1e-6)
            #expect(e.outline.minY >= vr.minY - 1e-6 && e.outline.maxY <= vr.maxY + 1e-6)
            #expect(l.hitTest(e.anchor) == e.id, "tapping a person's own anchor selects them")
        }
    }
}

@Suite("PersonPickerLayout: hit testing")
struct PersonPickerLayoutHitTests {
    /// Two separated people in a 400 x 400 square view.
    let separated = PickerLayoutScene.layout(
        [
            Spec(id: 21, box: NormalizedBox(minX: 0.1, minY: 0.2, maxX: 0.3, maxY: 0.7), hip: (0.2, 0.45)),
            Spec(id: 22, box: NormalizedBox(minX: 0.6, minY: 0.2, maxX: 0.8, maxY: 0.7), hip: (0.7, 0.45)),
        ],
        view: CGSize(width: 400, height: 400), aspect: 1)

    @Test func insideOneHitRectGivesThatPerson() {
        #expect(separated.entries.count == 2)
        #expect(separated.hitTest(CGPoint(x: 0.2 * 400, y: 0.5 * 400)) == 21)
        #expect(separated.hitTest(CGPoint(x: 0.7 * 400, y: 0.5 * 400)) == 22)
    }

    @Test func outsideEveryHitRectIsNil() {
        #expect(separated.hitTest(CGPoint(x: 0.45 * 400, y: 0.5 * 400)) == nil, "the gap between them")
        #expect(separated.hitTest(CGPoint(x: 5, y: 5)) == nil)
        #expect(separated.hitTest(CGPoint(x: -100, y: 200)) == nil)
    }

    @Test func headroomIsTappable() {
        // Box top y = 0.7 -> view 120; padded top y = 0.79 -> view 84. A tap at 100 is above the box but in the outline.
        #expect(separated.hitTest(CGPoint(x: 0.2 * 400, y: 100)) == 21)
    }

    @Test func tinyPersonIsTappableWithinThe44PointTarget() throws {
        let tiny = NormalizedBox(minX: 0.50, minY: 0.40, maxX: 0.52, maxY: 0.44)
        let l = PickerLayoutScene.layout([Spec(id: 9, box: tiny, hip: (0.51, 0.42))], view: CGSize(width: 400, height: 400), aspect: 1)
        let e = try #require(l.entries.first)
        #expect(l.hitTest(CGPoint(x: e.outline.midX + 20, y: e.outline.midY)) == 9, "inside 44 pt, outside the outline")
        #expect(l.hitTest(CGPoint(x: e.outline.midX + 23, y: e.outline.midY)) == nil, "beyond 22 pt from the centre")
    }

    @Test func overlapGoesToTheNearestAnchor() {
        // Same box for both; anchors left and right of centre.
        let box = NormalizedBox(minX: 0.3, minY: 0.2, maxX: 0.7, maxY: 0.8)
        let l = PickerLayoutScene.layout(
            [Spec(id: 1, box: box, hip: (0.4, 0.5)), Spec(id: 2, box: box, hip: (0.6, 0.5))],
            view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.entries.count == 2)
        #expect(l.hitTest(CGPoint(x: 0.42 * 400, y: 0.5 * 400)) == 1)
        #expect(l.hitTest(CGPoint(x: 0.58 * 400, y: 0.3 * 400)) == 2)
    }

    @Test func overlapDistanceIsAspectCorrected() {
        // 16:9 image filling 1600 x 900. Tap at normalized (0.5, 0.5) = view (800, 450).
        // Anchor A (0.6, 0.5): normalized distance 0.10, view distance 160 pt.
        // Anchor B (0.5, 0.65): normalized distance 0.15, view distance 135 pt -> B is nearer on screen.
        let box = NormalizedBox(minX: 0.3, minY: 0.2, maxX: 0.7, maxY: 0.8)
        let l = PickerLayoutScene.layout(
            [Spec(id: 1, box: box, hip: (0.6, 0.5)), Spec(id: 2, box: box, hip: (0.5, 0.65))],
            view: CGSize(width: 1600, height: 900), aspect: 16.0 / 9.0)
        #expect(l.entries.count == 2)
        #expect(l.hitTest(CGPoint(x: 800, y: 450)) == 2, "raw normalized distance would wrongly pick 1")
    }

    @Test func overlapUsesThePickerFrameAnchorNotAnotherFrame() {
        // Frame 0 puts both anchors at (0.02, 0.02); frame 1 is the picker frame.
        let box = NormalizedBox(minX: 0.3, minY: 0.2, maxX: 0.7, maxY: 0.8)
        let l = PickerLayoutScene.layout(
            [Spec(id: 1, box: box, hip: (0.35, 0.5)), Spec(id: 2, box: box, hip: (0.65, 0.5))],
            view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.hitTest(CGPoint(x: 0.64 * 400, y: 0.5 * 400)) == 2)
        #expect(l.hitTest(CGPoint(x: 0.36 * 400, y: 0.5 * 400)) == 1)
    }

    @Test func overlapWithoutAnchorsUsesOutlineCentres() {
        // Nose-only detections: anchors fall back to outline centres.
        let l = PickerLayoutScene.layout(
            [
                Spec(id: 1, box: NormalizedBox(minX: 0.2, minY: 0.2, maxX: 0.5, maxY: 0.7), hip: nil),
                Spec(id: 2, box: NormalizedBox(minX: 0.4, minY: 0.2, maxX: 0.7, maxY: 0.7), hip: nil),
            ],
            view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.entries.count == 2)
        // Overlap x 0.382...0.518 (padded). Tap at x 0.42 is nearer centre 1 (0.35) than centre 2 (0.55).
        #expect(l.hitTest(CGPoint(x: 0.42 * 400, y: 0.5 * 400)) == 1)
        #expect(l.hitTest(CGPoint(x: 0.48 * 400, y: 0.5 * 400)) == 2)
    }

    @Test func exactTieGoesToTheEarlierEntry() {
        // Dyadic values so both distances are exactly 50 pt in floating point.
        let box = NormalizedBox(minX: 0.25, minY: 0.25, maxX: 0.75, maxY: 0.75)
        let l = PickerLayoutScene.layout(
            [Spec(id: 8, box: box, hip: (0.375, 0.5)), Spec(id: 3, box: box, hip: (0.625, 0.5))],
            view: CGSize(width: 400, height: 400), aspect: 1)
        #expect(l.entries.count == 2)
        #expect(l.hitTest(CGPoint(x: 200, y: 200)) == 8, "equidistant -> first (leftmost-numbered) entry")
    }
}

@Suite("PersonPickerLayout: determinism")
struct PersonPickerLayoutDeterminismTests {
    @Test func sameInputsGiveIdenticalLayoutsAndHits() {
        let specs = [
            Spec(id: 1, box: NormalizedBox(minX: 0.2, minY: 0.2, maxX: 0.5, maxY: 0.7), hip: (0.33, 0.45)),
            Spec(id: 2, box: NormalizedBox(minX: 0.4, minY: 0.15, maxX: 0.7, maxY: 0.75), hip: (0.57, 0.42)),
        ]
        let view = CGSize(width: 390, height: 844)
        let a = PickerLayoutScene.layout(specs, view: view, aspect: 16.0 / 9.0)
        let b = PickerLayoutScene.layout(specs, view: view, aspect: 16.0 / 9.0)
        #expect(a.entries.count == 2)
        #expect(a == b)
        // Track order inside the selection must not matter.
        let reversed = PersonPickerLayout(
            presentation: PickerLayoutScene.presentation(specs),
            selection: PickerLayoutScene.selection(specs.reversed(), aspect: 16.0 / 9.0),
            viewSize: view, contentAspect: 16.0 / 9.0)
        #expect(reversed == a)
        var hitsA: [TrackID?] = [], hitsB: [TrackID?] = []
        for x in stride(from: 0.0, through: 390.0, by: 13) {
            for y in stride(from: 300.0, through: 550.0, by: 11) {
                hitsA.append(a.hitTest(CGPoint(x: x, y: y)))
                hitsB.append(b.hitTest(CGPoint(x: x, y: y)))
            }
        }
        #expect(hitsA == hitsB)
        #expect(hitsA.contains(1) && hitsA.contains(2), "the grid touches both people")
    }
}

// Picker cards, T3: `init(people:frameIndex:selection:viewSize:contentAspect:)`.
//  * Outlines every given person whose track exists in `selection` and has a finite, usable box at `frameIndex`
//    (no `present` filter: the people array is the caller's choice). Same maths, order, videoRect and hitTest as
//    the old init at that frame. A person with no box (or no track) at `frameIndex` gets no entry.
@Suite("PersonPickerLayout: any frame (people:frameIndex:)")
struct PersonPickerLayoutAnyFrameTests {
    private let view = CGSize(width: 390, height: 844)
    private let aspect = 16.0 / 9.0
    private let specs = [
        Spec(id: 1, box: NormalizedBox(minX: 0.2, minY: 0.2, maxX: 0.5, maxY: 0.7), hip: (0.33, 0.45)),
        Spec(id: 2, box: NormalizedBox(minX: 0.4, minY: 0.15, maxX: 0.7, maxY: 0.75), hip: (0.57, 0.42)),
    ]

    @Test func equalsTheOldInitAtTheSameFrame() {
        let old = PickerLayoutScene.layout(specs, view: view, aspect: aspect)
        let new = PersonPickerLayout(
            people: PickerLayoutScene.presentation(specs).people, frameIndex: PickerLayoutScene.pickerFrame,
            selection: PickerLayoutScene.selection(specs, aspect: aspect), viewSize: view, contentAspect: aspect)
        #expect(old.entries.count == 2)
        #expect(new == old)
    }

    @Test func hitTestMatchesTheOldInit() {
        let old = PickerLayoutScene.layout(specs, view: view, aspect: aspect)
        let new = PersonPickerLayout(
            people: PickerLayoutScene.presentation(specs).people, frameIndex: PickerLayoutScene.pickerFrame,
            selection: PickerLayoutScene.selection(specs, aspect: aspect), viewSize: view, contentAspect: aspect)
        var seen = Set<TrackID>()
        for x in stride(from: 0.0, through: 390.0, by: 13) {
            for y in stride(from: 300.0, through: 550.0, by: 11) {
                let p = CGPoint(x: x, y: y)
                #expect(new.hitTest(p) == old.hitTest(p))
                if let id = new.hitTest(p) { seen.insert(id) }
            }
        }
        #expect(seen == [1, 2], "the grid touches both people")
    }

    @Test func personWithoutABoxAtTheFrameGetsNoEntry() {
        let withNoBox = specs + [Spec(id: 3, box: nil, hip: (0.8, 0.4))]
        let layout = PersonPickerLayout(
            people: PickerLayoutScene.presentation(withNoBox).people, frameIndex: PickerLayoutScene.pickerFrame,
            selection: PickerLayoutScene.selection(withNoBox, aspect: aspect), viewSize: view, contentAspect: aspect)
        #expect(layout.entries.map(\.id) == [1, 2])
    }

    @Test func personWithoutATrackGetsNoEntry() {
        let people = PickerLayoutScene.presentation(specs + [Spec(id: 9, box: nil, hip: nil)]).people
        let layout = PersonPickerLayout(
            people: people, frameIndex: PickerLayoutScene.pickerFrame,
            selection: PickerLayoutScene.selection(specs, aspect: aspect), viewSize: view, contentAspect: aspect)
        #expect(layout.entries.map(\.id) == [1, 2])
    }

    @Test func usesTheBoxAtTheRequestedFrameNotTheSharedOne() throws {
        // Frame 0 holds the decoy box (0,0)-(0.05,0.05); frame 1 the real one. Asking for frame 0 must use the decoy.
        let people = PickerLayoutScene.presentation(specs).people
        let sel = PickerLayoutScene.selection(specs, aspect: 1)
        let l0 = PersonPickerLayout(people: people, frameIndex: 0, selection: sel, viewSize: CGSize(width: 1000, height: 1000), contentAspect: 1)
        let l1 = PersonPickerLayout(people: people, frameIndex: 1, selection: sel, viewSize: CGSize(width: 1000, height: 1000), contentAspect: 1)
        try #require(l0.entries.count == 2 && l1.entries.count == 2)
        #expect(l0.entries[0].outline.maxX < 100, "decoy box is tiny and at the bottom-left, got \(l0.entries[0].outline)")
        #expect(l1.entries[0].outline.minX > 100)
    }

    @Test func personNotMarkedPresentStillGetsAnEntryWhenTheyHaveABox() {
        // The new init has no `present` filter; the old one skips this person.
        let s = [Spec(id: 1, box: NormalizedBox(minX: 0.2, minY: 0.2, maxX: 0.5, maxY: 0.7), hip: (0.33, 0.45), present: false)]
        let layout = PersonPickerLayout(
            people: PickerLayoutScene.presentation(s).people, frameIndex: PickerLayoutScene.pickerFrame,
            selection: PickerLayoutScene.selection(s, aspect: aspect), viewSize: view, contentAspect: aspect)
        #expect(layout.entries.map(\.id) == [1])
    }

    @Test func unusableViewGivesNoVideoRectAndNoEntries() {
        let layout = PersonPickerLayout(
            people: PickerLayoutScene.presentation(specs).people, frameIndex: 1,
            selection: PickerLayoutScene.selection(specs, aspect: aspect), viewSize: .zero, contentAspect: aspect)
        #expect(layout.videoRect == nil && layout.entries.isEmpty)
    }
}
