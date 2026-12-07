import CoreGraphics
import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

// Picker cards, task T3: `PersonCardCrop.rect(forBox:imageSize:)` (pure).
//
// CONTRACT (the engineer must meet exactly this)
//  * Input: Vision-style normalized box (y up) on an UPRIGHT image of `imageSize` pixels. Output: integer-valued
//    pixel rect, top-left origin (y down), inside [0,W] x [0,H]. Not clamped before padding.
//  * Pixel box (y flipped): left = minX*W, right = maxX*W, top = (1-maxY)*H, bottom = (1-minY)*H; w, h its size.
//  * Padded box ("P"): left - 0.15w, right + 0.15w, top - (0.15 + 0.12)h, bottom + 0.15h
//    (cardPadFraction; headroom = PersonPickerLayout.headroomFraction 0.12, extra on top only).
//  * Card: centre = centre of P. Grow the SHORT axis of P to aspect 3:4 (width = 0.75 * height): if P.w/P.h < 0.75
//    the width grows to 0.75*P.h, else the height grows to P.w/0.75. Then height = max(height, 0.25*H) with the
//    width following the aspect (min height; applies to width too, so aspect is kept).
//  * Fit: if the card is larger than the image on an axis, scale it (aspect kept) by min(W/w, H/h), keeping the
//    desired centre. Then shift the card the minimum amount into [0,W] x [0,H] ("keeps the centre as far as
//    possible" = the centre stays at the desired centre unless that would leave the image, then it moves only as far
//    as needed on that axis). The box may end up clipped when the card is scaled down.
//  * Rounding: outward to integers: origin = floor, far edge = ceil, then clamp to the image. So the result
//    contains the exact (unrounded) card and each edge is within 1 px of it; shifted edges at 0 / W are exact.
//    Aspect check therefore allows |w - 0.75*h| <= 2 px.
//  * nil for: non-finite coordinates, inverted (min > max) or empty (min == max) box, a box fully outside the
//    unit square, image width or height not finite or <= 0. Never traps.
// FAILING FIRST: the stub returns nil (the garbage-input tests pass trivially against it).

private let eps = 1e-6
private let wide = CGSize(width: 1280, height: 720)

private func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> NormalizedBox {
    NormalizedBox(minX: x0, minY: y0, maxX: x1, maxY: y1)
}

/// Exact padded box in pixel space (top-left origin), unclamped.
private func padded(_ b: NormalizedBox, _ s: CGSize) -> CGRect {
    let w = (b.maxX - b.minX) * s.width, h = (b.maxY - b.minY) * s.height
    let left = b.minX * s.width, top = (1 - b.maxY) * s.height
    let pad = PersonCardCrop.cardPadFraction
    return CGRect(
        x: left - pad * w, y: top - (pad + PersonPickerLayout.headroomFraction) * h, width: w * (1 + 2 * pad),
        height: h * (1 + 2 * pad + PersonPickerLayout.headroomFraction))
}

private func pixelBox(_ b: NormalizedBox, _ s: CGSize) -> CGRect {
    CGRect(
        x: b.minX * s.width, y: (1 - b.maxY) * s.height, width: (b.maxX - b.minX) * s.width,
        height: (b.maxY - b.minY) * s.height)
}

private func isInteger(_ r: CGRect) -> Bool {
    [r.minX, r.minY, r.width, r.height].allSatisfy { $0 == $0.rounded() }
}

private func inside(_ r: CGRect, _ s: CGSize) -> Bool {
    r.minX >= 0 && r.minY >= 0 && r.maxX <= s.width && r.maxY <= s.height && r.width > 0 && r.height > 0
}

private func aspectOK(_ r: CGRect) -> Bool { abs(r.width - 0.75 * r.height) <= 2 }

private func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
    outer.minX <= inner.minX + eps && outer.minY <= inner.minY + eps && outer.maxX >= inner.maxX - eps
        && outer.maxY >= inner.maxY - eps
}

@Suite("PersonCardCrop: constants")
struct PersonCardCropConstantTests {
    @Test func constants() {
        #expect(PersonCardCrop.cardPadFraction == 0.15)
        #expect(PersonCardCrop.cardAspect == 0.75)
        #expect(PersonCardCrop.minHeightFraction == 0.25)
    }
}

@Suite("PersonCardCrop: geometry")
struct PersonCardCropGeometryTests {
    @Test func centredBoxIsThreeByFourAndContainsThePaddedBox() throws {
        let b = box(0.4, 0.2, 0.6, 0.7)
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        #expect(isInteger(r))
        #expect(inside(r, wide))
        #expect(aspectOK(r), "got \(r)")
        #expect(contains(r, padded(b, wide)), "got \(r), padded \(padded(b, wide))")
        // P is 332.8 x 511.2 (taller than 3:4) so the height is unchanged (each edge within 1 px) and the card is
        // centred on P: centre x 640, centre y 374.4.
        #expect(abs(r.height - 511.2) <= 2)
        #expect(abs(r.midX - 640) <= 1 && abs(r.midY - 374.4) <= 1, "got \(r)")
    }

