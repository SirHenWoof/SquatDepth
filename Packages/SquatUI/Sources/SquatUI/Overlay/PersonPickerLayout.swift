import CoreGraphics
import Foundation
import SquatCore
import SquatPipeline

/// View-space layout of the person picker's tappable outlines (milestone 5, P8). Pure.
/// Contract: Tests/SquatUITests/PersonPickerLayoutTests.swift.
///
/// Boxes come from `TrackBox.person` at the shared picker frame and are mapped through `OverlayGeometry`
/// (aspect-fit video rect, y-up flip). People missing from the shared frame, unknown tracks, missing boxes and
/// non-finite boxes get no entry (they stay list-only in the picker).
public struct PersonPickerLayout: Sendable, Equatable {
    /// Padding on each side, as a fraction of the person box's width (x) and height (y).
    public static let padFraction = 0.06
    /// Extra upward extension, as a fraction of the person box's height (the nose isn't the top of the head).
    public static let headroomFraction = 0.12
    /// Minimum hit-target side, in points.
    public static let minHitSide: CGFloat = 44

    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: TrackID
        /// From the presentation.
        public var number: Int
        /// From the presentation.
        public var colorIndex: Int
        /// Padded, head-extended person box clamped to the video rect, in view points (top-left origin, y down).
        public var outline: CGRect
        /// `outline` grown to at least `minHitSide` x `minHitSide`, same centre.
        public var hitRect: CGRect
        /// Number badge position: top centre of the outline, `(outline.midX, outline.minY)`.
        public var labelPoint: CGPoint
        /// The person's anchor at the picker frame in view points; the outline centre when there is none.
        public var anchor: CGPoint

        public init(
            id: TrackID, number: Int, colorIndex: Int, outline: CGRect, hitRect: CGRect, labelPoint: CGPoint,
            anchor: CGPoint
        ) {
            self.id = id
            self.number = number
            self.colorIndex = colorIndex
            self.outline = outline
            self.hitRect = hitRect
            self.labelPoint = labelPoint
            self.anchor = anchor
        }
    }

    /// One per presentation person present in the shared picker frame with a usable box, presentation order.
    public var entries: [Entry]
    /// `OverlayGeometry.videoRect(contentAspect:in:)`; nil when the aspect or view size is unusable.
    public var videoRect: CGRect?

    /// Outlines for the presentation's people present in its shared picker frame (thin wrapper over
    /// `init(people:frameIndex:selection:viewSize:contentAspect:)`).
    public init(
        presentation: PersonPickerPresentation, selection: SubjectSelection, viewSize: CGSize, contentAspect: Double
    ) {
        // No shared frame: no people, but the video rect is still computed.
        let present = Set(presentation.frame?.present ?? [])
        self.init(
            people: presentation.people.filter { present.contains($0.id) },
            frameIndex: presentation.frame?.frameIndex ?? 0, selection: selection, viewSize: viewSize,
            contentAspect: contentAspect)
    }

    /// Outlines for `people` at `frameIndex` (picker cards, T3): one entry per given person whose track is in
    /// `selection` and has a usable box at that frame, in `people` order. No `present` filter: the caller chooses.
    public init(
        people: [PersonPickerPresentation.Person], frameIndex: Int, selection: SubjectSelection, viewSize: CGSize,
        contentAspect: Double
    ) {
        let rect = OverlayGeometry.videoRect(contentAspect: contentAspect, in: viewSize)
        self.videoRect = rect
        guard let rect else {
            self.entries = []
            return
        }
        self.entries = people.compactMap { person in
            Self.entry(for: person, frameIndex: frameIndex, selection: selection, in: rect)
        }
    }

    /// Shared entry maths: outline, hit rect, label point and anchor for one person at one frame; nil when the
    /// track is unknown or has no usable box there.
    static func entry(
        for person: PersonPickerPresentation.Person, frameIndex: Int, selection: SubjectSelection, in rect: CGRect
    ) -> Entry? {
        guard let track = selection.track(id: person.id),
              let box = track.boxes[frameIndex]?.person,
              let outline = outline(of: box, in: rect)
        else { return nil }
        var anchor = CGPoint(x: outline.midX, y: outline.midY)
        if let a = track.detections[frameIndex]?.anchor,
           let p = OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: a.x, y: a.y), in: rect) {
            anchor = p
        }
        return Entry(
            id: person.id, number: person.number, colorIndex: person.colorIndex, outline: outline,
            hitRect: hitRect(around: outline), labelPoint: CGPoint(x: outline.midX, y: outline.minY), anchor: anchor)
    }

    /// Padded, head-extended box clamped to 0...1, in view points; nil for a non-finite or unmappable box.
    static func outline(of box: NormalizedBox, in rect: CGRect) -> CGRect? {
        guard box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite else { return nil }
        let w = box.maxX - box.minX, h = box.maxY - box.minY
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }  // inverted or empty boxes are skipped
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        let minX = clamp(box.minX - padFraction * w), maxX = clamp(box.maxX + padFraction * w)
        let minY = clamp(box.minY - padFraction * h), maxY = clamp(box.maxY + (padFraction + headroomFraction) * h)
        guard maxX > minX, maxY > minY else { return nil }  // entirely outside the frame
        // Vision y is up: the normalized top-left corner (minX, maxY) is the view-space origin of the outline.
        guard let topLeft = OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: minX, y: maxY), in: rect),
              let bottomRight = OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: maxX, y: minY), in: rect)
        else { return nil }
        return CGRect(
            x: topLeft.x, y: topLeft.y, width: max(0, bottomRight.x - topLeft.x),
            height: max(0, bottomRight.y - topLeft.y))
    }

    /// `outline` grown on each axis to at least `minHitSide`, same centre; never shrunk.
    private static func hitRect(around outline: CGRect) -> CGRect {
        let dx = max(0, (minHitSide - outline.width) / 2), dy = max(0, (minHitSide - outline.height) / 2)
        return outline.insetBy(dx: -dx, dy: -dy)
    }

    /// The entry whose hit rect contains `point`; overlaps go to the nearest anchor (view space); nil outside all.
    public func hitTest(_ point: CGPoint) -> TrackID? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var best: (id: TrackID, distance: CGFloat)?
        for entry in entries where entry.hitRect.contains(point) {
            let dx = entry.anchor.x - point.x, dy = entry.anchor.y - point.y
            let d = dx * dx + dy * dy
            // Strictly nearer only, so an exact tie keeps the earlier entry.
            if best == nil || d < best!.distance { best = (entry.id, d) }
        }
        return best?.id
    }
}
