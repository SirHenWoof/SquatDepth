import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Writes small H.264 .mov clips whose frames are identifiable by colour (for `FrameImageProviding` tests).
///
/// - `.solid` frames: frame `i` is filled with `colors[i]`.
/// - `.quadrants` frames: every frame shows, as DISPLAYED (after the preferredTransform), top-left RED,
///   top-right GREEN, bottom-left BLUE, bottom-right WHITE (same scheme as SquatPipeline's TestVideoWriter).
/// `rotationDegrees` (0/90/180/270, clockwise) is carried in the track's preferredTransform; `width`/`height`
/// are the STORED (pre-rotation) size. Frame `i` has PTS `startTime + i / fps`; the session starts at zero.
enum ColorClipWriter {
    struct Failure: Error { var message: String }

    /// An RGB colour, 0...255 per channel.
    struct RGB: Equatable, Sendable, CustomStringConvertible {
        var r: Int, g: Int, b: Int
        var description: String { "rgb(\(r),\(g),\(b))" }

        static let red = RGB(r: 255, g: 0, b: 0)
        static let green = RGB(r: 0, g: 255, b: 0)
        static let blue = RGB(r: 0, g: 0, b: 255)
        static let white = RGB(r: 255, g: 255, b: 255)
        static let black = RGB(r: 0, g: 0, b: 0)
        static let yellow = RGB(r: 255, g: 255, b: 0)
        static let magenta = RGB(r: 255, g: 0, b: 255)
        static let cyan = RGB(r: 0, g: 255, b: 255)

        /// Each channel within `tolerance` (lossy codec, colour conversion).
        func isClose(to other: RGB, tolerance: Int = 70) -> Bool {
            abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
        }

        var bgraWord: UInt32 { 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }
    }

    static func solid(
        colors: [RGB], fps: Double = 10, width: Int = 96, height: Int = 64, rotationDegrees: Int = 0,
        startTime: Double = 0
    ) async throws -> URL {
        try await write(
            frameCount: colors.count, fps: fps, width: width, height: height, rotationDegrees: rotationDegrees,
            startTime: startTime
        ) { i in Array(repeating: colors[i], count: 4) }
    }

    static func quadrants(
        frameCount: Int = 3, fps: Double = 10, width: Int = 96, height: Int = 64, rotationDegrees: Int = 0
    ) async throws -> URL {
        let quads = storedQuadrantColors(width: width, height: height, rotationDegrees: rotationDegrees)
        return try await write(
            frameCount: frameCount, fps: fps, width: width, height: height, rotationDegrees: rotationDegrees,
            startTime: 0
        ) { _ in quads }
    }

    static func missingURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).mov")
    }

    /// A file with a movie extension whose bytes are not a movie.
    static func corrupt() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("corrupt-\(UUID().uuidString).mov")
        var bytes = [UInt8](repeating: 0, count: 4096)
        var x: UInt32 = 0x1234_5678
        for i in bytes.indices {
            x = x &* 1_664_525 &+ 1_013_904_223
            bytes[i] = UInt8(truncatingIfNeeded: x >> 24)
        }
        try Data(bytes).write(to: url)
        return url
    }

    // MARK: Reading

    /// The colour of pixel (x, y) (y down) of `image`, rendered into an sRGB RGBA8 context.
    static func color(of image: CGImage, x: Int, y: Int) -> RGB? {
        let w = image.width, h = image.height
        guard x >= 0, y >= 0, x < w, y < h,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        // CGContext memory is top row first.
        let p = data.advanced(by: y * ctx.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        return RGB(r: Int(p[0]), g: Int(p[1]), b: Int(p[2]))
    }

    static func centerColor(of image: CGImage) -> RGB? {
        color(of: image, x: image.width / 2, y: image.height / 2)
    }

    /// Display quadrant centres in order top-left, top-right, bottom-left, bottom-right.
    static func quadrantColors(of image: CGImage) -> [RGB?] {
        let w = image.width, h = image.height
        return [
            color(of: image, x: w / 4, y: h / 4), color(of: image, x: w * 3 / 4, y: h / 4),
            color(of: image, x: w / 4, y: h * 3 / 4), color(of: image, x: w * 3 / 4, y: h * 3 / 4),
        ]
    }

    static let expectedDisplayQuadrants: [RGB] = [.red, .green, .blue, .white]

    // MARK: Core

    static func transform(width: Int, height: Int, rotationDegrees: Int) -> CGAffineTransform {
        let w = CGFloat(width), h = CGFloat(height)
        switch ((rotationDegrees % 360) + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }

    static func storedQuadrantColors(width: Int, height: Int, rotationDegrees: Int) -> [RGB] {
        let t = transform(width: width, height: height, rotationDegrees: rotationDegrees)
        let (dw, dh) = rotationDegrees % 180 == 0 ? (width, height) : (height, width)
        let centers = [
            CGPoint(x: Double(width) / 4, y: Double(height) / 4),
            CGPoint(x: Double(width) * 3 / 4, y: Double(height) / 4),
            CGPoint(x: Double(width) / 4, y: Double(height) * 3 / 4),
            CGPoint(x: Double(width) * 3 / 4, y: Double(height) * 3 / 4),
        ]
        return centers.map { c in
            let p = c.applying(t)
            switch (p.x > CGFloat(dw) / 2, p.y > CGFloat(dh) / 2) {
            case (false, false): return .red
            case (true, false): return .green
            case (false, true): return .blue
            case (true, true): return .white
            }
        }
    }

    /// `quadrantsFor(i)` returns the STORED quadrant colours of frame `i` (TL, TR, BL, BR).
    private static func write(
        frameCount: Int, fps: Double, width: Int, height: Int, rotationDegrees: Int, startTime: Double,
        quadrantsFor: (Int) -> [RGB]
    ) async throws -> URL {
        precondition(frameCount > 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("color-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        input.transform = transform(width: width, height: height, rotationDegrees: rotationDegrees)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        guard writer.canAdd(input) else { throw Failure(message: "cannot add input") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure(message: "startWriting: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw Failure(message: "writer failed: \(String(describing: writer.error))") }
                try await Task.sleep(for: .milliseconds(1))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            guard let buffer = pb else { throw Failure(message: "buffer") }
            fill(buffer, quadrants: quadrantsFor(i).map(\.bgraWord))
            let pts = CMTime(seconds: startTime + Double(i) / fps, preferredTimescale: 60_000)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw Failure(message: "append: \(String(describing: writer.error))")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure(message: "finish: \(String(describing: writer.error))") }
        return url
    }

    private static func fill(_ buffer: CVPixelBuffer, quadrants q: [UInt32]) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            var (l, r) = y < h / 2 ? (q[0], q[1]) : (q[2], q[3])
            memset_pattern4(row, &l, (w / 2) * 4)
            memset_pattern4(row.advanced(by: (w / 2) * 4), &r, (w - w / 2) * 4)
        }
    }
}
