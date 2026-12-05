import CoreGraphics
import Foundation
import Testing
@testable import SquatUI

// Milestone 4 (T4): pure overlay geometry (aspect-fit video rect, normalized -> view mapping, upright aspect).

private func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 1e-9) -> Bool { abs(a - b) <= eps }

private func close(_ a: CGRect?, _ b: CGRect, _ eps: CGFloat = 1e-9) -> Bool {
    guard let a else { return false }
    return close(a.minX, b.minX, eps) && close(a.minY, b.minY, eps) && close(a.width, b.width, eps) && close(a.height, b.height, eps)
}

@Suite("Overlay geometry: videoRect")
struct OverlayVideoRectTests {
    @Test func landscapeVideoInPortraitViewIsFullWidthCentredWithBarsAboveAndBelow() {
        let r = OverlayGeometry.videoRect(contentAspect: 16.0 / 9.0, in: CGSize(width: 390, height: 844))
        let h: CGFloat = 390 * 9 / 16  // 219.375
        #expect(close(r, CGRect(x: 0, y: (844 - h) / 2, width: 390, height: h)), "got \(String(describing: r))")
    }

    @Test func portraitVideoInLandscapeViewIsFullHeightCentredWithSideBars() {
        let r = OverlayGeometry.videoRect(contentAspect: 9.0 / 16.0, in: CGSize(width: 844, height: 390))
        let w: CGFloat = 390 * 9 / 16
        #expect(close(r, CGRect(x: (844 - w) / 2, y: 0, width: w, height: 390)), "got \(String(describing: r))")
    }

    @Test func portraitVideoInANarrowerPortraitViewIsFullWidthWithBarsAboveAndBelow() {
        // 9:16 (0.5625) is wider than 390x844 (0.462): full width, bars above and below.
        let r = OverlayGeometry.videoRect(contentAspect: 9.0 / 16.0, in: CGSize(width: 390, height: 844))
        let h: CGFloat = 390 * 16 / 9
        #expect(close(r, CGRect(x: 0, y: (844 - h) / 2, width: 390, height: h), 1e-6), "got \(String(describing: r))")
    }

    @Test func exactFitFillsTheView() {
        #expect(close(OverlayGeometry.videoRect(contentAspect: 2, in: CGSize(width: 400, height: 200)), CGRect(x: 0, y: 0, width: 400, height: 200)))
        #expect(close(OverlayGeometry.videoRect(contentAspect: 1, in: CGSize(width: 300, height: 300)), CGRect(x: 0, y: 0, width: 300, height: 300)))
    }

    @Test func resultPreservesTheContentAspectAndStaysInsideTheView() {
        for aspect in [0.3, 9.0 / 16.0, 1, 4.0 / 3.0, 16.0 / 9.0, 3] {
            for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390), CGSize(width: 1, height: 1000)] {
                guard let r = OverlayGeometry.videoRect(contentAspect: aspect, in: size) else {
                    Issue.record("nil for aspect \(aspect) in \(size)"); continue
                }
                #expect(abs(Double(r.width / r.height) - aspect) < 1e-9 * max(aspect, 1))
                #expect(r.minX >= -1e-9 && r.minY >= -1e-9 && r.maxX <= size.width + 1e-9 && r.maxY <= size.height + 1e-9)
                #expect(close(r.width, size.width, 1e-9) || close(r.height, size.height, 1e-9), "one axis must fill")
                #expect(close(r.midX, size.width / 2, 1e-9) && close(r.midY, size.height / 2, 1e-9), "centred")
            }
        }
    }

    @Test(arguments: [0, -1, Double.nan, Double.infinity, -Double.infinity])
    func invalidAspectIsNil(aspect: Double) {
        #expect(OverlayGeometry.videoRect(contentAspect: aspect, in: CGSize(width: 390, height: 844)) == nil)
    }

    @Test(arguments: [
        CGSize(width: 0, height: 844), CGSize(width: 390, height: 0), CGSize(width: -390, height: 844),
        CGSize(width: 390, height: -1), CGSize(width: CGFloat.nan, height: 844), CGSize(width: 390, height: CGFloat.infinity),
        CGSize.zero,
    ])
    func invalidBoundsIsNil(size: CGSize) {
        #expect(OverlayGeometry.videoRect(contentAspect: 16.0 / 9.0, in: size) == nil)
    }
}

@Suite("Overlay geometry: viewPoint")
struct OverlayViewPointTests {
    static let rect = CGRect(x: 0, y: 312.3125, width: 390, height: 219.375)  // 16:9 in 390x844

