import AVFoundation
import CoreVideo
import Foundation

/// Generates small test videos on the fly with AVAssetWriter (no binary fixtures in the repo).
///
/// Every frame shows four colored quadrants that identify orientation as DISPLAYED (after the
/// preferredTransform is applied): top-left RED, top-right GREEN, bottom-left BLUE, bottom-right WHITE.
/// The stored (pre-rotation) pixels are laid out so that applying `rotationDegrees` yields exactly that
/// display. Frames are H.264 in a .mov.
enum TestVideoWriter {
    enum WriterError: Error { case failed(String) }

    // BGRA little-endian words.
    static let red: UInt32 = 0xFF_FF_00_00
    static let green: UInt32 = 0xFF_00_FF_00
    static let blue: UInt32 = 0xFF_00_00_FF
    static let white: UInt32 = 0xFF_FF_FF_FF

    struct Spec {
        /// Stored (pre-rotation) size.
        var width = 640
        var height = 360
        /// Presentation timestamps in seconds, in order. The first need not be 0.
        var timestamps: [Double]
        /// Clockwise display rotation carried in the track transform: 0, 90, 180, 270.
        var rotationDegrees = 0
    }

    // MARK: Public generators

    /// Constant frame rate: `frameCount` frames at i / fps.
    static func constantFPS(
        fps: Double, frameCount: Int, width: Int = 640, height: Int = 360, rotationDegrees: Int = 0,
        startTime: Double = 0
    ) async throws -> URL {
        let ts = (0..<frameCount).map { startTime + Double($0) / fps }
        return try await write(Spec(width: width, height: height, timestamps: ts, rotationDegrees: rotationDegrees))
    }

    /// 90-degree portrait the way an iPhone records it: stored landscape, transform rotates to portrait.
    static func portrait(frameCount: Int = 10, fps: Double = 30, width: Int = 640, height: Int = 360) async throws -> URL {
        try await constantFPS(fps: fps, frameCount: frameCount, width: width, height: height, rotationDegrees: 90)
    }

    /// Irregular PTS. Pass the exact timestamps.
    static func variableFPS(timestamps: [Double], width: Int = 320, height: Int = 180) async throws -> URL {
        try await write(Spec(width: width, height: height, timestamps: timestamps))
    }

    /// A long, tiny clip for streaming/memory tests. 320x180 by default.
    static func longLowRes(durationSeconds: Double, fps: Double = 30, width: Int = 320, height: Int = 180) async throws -> URL {
        let n = Int(durationSeconds * fps)
        return try await constantFPS(fps: fps, frameCount: n, width: width, height: height)
    }

    /// 3840x2160 (landscape unless rotated).
    static func ultraHD(frameCount: Int = 6, fps: Double = 30, rotationDegrees: Int = 0) async throws -> URL {
        try await constantFPS(fps: fps, frameCount: frameCount, width: 3840, height: 2160, rotationDegrees: rotationDegrees)
    }

    /// A valid .m4a with an audio track and NO video track.
    static func audioOnly(seconds: Double = 1) async throws -> URL {
        let url = temporaryURL(ext: "m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw WriterError.failed("audio buffer")
        }
        buffer.frameLength = frames  // zeros = silence
        try file.write(from: buffer)
        return url
    }

    /// A file with a movie extension whose bytes are not a movie.
    static func corrupt() throws -> URL {
        let url = temporaryURL(ext: "mov")
        var bytes = [UInt8](repeating: 0, count: 4096)
        var x: UInt32 = 0x1234_5678
        for i in bytes.indices {
            x = x &* 1_664_525 &+ 1_013_904_223
            bytes[i] = UInt8(truncatingIfNeeded: x >> 24)
        }
        try Data(bytes).write(to: url)
        return url
    }

    /// A path that does not exist.
    static func missingURL() -> URL { temporaryURL(ext: "mov") }

    static func temporaryURL(ext: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("squat-test-\(UUID().uuidString).\(ext)")
    }

    // MARK: Core writer

    /// Display size after applying `rotationDegrees`.
    static func displaySize(width: Int, height: Int, rotationDegrees: Int) -> (width: Int, height: Int) {
        rotationDegrees % 180 == 0 ? (width, height) : (height, width)
    }

