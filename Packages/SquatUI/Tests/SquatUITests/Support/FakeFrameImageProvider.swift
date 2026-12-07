import CoreGraphics
import Foundation
@testable import SquatUI

/// `FrameImageProviding` fake for the person-picker tests. Returns a solid-colour image of the configured size
/// immediately, or throws the configured error. Records every request (player time, URL, maximum dimension).
/// Extras for the picker-card loader tests: per-time failures and a call that suspends until `resume()`.
final class FakeFrameImageProvider: FrameImageProviding, @unchecked Sendable {
    struct Request: Equatable { var playerTime: TimeInterval; var url: URL }

    private let lock = NSLock()
    private var _requests: [Request] = []
    private var _dimensions: [Int] = []
    private var _error: Error?
    private var _failTimes: Set<TimeInterval> = []
    private var _suspendOnCall: Int?
    private var _suspended = false
    private var _width: Int
    private var _height: Int
    private var _color: ColorClipWriter.RGB

    init(width: Int = 360, height: Int = 640, color: ColorClipWriter.RGB = .blue, error: Error? = nil) {
        _width = width; _height = height; _color = color; _error = error
    }

    var requests: [Request] { lock.withLock { _requests } }
    /// `maximumDimension` of every request, in call order. The two-argument call records 1280.
    var maximumDimensions: [Int] { lock.withLock { _dimensions } }

    /// Subsequent calls throw `error` (nil = return images again).
    func fail(with error: Error?) { lock.withLock { _error = error } }

    /// Calls at exactly these player times throw; others succeed.
    func failAt(times: Set<TimeInterval>) { lock.withLock { _failTimes = times } }

    /// The `n`th call (1-based, counting every call) suspends after being recorded, until `resume()` or
    /// cancellation (which throws `CancellationError`). nil = never suspend.
    func suspendOnCall(_ n: Int?) { lock.withLock { _suspendOnCall = n; _suspended = n != nil } }
    func resume() { lock.withLock { _suspended = false } }

    func setImage(width: Int, height: Int, color: ColorClipWriter.RGB) {
        lock.withLock { _width = width; _height = height; _color = color }
    }

    func image(at playerTime: TimeInterval, in url: URL) async throws -> CGImage {
        try await image(at: playerTime, in: url, maximumDimension: 1280)
    }

    func image(at playerTime: TimeInterval, in url: URL, maximumDimension: Int) async throws -> CGImage {
        let (error, w, h, c, shouldSuspend, failsHere) = lock.withLock {
            _requests.append(Request(playerTime: playerTime, url: url))
            _dimensions.append(maximumDimension)
            return (_error, _width, _height, _color, _suspendOnCall == _requests.count, _failTimes.contains(playerTime))
        }
        try Task.checkCancellation()  // cancellation first, as the live provider does
        if shouldSuspend {
            while lock.withLock({ _suspended }) {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        if let error { throw error }
        if failsHere { throw FrameImageError.unreadable }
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
