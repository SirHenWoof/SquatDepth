import CoreImage
import CoreVideo
import Foundation
import Synchronization

/// In-memory pixel buffers for the live-path tests (C4/C5): no video file involved.
enum TestPixelBuffers {
    enum BufferError: Error { case failed(String) }

    /// IOSurface-backed 32BGRA buffer whose four STORED quadrants are chosen so that, after `rotationDegrees`
    /// (TestVideoWriter's transform convention), the display shows red / green / blue / white
    /// (top-left, top-right, bottom-left, bottom-right).
    static func quadrantBGRA(width: Int, height: Int, rotationDegrees: Int = 0) throws -> CVPixelBuffer {
        let quads = TestVideoWriter.storedQuadrantColors(width: width, height: height, rotationDegrees: rotationDegrees)
        let buffer = try bgra(width: width, height: height)
        fill(buffer, quadrants: quads)
        return buffer
    }

    /// Plain IOSurface-backed 32BGRA buffer filled with one colour (default black).
    static func solidBGRA(width: Int, height: Int, color: UInt32 = 0xFF_00_00_00) throws -> CVPixelBuffer {
        let buffer = try bgra(width: width, height: height)
        fill(buffer, quadrants: [color, color, color, color])
        return buffer
    }

    /// The quadrant image converted to 420v (bi-planar video range, the camera's default format).
    static func quadrant420v(width: Int, height: Int, rotationDegrees: Int = 0) throws -> CVPixelBuffer {
        let src = try quadrantBGRA(width: width, height: height, rotationDegrees: rotationDegrees)
        var out: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attrs as CFDictionary, &out) == kCVReturnSuccess, let out else {
            throw BufferError.failed("420v create")
        }
        CIContext().render(CIImage(cvPixelBuffer: src), to: out)
        return out
    }

    static func bgra(width: Int, height: Int) throws -> CVPixelBuffer {
        var out: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out)
                == kCVReturnSuccess, let out else { throw BufferError.failed("BGRA create") }
        return out
    }

    static func fill(_ buffer: CVPixelBuffer, quadrants q: [UInt32]) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            var l = y < h / 2 ? q[0] : q[2], r = y < h / 2 ? q[1] : q[3]
            memset_pattern4(row, &l, (w / 2) * 4)
            memset_pattern4(row.advanced(by: (w / 2) * 4), &r, (w - w / 2) * 4)
        }
    }

    /// Pixels sampled 10% in from each display corner: top-left, top-right, bottom-left, bottom-right.
    static func cornerPixels(_ buffer: CVPixelBuffer) -> [UInt32] {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let x0 = w / 10, x1 = w - 1 - w / 10, y0 = h / 10, y1 = h - 1 - h / 10
        return [
            TestVideoWriter.pixel(buffer, x: x0, y: y0), TestVideoWriter.pixel(buffer, x: x1, y: y0),
            TestVideoWriter.pixel(buffer, x: x0, y: y1), TestVideoWriter.pixel(buffer, x: x1, y: y1),
        ]
    }

    static func describe(_ px: UInt32) -> String { String(format: "0x%08X", px) }
}

/// A camera-like pool: IOSurface-backed 32BGRA buffers with an allocation threshold (the capture pool is tiny), so a
/// buffer that someone still holds (e.g. via an undrained autorelease pool) makes the next allocation fail with
/// `kCVReturnWouldExceedAllocationThreshold` instead of silently growing the pool.
final class ThresholdedCapturePool: @unchecked Sendable {
    // @unchecked Sendable: CVPixelBufferPool is thread-safe; only used from the test's own thread here.
    let pool: CVPixelBufferPool
    let threshold: Int

    init(width: Int, height: Int, threshold: Int = 2) throws {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ]
        var p: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p) == kCVReturnSuccess, let p else {
            throw TestPixelBuffers.BufferError.failed("pool create")
        }
        pool = p
        self.threshold = threshold
    }

    /// `CVPixelBufferPoolCreatePixelBufferWithAuxAttributes` with `kCVPixelBufferPoolAllocationThresholdKey`.
    /// Returns the status and, on success, the buffer.
    func make() -> (status: CVReturn, buffer: CVPixelBuffer?) {
        let aux: [CFString: Any] = [kCVPixelBufferPoolAllocationThresholdKey: threshold]
        var out: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux as CFDictionary, &out)
        return (status, out)
    }
}

/// Counts live "capture" buffers: each buffer made here increments `alive`, and its memory release callback
/// (run when the LAST reference to the CVPixelBuffer goes away) decrements it. So `alive` is exactly the number
/// of capture buffers someone still holds.
final class CaptureBufferCounter: Sendable {
    private struct State { var alive = 0; var made = 0; var maxAliveAtMake = 0 }
    private let state = Mutex(State())

    var alive: Int { state.withLock { $0.alive } }
    var made: Int { state.withLock { $0.made } }
    /// The largest `alive` seen right AFTER making a buffer (so it includes the new one).
    var maxAliveIncludingNew: Int { state.withLock { $0.maxAliveAtMake } }

    fileprivate func didRelease() { state.withLock { $0.alive -= 1 } }

    /// A 32BGRA buffer over malloc'd memory (not IOSurface) filled with mid grey, tracked by this counter.
    func make(width: Int, height: Int) throws -> CVPixelBuffer {
        let bpr = width * 4
        guard let mem = malloc(bpr * height) else { throw TestPixelBuffers.BufferError.failed("malloc") }
        memset(mem, 0x80, bpr * height)
        let refCon = Unmanaged.passRetained(self).toOpaque()
        var out: CVPixelBuffer?
        let status = CVPixelBufferCreateWithBytes(nil, width, height, kCVPixelFormatType_32BGRA, mem, bpr,
                                                  captureBufferReleased, refCon, nil, &out)
        guard status == kCVReturnSuccess, let out else {
            free(mem)
            Unmanaged<CaptureBufferCounter>.fromOpaque(refCon).release()
            throw TestPixelBuffers.BufferError.failed("CreateWithBytes \(status)")
        }
        state.withLock {
            $0.alive += 1
            $0.made += 1
            $0.maxAliveAtMake = max($0.maxAliveAtMake, $0.alive)
        }
        return out
    }
}

private let captureBufferReleased: CVPixelBufferReleaseBytesCallback = { refCon, base in
    free(UnsafeMutableRawPointer(mutating: base))
    guard let refCon else { return }
    Unmanaged<CaptureBufferCounter>.fromOpaque(refCon).takeRetainedValue().didRelease()
}