    /// Maps stored (x right, y down) -> display (x right, y down) as AVFoundation's preferredTransform does.
    static func transform(width: Int, height: Int, rotationDegrees: Int) -> CGAffineTransform {
        let w = CGFloat(width), h = CGFloat(height)
        switch ((rotationDegrees % 360) + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }

    /// Colors of the four STORED quadrants (in order: top-left, top-right, bottom-left, bottom-right,
    /// stored coordinates, y down) such that the displayed image has the documented quadrant colors.
    static func storedQuadrantColors(width: Int, height: Int, rotationDegrees: Int) -> [UInt32] {
        let t = transform(width: width, height: height, rotationDegrees: rotationDegrees)
        let d = displaySize(width: width, height: height, rotationDegrees: rotationDegrees)
        // Stored quadrant centers.
        let centers = [
            CGPoint(x: Double(width) / 4, y: Double(height) / 4),
            CGPoint(x: Double(width) * 3 / 4, y: Double(height) / 4),
            CGPoint(x: Double(width) / 4, y: Double(height) * 3 / 4),
            CGPoint(x: Double(width) * 3 / 4, y: Double(height) * 3 / 4),
        ]
        return centers.map { c in
            let p = c.applying(t)
            let right = p.x > CGFloat(d.width) / 2
            let bottom = p.y > CGFloat(d.height) / 2
            switch (right, bottom) {
            case (false, false): return red
            case (true, false): return green
            case (false, true): return blue
            case (true, true): return white
            }
        }
    }

    static func write(_ spec: Spec) async throws -> URL {
        precondition(!spec.timestamps.isEmpty)
        let url = temporaryURL(ext: "mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: spec.width,
            AVVideoHeightKey: spec.height,
        ])
        input.expectsMediaDataInRealTime = false
        input.transform = transform(width: spec.width, height: spec.height, rotationDegrees: spec.rotationDegrees)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: spec.width,
                kCVPixelBufferHeightKey as String: spec.height,
            ])
        guard writer.canAdd(input) else { throw WriterError.failed("cannot add input") }
        writer.add(input)
        guard writer.startWriting() else { throw WriterError.failed("startWriting: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)

        let quads = storedQuadrantColors(width: spec.width, height: spec.height, rotationDegrees: spec.rotationDegrees)
        for ts in spec.timestamps {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw WriterError.failed("writer failed: \(String(describing: writer.error))") }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let pool = adaptor.pixelBufferPool else { throw WriterError.failed("no pixel buffer pool") }
            // The pool can be momentarily exhausted (e.g. under parallel video-writing tests) while the
            // encoder drains earlier buffers; that is transient, so retry before giving up.
            var pb: CVPixelBuffer?
            var status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            var attempts = 1
            while status != kCVReturnSuccess, attempts < 50 {
                if writer.status == .failed { throw WriterError.failed("writer failed: \(String(describing: writer.error))") }
                try await Task.sleep(for: .milliseconds(1))
                pb = nil
                status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                attempts += 1
            }
            guard status == kCVReturnSuccess, let buffer = pb else {
                throw WriterError.failed("pixel buffer allocation")
            }
            fill(buffer, quadrants: quads)
            let pts = CMTime(seconds: ts, preferredTimescale: 60_000)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw WriterError.failed("append failed: \(String(describing: writer.error))")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw WriterError.failed("finish: \(String(describing: writer.error))") }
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
            let (l, r) = y < h / 2 ? (q[0], q[1]) : (q[2], q[3])
            var lc = l, rc = r
            memset_pattern4(row, &lc, (w / 2) * 4)
            memset_pattern4(row.advanced(by: (w / 2) * 4), &rc, (w - w / 2) * 4)
        }
    }

    // MARK: Reading helpers (used by tests)

    /// Reads BGRA pixel (x, y) from a 32BGRA buffer as a little-endian word.
    static func pixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> UInt32 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        return base.advanced(by: y * stride + x * 4).loadUnaligned(as: UInt32.self)
    }

    /// True when each BGR channel differs by at most `tolerance` (lossy codec).
    static func isClose(_ a: UInt32, _ b: UInt32, tolerance: Int = 70) -> Bool {
        for shift in [0, 8, 16] as [UInt32] {
            let ca = Int((a >> shift) & 0xFF), cb = Int((b >> shift) & 0xFF)
            if abs(ca - cb) > tolerance { return false }
        }
        return true
    }

    /// Samples the four DISPLAY quadrants of a delivered (upright) frame at their centers.
    /// Order: top-left, top-right, bottom-left, bottom-right.
    static func displayQuadrantPixels(_ buffer: CVPixelBuffer) -> [UInt32] {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        return [
            pixel(buffer, x: w / 4, y: h / 4),
            pixel(buffer, x: w * 3 / 4, y: h / 4),
            pixel(buffer, x: w / 4, y: h * 3 / 4),
            pixel(buffer, x: w * 3 / 4, y: h * 3 / 4),
        ]
    }

    static var expectedDisplayQuadrants: [UInt32] { [red, green, blue, white] }
}