    @Test func headRoomIsAtLeastTwelvePercentOfBoxHeightWhenSpaceAllows() throws {
        let b = box(0.4, 0.2, 0.6, 0.7)
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        let px = pixelBox(b, wide)
        #expect(px.minY - r.minY >= 0.12 * px.height, "top margin \(px.minY - r.minY)")
    }

    @Test func boxAtTheTopEdgeShiftsDownAndStartsAtZero() throws {
        let b = box(0.4, 0.6, 0.6, 1.0)  // touches the top (Vision y = 1)
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        #expect(r.minY == 0, "got \(r)")
        #expect(inside(r, wide) && isInteger(r) && aspectOK(r))
        // P is 332.8 x 408.96 (288 * 1.42), wider than 3:4, so the height grows to 332.8 / 0.75 = 443.73; not
        // clipped: shifting keeps the size.
        #expect(abs(r.height - 443.73) <= 2, "got \(r)")
        #expect(contains(r, pixelBox(b, wide)))
    }

    @Test func boxAtTheBottomEdgeEndsAtImageHeight() throws {
        let b = box(0.4, 0.0, 0.6, 0.4)
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        #expect(r.maxY == 720, "got \(r)")
        #expect(inside(r, wide) && aspectOK(r))
        #expect(contains(r, pixelBox(b, wide)))
    }

    @Test func boxAtTheLeftAndRightEdges() throws {
        let l = try #require(PersonCardCrop.rect(forBox: box(0.0, 0.3, 0.1, 0.7), imageSize: wide))
        #expect(l.minX == 0 && inside(l, wide) && aspectOK(l), "got \(l)")
        let r = try #require(PersonCardCrop.rect(forBox: box(0.9, 0.3, 1.0, 0.7), imageSize: wide))
        #expect(r.maxX == 1280 && inside(r, wide) && aspectOK(r), "got \(r)")
    }

