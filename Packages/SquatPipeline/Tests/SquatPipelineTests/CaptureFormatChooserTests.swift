import CoreVideo
import Foundation
import Testing
@testable import SquatPipeline

// C11: CaptureFormatChooser (pure mirror of AVCaptureDevice.Format selection).
//
// Pinned (see the header of Sources/SquatPipeline/Capture/CaptureFormatChooser.swift):
// - Eligible: 8-bit 420v/420f, not HDR, a frame-rate range containing 30 fps (+-0.001), 16:9 (+-0.01 on long/short),
//   1280 <= long side <= 1920. Either orientation.
// - Never 10-bit x420, never BGRA, never HDR. Nothing eligible -> nil.
// - Closest to 1920x1080 by pixel count first; then 420v over 420f; then smaller pixel count; then binned; then the
//   lower `index`. The multicam flag never matters.

private let v = FormatCandidate.pixelFormat420v
private let f = FormatCandidate.pixelFormat420f
private let x420 = FormatCandidate.pixelFormatX420
private let bgra: UInt32 = 0x4247_5241  // 'BGRA'

private func range(_ lo: Double, _ hi: Double) -> FrameRateRange {
    FrameRateRange(minFrameRate: lo, maxFrameRate: hi)
}

private func fmt(_ index: Int, _ width: Int, _ height: Int, _ pixelFormat: UInt32 = FormatCandidate.pixelFormat420v,
                 rates: [FrameRateRange] = [FrameRateRange(minFrameRate: 1, maxFrameRate: 30)],
                 hdr: Bool = false, binned: Bool = false, multicam: Bool = false) -> FormatCandidate {
    FormatCandidate(index: index, width: width, height: height, pixelFormat: pixelFormat, frameRateRanges: rates,
                    isHDR: hdr, isBinned: binned, isMultiCamSupported: multicam)
}

@Suite("CaptureFormatChooser")
struct CaptureFormatChooserTests {

    @Test("fourCC constants match CoreVideo")
    func fourCCs() {
        #expect(FormatCandidate.pixelFormat420v == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(FormatCandidate.pixelFormat420f == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        #expect(FormatCandidate.pixelFormatX420 == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        #expect(bgra == kCVPixelFormatType_32BGRA)
        #expect(CaptureFormatChooser.targetFrameRate == 30)
        #expect(CaptureFormatChooser.preferredLongSide == 1920)
        #expect(CaptureFormatChooser.preferredShortSide == 1080)
        #expect(CaptureFormatChooser.minimumLongSide == 1280)
    }

    @Test("no candidates -> nil")
    func empty() {
        #expect(CaptureFormatChooser.choose(from: []) == nil)
    }

    @Test("a lone 1920x1080 420v format at 1-30 fps is chosen")
    func lone1080p() {
        let only = fmt(0, 1920, 1080)
        #expect(CaptureFormatChooser.choose(from: [only]) == only)
    }

    @Test("a realistic iPhone format list yields 1920x1080 420v")
    func realisticList() {
        let formats = [
            fmt(0, 640, 480, v), fmt(1, 640, 480, f),
            fmt(2, 1280, 720, v), fmt(3, 1280, 720, f),
            fmt(4, 1920, 1080, f, rates: [range(1, 60)]), fmt(5, 1920, 1080, v, rates: [range(1, 60)]),
            fmt(6, 1920, 1440, v), fmt(7, 1920, 1440, f),
            fmt(8, 3840, 2160, v), fmt(9, 3840, 2160, f),
            fmt(10, 1920, 1080, x420, hdr: true), fmt(11, 3840, 2160, x420, hdr: true),
            fmt(12, 4032, 3024, v),
        ]
        #expect(CaptureFormatChooser.choose(from: formats)?.index == 5)
    }

    // MARK: Exclusions

