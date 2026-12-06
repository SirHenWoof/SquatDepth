import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import SquatPipeline

/// M5 C4: `UprightDownscaler` (VideoProcessor's former private FrameConverter, moved to its own file so the live
/// path can share it). FAILING FIRST: the stub's `convert` throws.
///
/// Orientation is checked by colour: the buffers are built so the DISPLAY (after the transform) shows
/// red / green / blue / white quadrants; corners are sampled 10% in from each edge.
@Suite("UprightDownscaler")
struct UprightDownscalerTests {
    private func t(_ w: Int, _ h: Int, _ deg: Int) -> CGAffineTransform {
        TestVideoWriter.transform(width: w, height: h, rotationDegrees: deg)
    }

    private func expectUpright(_ buffer: CVPixelBuffer, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let got = TestPixelBuffers.cornerPixels(buffer)
        for (i, (g, e)) in zip(got, TestVideoWriter.expectedDisplayQuadrants).enumerated() {
            #expect(TestVideoWriter.isClose(g, e),
                    "\(label) corner \(i): got \(TestPixelBuffers.describe(g)) expected \(TestPixelBuffers.describe(e))",
                    sourceLocation: sourceLocation)
        }
    }

    private func size(_ b: CVPixelBuffer) -> [Int] { [CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b)] }

    // MARK: live size (640)

    /// The iPhone capture case: 1920x1080 landscape sensor buffer, 90 degree transform, live cap 640.
    @Test func landscape1080pWithQuarterTurnBecomesUprightPortrait360x640() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 1920, height: 1080, rotationDegrees: 90)
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(size(out) == [360, 640], "portrait, longest side 640")
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_32BGRA)
        #expect(d.outputSize.map { [$0.width, $0.height] } == [360, 640])
        expectUpright(out, "BGRA 1920x1080 rot 90")
    }

    /// Same with the camera's native 420v bi-planar format in.
    @Test func biPlanar420vInputComesOutUprightBGRA() throws {
        let src = try TestPixelBuffers.quadrant420v(width: 1920, height: 1080, rotationDegrees: 90)
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640, allowsPassThrough: false)
        let out = try d.convert(src)
        #expect(size(out) == [360, 640])
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_32BGRA, "always BGRA out")
        expectUpright(out, "420v 1920x1080 rot 90")
    }

    @Test(arguments: [0, 180, 270])
    func otherRotationsComeOutUpright(degrees: Int) throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 1920, height: 1080, rotationDegrees: degrees)
        var d = UprightDownscaler(transform: t(1920, 1080, degrees), maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(size(out) == (degrees % 180 == 0 ? [640, 360] : [360, 640]))
        expectUpright(out, "rot \(degrees)")
    }

    /// Front camera preview is mirrored: a horizontal flip transform must swap left and right.
    @Test func mirroringTransformSwapsLeftAndRight() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 640, height: 360)  // display without mirror: R G / B W
        let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 640, ty: 0)
        var d = UprightDownscaler(transform: mirror, maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(size(out) == [640, 360])
        let got = TestPixelBuffers.cornerPixels(out)
        let expected = [TestVideoWriter.green, TestVideoWriter.red, TestVideoWriter.white, TestVideoWriter.blue]
        for (i, (g, e)) in zip(got, expected).enumerated() {
            #expect(TestVideoWriter.isClose(g, e), "mirrored corner \(i): \(TestPixelBuffers.describe(g))")
        }
    }

    // MARK: never upscale, max is a parameter

    @Test func smallInputIsNeverUpscaled() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 320, height: 240)
        var d = UprightDownscaler(transform: .identity, maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(size(out) == [320, 240])
        expectUpright(out, "320x240")
    }

    @Test func smallRotatedInputIsRotatedButNotUpscaled() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 320, height: 240, rotationDegrees: 90)
        var d = UprightDownscaler(transform: t(320, 240, 90), maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(size(out) == [240, 320])
        expectUpright(out, "320x240 rot 90")
    }

    /// The offline path keeps its 1280 cap through the same type.
    @Test func maxLongestSideIsAParameterOfflineKeeps1280() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 1920, height: 1080)
        var d = UprightDownscaler(transform: .identity, maxLongestSide: 1280)
        let out = try d.convert(src)
        #expect(size(out) == [1280, 720])
        expectUpright(out, "1920x1080 -> 1280")
    }

    // MARK: pass-through (offline) vs always-render (live)

    /// Offline behaviour preserved: identity + no downscale hands back the source buffer itself.
    @Test func passThroughReturnsTheSourceBufferWhenAllowed() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 320, height: 240)
        var d = UprightDownscaler(transform: .identity, maxLongestSide: 640)
        let out = try d.convert(src)
        #expect(out === src)
    }

    /// Live: the result must never BE the capture buffer, or holding it for inference would starve the camera.
    @Test func withoutPassThroughTheSourceIsCopiedNotReturned() throws {
        let src = try TestPixelBuffers.quadrantBGRA(width: 320, height: 240)
        var d = UprightDownscaler(transform: .identity, maxLongestSide: 640, allowsPassThrough: false)
        let out = try d.convert(src)
        #expect(out !== src)
        #expect(size(out) == [320, 240])
        expectUpright(out, "copied 320x240")
    }

    /// The converter must not keep the source alive after `convert` returns (inside an autoreleasepool, as both
    /// callers use it): once the caller drops it, the capture buffer is freed.
    @Test func convertDoesNotRetainTheSource() throws {
        let counter = CaptureBufferCounter()
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640, allowsPassThrough: false)
        var outputs: [CVPixelBuffer] = []
        for _ in 0..<3 {
            try autoreleasepool {
                let src = try counter.make(width: 1920, height: 1080)
                outputs.append(try d.convert(src))
            }
            #expect(counter.alive == 0, "capture buffer still held after convert")
        }
        #expect(outputs.count == 3)
    }

    /// Same as above with NO outer autoreleasepool: `convert` alone must not leave the source alive in the current
    /// pool. Checked synchronously (no await between convert and the check, so no runtime job boundary can drain
    /// anything on our behalf).
    @Test func convertDoesNotRetainTheSourceWithoutAnOuterAutoreleasepool() throws {
        let counter = CaptureBufferCounter()
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640, allowsPassThrough: false)
        var alive: [Int] = []
        for _ in 0..<3 {
            do {
                let src = try counter.make(width: 1920, height: 1080)
                _ = try d.convert(src)
            }
            alive.append(counter.alive)
        }
        #expect(alive == [0, 0, 0], "capture buffers still alive after convert (no outer pool): \(alive)")
    }

    /// Camera-like pool (IOSurface, allocation threshold 2), no outer autoreleasepool: after each convert the next
    /// allocation must succeed.
    @Test func convertKeepsATinyCapturePoolAllocatableWithoutAnOuterAutoreleasepool() throws {
        let pool = try ThresholdedCapturePool(width: 1920, height: 1080, threshold: 2)
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640, allowsPassThrough: false)
        var statuses: [CVReturn] = []
        for _ in 0..<10 {
            let (status, buffer) = pool.make()
            statuses.append(status)
            guard let buffer else { break }
            _ = try d.convert(buffer)
        }
        #expect(statuses.count == 10 && statuses.allSatisfy { $0 == kCVReturnSuccess },
                "pool allocation statuses \(statuses) (kCVReturnWouldExceedAllocationThreshold = \(kCVReturnWouldExceedAllocationThreshold))")
    }

    /// Successive frames reuse the same output geometry (pooled buffers of one size).
    @Test func successiveFramesKeepTheSameOutputSize() throws {
        var d = UprightDownscaler(transform: t(1920, 1080, 90), maxLongestSide: 640)
        for _ in 0..<3 {
            let out = try d.convert(try TestPixelBuffers.quadrantBGRA(width: 1920, height: 1080, rotationDegrees: 90))
            #expect(size(out) == [360, 640])
        }
    }
}
