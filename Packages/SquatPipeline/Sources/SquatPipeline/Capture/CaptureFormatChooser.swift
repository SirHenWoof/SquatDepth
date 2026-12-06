import Foundation

// C11: camera format selection, pure (compiled on macOS and iOS). Pinned by CaptureFormatChooserTests.
// The iOS controller mirrors each `AVCaptureDevice.Format` into a `FormatCandidate` (index = position in
// `device.formats`) and applies the chosen one with `activeFormat` + 30 fps min/max frame durations.
//
// Rules (in order):
// 1. Eligible = 8-bit 420v or 420f, NOT HDR, a frame-rate range containing 30 fps (min - 0.001 <= 30 <= max + 0.001),
//    16:9 (|long/short - 16/9| <= 0.01) with 1280 <= long side <= 1920. 10-bit (x420), BGRA, HDR -> never.
// 2. Closest to 1920x1080 wins: smallest |long*short - 1920*1080| (so 1920x1080 itself is always first).
// 3. Ties: 420v (video range) over 420f, then the smaller pixel count, then binned over non-binned (thermal headroom
//    for 5 minutes of HEVC + Vision), then the earlier `index`. The multicam flag never matters.
// 4. Nothing eligible -> nil (the controller reports `.runtimeError`).
// Width/height may be given in either orientation (device formats are landscape; both are accepted).

/// One frame-rate range of a format (mirrors `AVFrameRateRange`).
public struct FrameRateRange: Sendable, Equatable {
    public var minFrameRate: Double
    public var maxFrameRate: Double

    public init(minFrameRate: Double, maxFrameRate: Double) {
        self.minFrameRate = minFrameRate
        self.maxFrameRate = maxFrameRate
    }
}

/// A plain mirror of `AVCaptureDevice.Format`.
public struct FormatCandidate: Sendable, Equatable {
    /// `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` ('420v').
    public static let pixelFormat420v: UInt32 = 0x3432_3076
    /// `kCVPixelFormatType_420YpCbCr8BiPlanarFullRange` ('420f').
    public static let pixelFormat420f: UInt32 = 0x3432_3066
    /// `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` ('x420'), 10-bit: never chosen.
    public static let pixelFormatX420: UInt32 = 0x7834_3230

    /// Position in `AVCaptureDevice.formats`, so the controller can map the choice back.
    public var index: Int
    public var width: Int
    public var height: Int
    /// The format's media subtype fourCC.
    public var pixelFormat: UInt32
    public var frameRateRanges: [FrameRateRange]
    /// True when the format delivers HDR video (10-bit / HLG). NOT `isVideoHDRSupported` (8-bit EDR, which the
    /// controller turns off on the device).
    public var isHDR: Bool
    public var isBinned: Bool
    public var isMultiCamSupported: Bool

    public init(index: Int, width: Int, height: Int, pixelFormat: UInt32, frameRateRanges: [FrameRateRange],
                isHDR: Bool = false, isBinned: Bool = false, isMultiCamSupported: Bool = false) {
        self.index = index
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.frameRateRanges = frameRateRanges
        self.isHDR = isHDR
        self.isBinned = isBinned
        self.isMultiCamSupported = isMultiCamSupported
    }
}

public enum CaptureFormatChooser {
    /// The capture frame rate (also `ClipWriter`'s expected source rate).
    public static let targetFrameRate: Double = 30
    public static let preferredLongSide = 1920
    public static let preferredShortSide = 1080
    public static let minimumLongSide = 1280

    /// The best eligible format, or nil.
    public static func choose(from candidates: [FormatCandidate]) -> FormatCandidate? {
        candidates.filter(isEligible).min { sortKey($0) < sortKey($1) }
    }

    static func isEligible(_ c: FormatCandidate) -> Bool {
        guard c.pixelFormat == FormatCandidate.pixelFormat420v || c.pixelFormat == FormatCandidate.pixelFormat420f,
              !c.isHDR, c.width > 0, c.height > 0 else { return false }
        let long = max(c.width, c.height), short = min(c.width, c.height)
        guard long >= minimumLongSide, long <= preferredLongSide,
              abs(Double(long) / Double(short) - 16.0 / 9.0) <= 0.01 else { return false }
        return c.frameRateRanges.contains {
            $0.minFrameRate - 0.001 <= targetFrameRate && targetFrameRate <= $0.maxFrameRate + 0.001
        }
    }

    /// Lexicographic preference (smaller is better): distance from 1080p, 420v first, fewer pixels, binned first,
    /// lower index. Tuples of up to six Comparable elements are Comparable.
    private static func sortKey(_ c: FormatCandidate) -> (Int, Int, Int, Int, Int) {
        let pixels = c.width * c.height
        return (abs(pixels - preferredLongSide * preferredShortSide),
                c.pixelFormat == FormatCandidate.pixelFormat420v ? 0 : 1,
                pixels,
                c.isBinned ? 0 : 1,
                c.index)
    }
}