    @Test func cornersAndCentreMapIntoTopLeftYDownViewSpace() throws {
        let r = Self.rect
        let bl = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0, y: 0), in: r))
        let tr = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 1, y: 1), in: r))
        let tl = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0, y: 1), in: r))
        let br = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 1, y: 0), in: r))
        let c = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0.5, y: 0.5), in: r))
        #expect(close(bl.x, r.minX) && close(bl.y, r.maxY), "(0,0) -> bottom-left, got \(bl)")
        #expect(close(tr.x, r.maxX) && close(tr.y, r.minY), "(1,1) -> top-right, got \(tr)")
        #expect(close(tl.x, r.minX) && close(tl.y, r.minY), "(0,1) -> top-left, got \(tl)")
        #expect(close(br.x, r.maxX) && close(br.y, r.maxY), "(1,0) -> bottom-right, got \(br)")
        #expect(close(c.x, r.midX) && close(c.y, r.midY), "(0.5,0.5) -> centre, got \(c)")
    }

    @Test func higherNormalizedYIsHigherOnScreen() throws {
        let low = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0.5, y: 0.2), in: Self.rect))
        let high = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0.5, y: 0.8), in: Self.rect))
        #expect(high.y < low.y, "y up in the image is y down on screen")
        #expect(close(low.y, Self.rect.minY + 0.8 * Self.rect.height))
        #expect(close(high.y, Self.rect.minY + 0.2 * Self.rect.height))
    }

    @Test func mappingIsAffineInsideAnOffsetRect() throws {
        let r = CGRect(x: 227.1875, y: 0, width: 219.375, height: 390)  // 9:16 in 844x390 (side bars)
        for (x, y) in [(0.25, 0.75), (0.1, 0.9), (0.999, 0.001)] {
            let p = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: x, y: y), in: r))
            #expect(close(p.x, r.minX + CGFloat(x) * r.width, 1e-9))
            #expect(close(p.y, r.minY + CGFloat(1 - y) * r.height, 1e-9))
        }
    }

    @Test(arguments: [(-0.001, 0.5), (1.001, 0.5), (0.5, -0.001), (0.5, 1.001), (-5, -5), (Double.nan, 0.5),
                      (0.5, Double.nan), (Double.infinity, 0.5), (0.5, -Double.infinity)])
    func pointsOutsideTheUnitSquareAreOmitted(x: Double, y: Double) {
        #expect(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: x, y: y), in: Self.rect) == nil, "(\(x), \(y))")
    }

    @Test func unitSquareEdgesAreIncluded() {
        for (x, y) in [(0.0, 0.5), (1.0, 0.5), (0.5, 0.0), (0.5, 1.0)] {
            #expect(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: x, y: y), in: Self.rect) != nil, "(\(x), \(y))")
        }
    }

    @Test func emptyOrNonFiniteRectGivesNil() {
        let p = NormalizedPoint(x: 0.5, y: 0.5)
        #expect(OverlayGeometry.viewPoint(normalized: p, in: .zero) == nil)
        #expect(OverlayGeometry.viewPoint(normalized: p, in: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil)
        #expect(OverlayGeometry.viewPoint(normalized: p, in: CGRect(x: 0, y: 0, width: CGFloat.nan, height: 10)) == nil)
    }

    @Test func viewYMatchesViewPointAndOmitsOutOfRange() throws {
        for y in [0.0, 0.3, 0.5, 1.0] {
            let line = try #require(OverlayGeometry.viewY(normalizedY: y, in: Self.rect))
            let point = try #require(OverlayGeometry.viewPoint(normalized: NormalizedPoint(x: 0.5, y: y), in: Self.rect))
            #expect(close(line, point.y), "y \(y)")
        }
        for y in [-0.01, 1.01, Double.nan, Double.infinity] {
            #expect(OverlayGeometry.viewY(normalizedY: y, in: Self.rect) == nil, "y \(y)")
        }
    }
}

@Suite("Overlay geometry: uprightAspect")
struct OverlayUprightAspectTests {
    static let landscape = CGSize(width: 1920, height: 1080)

    /// The transforms an iPhone writes (translation included, as in real files).
    static func rotation(_ degrees: Int, size: CGSize) -> CGAffineTransform {
        switch degrees {
        case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)
        case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
        default: .identity
        }
    }

    @Test(arguments: [0, 90, 180, 270])
    func rotations(degrees: Int) throws {
        let a = try #require(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: Self.rotation(degrees, size: Self.landscape)))
        let want = degrees % 180 == 0 ? 1920.0 / 1080 : 1080.0 / 1920
        #expect(abs(a - want) < 1e-9, "\(degrees) degrees: \(a) != \(want)")
    }

    @Test func pureRotationWithoutTranslationGivesTheSameAspect() throws {
        let a = try #require(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: CGAffineTransform(rotationAngle: .pi / 2)))
        #expect(abs(a - 1080.0 / 1920) < 1e-9)
    }

    @Test func mirroredTransformsKeepTheAspect() throws {
        let h = try #require(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: CGAffineTransform(scaleX: -1, y: 1)))
        let v = try #require(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: CGAffineTransform(scaleX: 1, y: -1)))
        let mirroredRotated = CGAffineTransform(scaleX: -1, y: 1).concatenating(Self.rotation(90, size: Self.landscape))
        let mr = try #require(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: mirroredRotated))
        #expect(abs(h - 1920.0 / 1080) < 1e-9)
        #expect(abs(v - 1920.0 / 1080) < 1e-9)
        #expect(abs(mr - 1080.0 / 1920) < 1e-9)
    }

    @Test func oddSizeAndPortraitNaturalSize() throws {
        let odd = CGSize(width: 641, height: 359)
        let a = try #require(OverlayGeometry.uprightAspect(naturalSize: odd, transform: Self.rotation(270, size: odd)))
        #expect(abs(a - 359.0 / 641) < 1e-9)
        let portrait = CGSize(width: 1080, height: 1920)
        let b = try #require(OverlayGeometry.uprightAspect(naturalSize: portrait, transform: .identity))
        #expect(abs(b - 1080.0 / 1920) < 1e-9)
    }

    @Test(arguments: [CGSize.zero, CGSize(width: 0, height: 1080), CGSize(width: 1920, height: -1),
                      CGSize(width: CGFloat.nan, height: 1080), CGSize(width: 1920, height: CGFloat.infinity)])
    func invalidNaturalSizeIsNil(size: CGSize) {
        #expect(OverlayGeometry.uprightAspect(naturalSize: size, transform: .identity) == nil)
    }

    @Test func degenerateTransformIsNil() {
        #expect(OverlayGeometry.uprightAspect(naturalSize: Self.landscape, transform: CGAffineTransform(scaleX: 0, y: 1)) == nil)
    }
}