    @Test func boxesInEachCornerGiveAnInBoundsRect() throws {
        let corners: [(NormalizedBox, KeyPath<CGRect, CGFloat>, CGFloat, KeyPath<CGRect, CGFloat>, CGFloat)] = [
            (box(0.0, 0.8, 0.1, 1.0), \.minX, 0, \.minY, 0),  // top-left
            (box(0.9, 0.8, 1.0, 1.0), \.maxX, 1280, \.minY, 0),  // top-right
            (box(0.0, 0.0, 0.1, 0.2), \.minX, 0, \.maxY, 720),  // bottom-left
            (box(0.9, 0.0, 1.0, 0.2), \.maxX, 1280, \.maxY, 720),  // bottom-right
        ]
        for (b, kx, vx, ky, vy) in corners {
            let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide), "box \(b)")
            #expect(inside(r, wide) && isInteger(r) && aspectOK(r), "got \(r) for \(b)")
            #expect(r[keyPath: kx] == vx && r[keyPath: ky] == vy, "got \(r) for \(b)")
            #expect(contains(r, pixelBox(b, wide)), "card must contain the box, got \(r) for \(b)")
        }
    }

    @Test func boxTallerThanTheImageGivesFullHeightAndCentreKept() throws {
        // Full-height box, 256 px wide. P is 332.8 x 1022.4; card 766.8 x 1022.4 > image, scaled by
        // min(1280/766.8, 720/1022.4) = 0.7042 to 540 x 720 (full height). Centre x 640 -> x 370...910.
        let c = try #require(PersonCardCrop.rect(forBox: box(0.4, 0.0, 0.6, 1.0), imageSize: wide))
        #expect(c.minY == 0 && c.height == 720, "got \(c)")
        #expect(abs(c.width - 540) <= 2, "got \(c)")
        #expect(abs(c.midX - 640) <= 1, "centre kept, got \(c)")
        #expect(inside(c, wide) && aspectOK(c))
        // Off-centre: the desired centre would leave the image, so it moves only as far as needed.
        let l = try #require(PersonCardCrop.rect(forBox: box(0.1, 0.0, 0.3, 1.0), imageSize: wide))
        #expect(l.minX == 0 && l.height == 720 && abs(l.width - 540) <= 2, "got \(l)")
        let r = try #require(PersonCardCrop.rect(forBox: box(0.7, 0.0, 0.9, 1.0), imageSize: wide))
        #expect(r.maxX == 1280 && r.height == 720 && abs(r.width - 540) <= 2, "got \(r)")
    }

    @Test func tinyBoxGetsTheMinimumQuarterHeight() throws {
        let b = box(0.49, 0.48, 0.51, 0.52)  // 25.6 x 28.8 px
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        #expect(r.height >= 180 && r.height <= 182, "25% of 720 is 180, got \(r)")
        #expect(abs(r.width - 135) <= 2, "got \(r)")
        #expect(inside(r, wide) && isInteger(r))
        #expect(contains(r, padded(b, wide)))
        // Uses the actual image size.
        let big = CGSize(width: 2560, height: 1440)
        let r2 = try #require(PersonCardCrop.rect(forBox: b, imageSize: big))
        #expect(r2.height >= 360 && r2.height <= 362, "got \(r2)")
    }

    @Test func wideSquatBottomBoxStillGetsThreeByFour() throws {
        let b = box(0.3, 0.3, 0.6, 0.55)  // 384 x 180 px, wider than tall
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        #expect(aspectOK(r) && inside(r, wide) && isInteger(r), "got \(r)")
        #expect(contains(r, padded(b, wide)), "got \(r), padded \(padded(b, wide))")
        // P is 499.2 x 255.6, wider than 3:4, so the width is kept and the height grows to 665.6.
        #expect(abs(r.width - 499.2) <= 2 && abs(r.height - 665.6) <= 2, "got \(r)")
        // Extremely wide: card is scaled to the image; still 3:4 and in bounds.
        let x = try #require(PersonCardCrop.rect(forBox: box(0.1, 0.1, 0.9, 0.4), imageSize: wide))
        #expect(aspectOK(x) && inside(x, wide) && x.height == 720, "got \(x)")
    }

    @Test func portraitImage() throws {
        let s = CGSize(width: 720, height: 1280)
        let b = box(0.3, 0.3, 0.7, 0.7)  // 288 x 512 px
        let r = try #require(PersonCardCrop.rect(forBox: b, imageSize: s))
        #expect(aspectOK(r) && inside(r, s) && isInteger(r), "got \(r)")
        #expect(contains(r, padded(b, s)), "got \(r), padded \(padded(b, s))")
    }

    @Test func mappingUsesTheActualPixelSize() throws {
        let b = box(0.4, 0.2, 0.6, 0.7)
        let small = try #require(PersonCardCrop.rect(forBox: b, imageSize: wide))
        let big = try #require(PersonCardCrop.rect(forBox: b, imageSize: CGSize(width: 2560, height: 1440)))
        #expect(abs(big.minX - 2 * small.minX) <= 2 && abs(big.minY - 2 * small.minY) <= 2, "\(small) vs \(big)")
        #expect(abs(big.width - 2 * small.width) <= 3 && abs(big.height - 2 * small.height) <= 3)
        #expect(inside(big, CGSize(width: 2560, height: 1440)))
    }

    @Test func yIsFlippedVisionBottomIsPixelBottom() throws {
        // 128 px wide boxes: the 3:4 card is ~222 px tall, so it stays in one half of the 720 px image.
        let r = try #require(PersonCardCrop.rect(forBox: box(0.45, 0.0, 0.55, 0.1), imageSize: wide))
        #expect(r.maxY == 720 && r.minY > 360, "a box at Vision y~0 is at the bottom, got \(r)")
        let t = try #require(PersonCardCrop.rect(forBox: box(0.45, 0.9, 0.55, 1.0), imageSize: wide))
        #expect(t.minY == 0 && t.maxY < 360, "got \(t)")
    }

    @Test func partlyOutsideBoxStillGivesAnInBoundsRect() throws {
        let r = try #require(PersonCardCrop.rect(forBox: box(-0.1, 0.3, 0.1, 0.7), imageSize: wide))
        #expect(inside(r, wide) && aspectOK(r) && isInteger(r), "got \(r)")
    }
}

@Suite("PersonCardCrop: garbage inputs")
struct PersonCardCropGarbageTests {
    @Test func badBoxesReturnNil() {
        let nan = Double.nan, inf = Double.infinity
        let bad: [NormalizedBox] = [
            box(nan, 0.2, 0.6, 0.7), box(0.4, nan, 0.6, 0.7), box(0.4, 0.2, nan, 0.7), box(0.4, 0.2, 0.6, nan),
            box(0.4, 0.2, inf, 0.7), box(-inf, 0.2, 0.6, 0.7), box(0.4, 0.2, 0.6, inf),
            box(0.6, 0.2, 0.4, 0.7),  // inverted x
            box(0.4, 0.7, 0.6, 0.2),  // inverted y
            box(0.5, 0.2, 0.5, 0.7),  // zero width
            box(0.4, 0.5, 0.6, 0.5),  // zero height
            box(1.2, 0.2, 1.5, 0.7),  // right of the frame
            box(0.4, 1.2, 0.6, 1.5),  // above
            box(-0.5, 0.2, -0.2, 0.7),  // left
            box(0.4, -0.5, 0.6, -0.2),  // below
        ]
        for b in bad { #expect(PersonCardCrop.rect(forBox: b, imageSize: wide) == nil, "box \(b)") }
    }

    @Test func badImageSizesReturnNil() {
        let b = box(0.4, 0.2, 0.6, 0.7)
        let sizes = [
            CGSize.zero, CGSize(width: 0, height: 720), CGSize(width: 1280, height: 0), CGSize(width: -1280, height: 720),
            CGSize(width: 1280, height: -1), CGSize(width: Double.nan, height: 720), CGSize(width: 1280, height: Double.infinity),
        ]
        for s in sizes { #expect(PersonCardCrop.rect(forBox: b, imageSize: s) == nil, "size \(s)") }
    }
}
