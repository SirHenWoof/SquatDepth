import CoreGraphics
import Foundation
@testable import SquatUI

/// `FrameImageProviding` fake for the person-picker smoke tests (P9). Returns a solid-colour image of the
/// configured size immediately, or throws the configured error. Records every request (player time, URL).
final class FakeFrameImageProvider: FrameImageProviding, @unchecked Sendable {
    struct Request: Equatable { var playerTime: TimeInterval; var url: URL }

    private let lock = NSLock()
    private var _requests: [Request] = []
    private var _error: Error?
    private var _width: Int
    private var _height: Int
    private var _color: ColorClipWriter.RGB

    init(width: Int = 360, height: Int = 640, color: ColorClipWriter.RGB = .blue, error: Error? = nil) {
        _width = width; _height = height; _color = color; _error = error
    }

    var requests: [Request] { lock.withLock { _requests } }

    /// Subsequent calls throw `error` (nil = return images again).
    func fail(with error: Error?) { lock.withLock { _error = error } }

    func setImage(width: Int, height: Int, color: ColorClipWriter.RGB) {
        lock.withLock { _width = width; _height = height; _color = color }
    }

    func image(at playerTime: TimeInterval, in url: URL) async throws -> CGImage {
        let (error, w, h, c) = lock.withLock {
            _requests.append(Request(playerTime: playerTime, url: url))
            return (_error, _width, _height, _color)
        }
        try Task.checkCancellation()  // cancellation first, as the live provider does
        if let error { throw error }
        return try Self.solidImage(width: w, height: h, color: c)
    }

    static func solidImage(width: Int, height: Int, color: ColorClipWriter.RGB) throws -> CGImage {
        struct Failure: Error {}
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure() }
        ctx.setFillColor(
            red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { throw Failure() }
        return image
    }
}
