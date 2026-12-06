import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Applies a stored->display transform (AVFoundation `preferredTransform` convention: top-left origin, y down)
/// and downscales so the longest side is <= `maxLongestSide`, in one Core Image render into pooled 32BGRA
/// buffers. Never upscales. Single-owner (plain struct with mutating lazy setup). Internal: used by
/// `VideoProcessor` (offline, 1280) and `LiveFramingPipeline` (live, 640).
///
/// This is VideoProcessor's former private `FrameConverter`, moved verbatim so the offline output stays
/// byte-identical; the only addition is `allowsPassThrough`.
struct UprightDownscaler {
    let transform: CGAffineTransform
    let maxLongestSide: Int
    /// nil keeps the legacy (unmanaged) render used for SDR sources; sRGB is used for HDR sources.
    let renderColorSpace: CGColorSpace?
    /// true (offline): an identity transform with no downscale returns the SOURCE buffer itself.
    /// false (live): always renders into a pooled buffer so the caller can release the capture buffer.
    let allowsPassThrough: Bool
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var matrix = CGAffineTransform.identity
    private var passThrough = false
    /// Output size, fixed by the first buffer converted.
    private(set) var outputSize: (width: Int, height: Int)?

    init(transform: CGAffineTransform, maxLongestSide: Int, renderColorSpace: CGColorSpace? = nil,
         allowsPassThrough: Bool = true) {
        self.transform = transform
        self.maxLongestSide = maxLongestSide
        self.renderColorSpace = renderColorSpace
        self.allowsPassThrough = allowsPassThrough
    }

    /// Sizes are derived from the first real buffer, so aspect ratio always matches delivered frames.
    private mutating func prepare(width: Int, height: Int) throws {
        // Display size = bounds of the stored frame after the preferredTransform (top-left coordinates).
        let rect = CGRect(x: 0, y: 0, width: width, height: height).applying(transform)
        let dispW = rect.width, dispH = rect.height
        guard dispW >= 1, dispH >= 1 else { throw VideoProcessorError.unreadable }
        let longest = max(dispW, dispH)
        let scale = min(1.0, Double(maxLongestSide) / longest)  // never upscale
        let outW = max(1, Int((dispW * scale).rounded()))
        let outH = max(1, Int((dispH * scale).rounded()))
        outputSize = (outW, outH)
        passThrough = allowsPassThrough && transform.isIdentity && outW == width && outH == height
        guard !passThrough else { return }

        // Core Image is bottom-left/y-up while preferredTransform is top-left/y-down: flip into
        // top-left space, apply the transform, move the result to the origin, flip back, then scale.
        // (For identity + no downscale this collapses to the identity matrix: a plain copy/format conversion.)
        func flip(_ h: CGFloat) -> CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h) }
        matrix = flip(CGFloat(height))
            .concatenating(transform)
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(flip(dispH))
            .concatenating(CGAffineTransform(scaleX: CGFloat(outW) / dispW, y: CGFloat(outH) / dispH))

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: outW,
            kCVPixelBufferHeightKey: outH,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ]
        var newPool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &newPool) == kCVReturnSuccess else {
            throw VideoProcessorError.unreadable
        }
        pool = newPool
    }

    /// Throws `VideoProcessorError.unreadable` when the buffer cannot be converted.
    mutating func convert(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        if outputSize == nil {
            try prepare(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        }
        if passThrough { return source }
        guard let pool, let size = outputSize else { throw VideoProcessorError.unreadable }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else {
            throw VideoProcessorError.unreadable
        }
        // Own autoreleasepool: Core Image's autoreleased objects would otherwise keep `source` (a camera
        // buffer from a tiny pool) alive until the caller's pool drains, which may be never on a task thread.
        autoreleasepool {
            // clampedToExtent: bilinear sampling at the border must not blend with transparent pixels.
            let image = CIImage(cvPixelBuffer: source).clampedToExtent().transformed(by: matrix)
            context.render(image, to: out, bounds: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                           colorSpace: renderColorSpace)
        }
        return out
    }
}
