import Foundation
import Testing
@testable import SquatUI

@Suite("CompareLayout")
struct CompareLayoutTests {
    static let portrait = 9.0 / 16.0
    static let landscape = 16.0 / 9.0

    func layout(
        _ width: CGFloat, _ height: CGFloat, _ a: Double = portrait, _ b: Double = portrait,
        accessibility: Bool = false
    ) -> CompareLayout {
        CompareLayout(
            containerSize: CGSize(width: width, height: height), aspectA: a, aspectB: b,
            isAccessibilitySize: accessibility)
    }

    func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

    @Test func constants() {
        #expect(CompareLayout.spacing == 8)
        #expect(CompareLayout.minimumTarget == 44)
    }

    @Test func twoPortraitVideosGetEqualColumnsAtTheirOwnShape() {
        let l = layout(390, 844)
        #expect(close(l.columnWidth, 191))
        #expect(close(l.paneHeight, 191 * 16 / 9))
    }

    @Test(arguments: [(portrait, landscape), (landscape, portrait)])
    func portraitNextToLandscapeSharesTheTallerHeight(a: Double, b: Double) {
        let l = layout(390, 844, a, b)
        #expect(close(l.columnWidth, 191))
        #expect(close(l.paneHeight, 191 * 16 / 9))
    }

    @Test func twoLandscapeVideosAreShort() {
        #expect(close(layout(390, 844, Self.landscape, Self.landscape).paneHeight, 191 * 9 / 16))
    }

    @Test func paneHeightIsCappedAtAShareOfTheContainer() {
        #expect(close(layout(390, 400).paneHeight, 400 * 0.55))
    }

    @Test func narrowPhoneStillHasTwoColumnsWiderThanATarget() {
        let l = layout(320, 568)
        #expect(close(l.columnWidth, 156))
        #expect(close(l.paneHeight, 156 * 16 / 9))
        #expect(l.columnWidth >= CompareLayout.minimumTarget)
    }

    @Test(arguments: [0.0, -1.0, Double.nan, Double.infinity, -Double.infinity])
    func unusableAspectCountsAsPortrait(aspect: Double) {
        let expected: CGFloat = 191 * 16 / 9
        #expect(close(layout(390, 844, aspect, aspect).paneHeight, expected))
        #expect(close(layout(390, 844, aspect, Self.landscape).paneHeight, expected))
        #expect(close(layout(390, 844, Self.landscape, aspect).paneHeight, expected))
    }

    @Test(arguments: [
        (0.0, 0.0), (0.0, 844.0), (390.0, 0.0), (4.0, 844.0), (-10.0, -10.0), (Double.nan, Double.nan),
        (Double.infinity, Double.infinity),
    ])
    func degenerateSizesNeverGiveNegativeOrNonFiniteValues(width: Double, height: Double) {
        let l = layout(width, height)
        for value in [l.columnWidth, l.paneHeight] {
            #expect(value.isFinite)
            #expect(value >= 0)
        }
    }

    @Test func zeroSizeIsZeroAndANormalSizeIsNot() {
        let zero = layout(0, 0)
        #expect(zero.columnWidth == 0)
        #expect(zero.paneHeight == 0)
        #expect(layout(390, 844).columnWidth > 0)
    }

    @Test func tableStacksOnlyAtAccessibilitySizesAndVideosStaySideBySide() {
        let normal = layout(390, 844)
        let large = layout(390, 844, accessibility: true)
        #expect(!normal.stacksTable)
        #expect(large.stacksTable)
        #expect(large.columnWidth == normal.columnWidth)
        #expect(large.paneHeight == normal.paneHeight)
    }
}
