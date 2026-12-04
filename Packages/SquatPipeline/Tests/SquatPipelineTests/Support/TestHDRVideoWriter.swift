import AVFoundation
import CoreVideo
import Foundation
import VideoToolbox

/// Writes small iPhone-style HDR clips: HEVC Main10, 10-bit 4:2:0 bi-planar, BT.2020 primaries, HLG transfer,
/// BT.2020 matrix (no Dolby Vision metadata). Same four-quadrant DISPLAY layout idea as `TestVideoWriter`,
/// but each quadrant is a flat patch with a known HLG-encoded R'G'B' signal (0...1).
enum TestHDRVideoWriter {
    /// HLG signal (non-linear BT.2020 R'G'B') per DISPLAY quadrant: top-left, top-right, bottom-left, bottom-right.
    static let patches: [(r: Double, g: Double, b: Double)] = [
        (0.50, 0.50, 0.50),  // mid-gray (HLG 0.5 ~ 26% display-referred light, a typical mid tone)
        (0.62, 0.48, 0.40),  // skin-tone-like
        (0.20, 0.20, 0.20),  // shadow
        (0.75, 0.75, 0.75),  // bright (below the HLG 0.75 ~ diffuse white / 203 nit knee: still SDR-representable)
    ]

    static func write(
        width: Int = 640, height: Int = 360, frameCount: Int = 6, fps: Double = 30, rotationDegrees: Int = 0
    ) async throws -> URL {
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoQualityKey: 0.95,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        input.transform = TestVideoWriter.transform(width: width, height: height, rotationDegrees: rotationDegrees)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw TestVideoWriter.WriterError.failed("cannot add HDR input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw TestVideoWriter.WriterError.failed("startWriting: \(String(describing: writer.error))")
        }
        writer.startSession(atSourceTime: .zero)

        // Stored quadrant -> patch index, reusing the display-orientation logic (red/green/blue/white = 0...3).
        let storedColors = TestVideoWriter.storedQuadrantColors(width: width, height: height, rotationDegrees: rotationDegrees)
        let order = [TestVideoWriter.red, TestVideoWriter.green, TestVideoWriter.blue, TestVideoWriter.white]
        let storedPatch = storedColors.map { order.firstIndex(of: $0)! }

        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw TestVideoWriter.WriterError.failed("writer failed: \(String(describing: writer.error))") }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let pool = adaptor.pixelBufferPool else { throw TestVideoWriter.WriterError.failed("no pool") }
            var pb: CVPixelBuffer?
            var status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            var attempts = 1
            while status != kCVReturnSuccess, attempts < 50 {
                try await Task.sleep(for: .milliseconds(1))
                pb = nil
                status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                attempts += 1
            }
            guard status == kCVReturnSuccess, let buffer = pb else { throw TestVideoWriter.WriterError.failed("allocation") }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            fill(buffer, storedPatch: storedPatch)
            guard adaptor.append(buffer, withPresentationTime: CMTime(seconds: Double(i) / fps, preferredTimescale: 60_000)) else {
                throw TestVideoWriter.WriterError.failed("append failed: \(String(describing: writer.error))")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw TestVideoWriter.WriterError.failed("finish: \(String(describing: writer.error))")
        }
        return url
    }

    /// BT.2020 non-constant-luminance R'G'B' -> 10-bit video-range Y'CbCr codes.
    static func ycbcr10(_ p: (r: Double, g: Double, b: Double)) -> (y: UInt16, cb: UInt16, cr: UInt16) {
        let y = 0.2627 * p.r + 0.6780 * p.g + 0.0593 * p.b
        let cb = (p.b - y) / 1.8814
        let cr = (p.r - y) / 1.4746
        func q(_ v: Double) -> UInt16 { UInt16(max(0, min(1023, v.rounded()))) }
        return (q(64 + 876 * y), q(512 + 896 * cb), q(512 + 896 * cr))
    }

    private static func fill(_ buffer: CVPixelBuffer, storedPatch: [Int]) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let codes = patches.map(ycbcr10)
        func patch(x: Int, y: Int) -> (y: UInt16, cb: UInt16, cr: UInt16) {
            codes[storedPatch[(y < h / 2 ? 0 : 2) + (x < w / 2 ? 0 : 1)]]
        }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for y in 0..<h {
                let row = yBase.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w { row[x] = patch(x: x, y: y).y << 6 }
            }
        }
        if let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            for y in 0..<(h / 2) {
                let row = cBase.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<(w / 2) {
                    let c = patch(x: x * 2, y: y * 2)
                    row[2 * x] = c.cb << 6
                    row[2 * x + 1] = c.cr << 6
                }
            }
        }
    }
}