    @Test("10-bit x420 is never chosen, even as the only 1080p format")
    func tenBitNever() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, x420)]) == nil)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, x420), fmt(1, 1280, 720, v)])?.index == 1)
    }

    @Test("HDR formats are never chosen, even 8-bit 420v ones")
    func hdrNever() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, v, hdr: true)]) == nil)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, v, hdr: true), fmt(1, 1280, 720, f)])?.index == 1)
    }

    @Test("BGRA and other pixel formats are not eligible")
    func otherPixelFormats() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, bgra)]) == nil)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, 0)]) == nil)
    }

    @Test("a format whose ranges miss 30 fps is not eligible",
          arguments: [[range(60, 60)], [range(1, 24)], [range(31, 60)], [range(1, 29.99)], [FrameRateRange]()])
    func missing30fps(rates: [FrameRateRange]) {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, v, rates: rates)]) == nil)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, v, rates: rates), fmt(1, 1280, 720, v)])?.index == 1)
    }

    @Test("30 fps inside any range (including exact ends and float noise within 0.001) is supported",
          arguments: [[range(30, 30)], [range(1, 30)], [range(30, 60)], [range(60, 60), range(1, 30)],
                      [range(1, 29.9995)], [range(30.0005, 60)]])
    func supports30fps(rates: [FrameRateRange]) {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, v, rates: rates)])?.index == 0)
    }

    @Test("long side outside 1280...1920 is not eligible",
          arguments: [(3840, 2160), (2560, 1440), (1024, 576), (960, 540), (640, 360)])
    func sizeBounds(width: Int, height: Int) {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, width, height)]) == nil)
    }

    @Test("non-16:9 formats are not eligible", arguments: [(1920, 1440), (1440, 1080), (1280, 960), (1920, 1200), (1280, 1280)])
    func notSixteenByNine(width: Int, height: Int) {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, width, height)]) == nil)
    }

    @Test("16:9 within 0.01 at the bounds is eligible", arguments: [(1280, 720), (1366, 768), (1600, 900), (1920, 1080)])
    func sixteenByNineBounds(width: Int, height: Int) {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, width, height)])?.index == 0)
    }

    @Test("portrait-oriented dimensions are accepted like landscape ones")
    func portraitDimensions() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1080, 1920)])?.index == 0)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 720, 1280), fmt(1, 1080, 1920)])?.index == 1)
    }

    // MARK: Preference order

    @Test("without 1080p, the closest 16:9 format wins")
    func fallbackClosest() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1280, 720), fmt(1, 1600, 900)])?.index == 1)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1600, 900), fmt(1, 1280, 720)])?.index == 0)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 3840, 2160), fmt(1, 1280, 720)])?.index == 1)
    }

    @Test("1920x1080 beats a closer-ratio or smaller format regardless of order")
    func exact1080pFirst() {
        let list = [fmt(0, 1280, 720), fmt(1, 1366, 768), fmt(2, 1920, 1080, f), fmt(3, 1600, 900)]
        #expect(CaptureFormatChooser.choose(from: list)?.index == 2)
        #expect(CaptureFormatChooser.choose(from: list.reversed())?.index == 2)
    }

    @Test("closeness comes before the pixel format: 1080p 420f beats 720p 420v")
    func closenessBeforePixelFormat() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1280, 720, v), fmt(1, 1920, 1080, f)])?.index == 1)
    }

    @Test("same size: 420v (video range) beats 420f, whatever the order")
    func videoRangeBeatsFullRange() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, f), fmt(1, 1920, 1080, v)])?.index == 1)
        #expect(CaptureFormatChooser.choose(from: [fmt(1, 1920, 1080, v), fmt(0, 1920, 1080, f)])?.index == 1)
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1280, 720, f), fmt(1, 1280, 720, v)])?.index == 1)
    }

    @Test("same distance from 1080p: the smaller pixel count wins")
    func smallerOnDistanceTie() {
        // 1920x1081 and 1920x1079 are both within the 16:9 tolerance and both 1920 pixels from 1920x1080.
        let above = fmt(0, 1920, 1081), below = fmt(1, 1920, 1079)
        #expect(CaptureFormatChooser.choose(from: [above, below])?.index == 1)
        #expect(CaptureFormatChooser.choose(from: [below, above])?.index == 1)
        // Same size in the other orientation is a full tie -> lower index.
        #expect(CaptureFormatChooser.choose(from: [fmt(4, 900, 1600), fmt(2, 1600, 900)])?.index == 2)
    }

    @Test("identical size and pixel format: binned beats non-binned, whatever the order")
    func binnedPreferred() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080), fmt(1, 1920, 1080, binned: true)])?.index == 1)
        #expect(CaptureFormatChooser.choose(from: [fmt(1, 1920, 1080, binned: true), fmt(0, 1920, 1080)])?.index == 1)
    }

    @Test("pixel format beats binning: non-binned 420v over binned 420f")
    func pixelFormatBeforeBinning() {
        #expect(CaptureFormatChooser.choose(from: [fmt(0, 1920, 1080, f, binned: true), fmt(1, 1920, 1080, v)])?.index == 1)
    }

    @Test("full ties go to the lower index, not the list position")
    func lowerIndexOnFullTie() {
        #expect(CaptureFormatChooser.choose(from: [fmt(7, 1920, 1080), fmt(3, 1920, 1080)])?.index == 3)
        #expect(CaptureFormatChooser.choose(from: [fmt(3, 1920, 1080), fmt(7, 1920, 1080)])?.index == 3)
    }

    @Test("the multicam flag never changes the choice")
    func multicamIgnored() {
        #expect(CaptureFormatChooser.choose(from: [fmt(2, 1920, 1080, multicam: true), fmt(5, 1920, 1080)])?.index == 2)
        #expect(CaptureFormatChooser.choose(from: [fmt(2, 1920, 1080), fmt(5, 1920, 1080, multicam: true)])?.index == 2)
    }

    @Test("the choice is always one of the candidates and never 10-bit/HDR (exhaustive mix)")
    func neverIneligible() {
        var all: [FormatCandidate] = []
        var i = 0
        for (w, h) in [(1920, 1080), (1280, 720), (3840, 2160), (1920, 1440)] {
            for pf in [v, f, x420, bgra] {
                for hdr in [false, true] {
                    all.append(fmt(i, w, h, pf, hdr: hdr)); i += 1
                }
            }
        }
        let chosen = CaptureFormatChooser.choose(from: all)
        #expect(chosen != nil)
        if let chosen {
            #expect(all.contains(chosen))
            #expect(chosen.pixelFormat == v)
            #expect(!chosen.isHDR)
            #expect(chosen.width == 1920 && chosen.height == 1080)
        }
        let onlyBad = all.filter { $0.pixelFormat == x420 || $0.isHDR || $0.pixelFormat == bgra }
        #expect(CaptureFormatChooser.choose(from: onlyBad) == nil)
    }
}
