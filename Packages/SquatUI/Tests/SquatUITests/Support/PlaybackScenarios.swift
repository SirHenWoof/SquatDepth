import CoreGraphics
import Foundation
import SquatCore
import SwiftUI
import Testing
@testable import SquatUI

/// Synthetic overlay inputs for the T11/T12 view tests (no video, no Vision).
enum PlaybackScenarios {
    // MARK: Frames

    /// Measured (left) side, normalized image coordinates (y up). Kept in the right half of the image so the
    /// line labels (leading edge) never overlap a measured joint dot.
    static let measured: [Joint: NormalizedPoint] = [
        .leftShoulder: NormalizedPoint(x: 0.75, y: 0.80), .leftHip: NormalizedPoint(x: 0.70, y: 0.56),
        .leftKnee: NormalizedPoint(x: 0.82, y: 0.44), .leftAnkle: NormalizedPoint(x: 0.78, y: 0.12),
    ]
    /// Other (right) side: 0.15 to the left of the measured side.
    static let other: [Joint: NormalizedPoint] = [
        .rightShoulder: NormalizedPoint(x: 0.60, y: 0.80), .rightHip: NormalizedPoint(x: 0.55, y: 0.56),
        .rightKnee: NormalizedPoint(x: 0.67, y: 0.44), .rightAnkle: NormalizedPoint(x: 0.63, y: 0.12),
    ]
    static let kneeLineY = 0.40
    static let hipLineY = 0.56

    static func segments(_ side: Side, _ points: [Joint: NormalizedPoint], measured: Bool) -> [OverlaySegment] {
        let chain = SkeletonTopology.chain(side: side)
        return zip(chain, chain.dropFirst()).compactMap { a, b in
            guard let pa = points[a], let pb = points[b] else { return nil }
            return OverlaySegment(from: a, to: b, a: pa, b: pb, isMeasuredSide: measured)
        }
    }

    static func joints(_ side: Side, _ points: [Joint: NormalizedPoint], measured: Bool) -> [OverlayJoint] {
        SkeletonTopology.chain(side: side).compactMap { j in points[j].map { OverlayJoint(joint: j, point: $0, isMeasuredSide: measured) } }
    }

    /// A full normal frame: both chains, all dots, both lines.
    static func normalFrame(time: TimeInterval = 1.0, lines: Bool = true) -> OverlayFrame {
        OverlayFrame(
            time: time,
            segments: segments(.right, other, measured: false) + segments(.left, measured, measured: true),
            joints: joints(.right, other, measured: false) + joints(.left, measured, measured: true),
            kneeLineY: lines ? kneeLineY : nil, hipLineY: lines ? hipLineY : nil,
            isHole: false, hasDetection: true, phase: .descent, repIndex: 0)
    }

    /// A hole frame that (defensively) still carries a skeleton and lines: the canvas must draw only the chip.
    static func holeFrameCarryingSkeleton(time: TimeInterval = 1.0) -> OverlayFrame {
        var f = normalFrame(time: time)
        f.isHole = true
        return f
    }

    /// A hole frame as the builder makes it (no skeleton, no lines).
    static func holeFrame(time: TimeInterval = 1.0) -> OverlayFrame {
        OverlayFrame(time: time, isHole: true, hasDetection: true, phase: .descent, repIndex: 0)
    }

    /// A frame outside every analysis window, as the builder makes it (empty, `isTrimmed`; raw detection echoed).
    static func trimmedFrame(time: TimeInterval = 1.0) -> OverlayFrame {
        OverlayFrame(time: time, hasDetection: true, isTrimmed: true)
    }

    static func noDetectionFrame(time: TimeInterval = 0) -> OverlayFrame {
        OverlayFrame(time: time, hasDetection: false)
    }

    // MARK: Timelines and presentations

    /// Kinds cycle depthMet / aboveParallel / couldntTell (front view included: markers keep real kinds).
    static func markers(count: Int, spacing: TimeInterval = 2.5, start: TimeInterval = 1.5) -> [RepMarker] {
        let kinds: [RepMarker.Kind] = [.depthMet, .aboveParallel, .couldntTell]
        return (0..<count).map { i in
            RepMarker(repNumber: i + 1, bottomTime: start + Double(i) * spacing, startTime: nil, endTime: nil,
                      kind: kinds[i % 3])
        }
    }

    /// 30 fps frames over `duration` seconds, every frame `normalFrame`.
    static func timeline(
        duration: TimeInterval = 10, markerCount: Int = 3, markerSpacing: TimeInterval = 2.5,
        frontView: Bool = false, offset: TimeInterval = 0, frame: (TimeInterval) -> OverlayFrame = { normalFrame(time: $0) }
    ) -> OverlayTimeline {
        let n = Int((duration * 30).rounded(.down))
        return OverlayTimeline(
            frames: (0..<max(n, 1)).map { frame(Double($0) / 30) },
            markers: markers(count: markerCount, spacing: markerSpacing),
            timeOffset: offset, viewCaveat: frontView)
    }

    /// `frontView`: the timeline carries the view caveat (frontViewSuspected).
    static func presentation(frontView: Bool = false, markerCount: Int = 3, topOfKneeOffset: Double = 0) -> OverlayPresentation {
        OverlayFormatter.present(timeline(duration: 1, markerCount: markerCount, frontView: frontView), topOfKneeOffset: topOfKneeOffset)
    }

    /// Named canvas scenarios (frame + presentation) used by the smoke tests.
    static var canvasCases: [(String, OverlayFrame?, OverlayPresentation)] {
        [
            ("normal", normalFrame(), presentation()),
            ("front view", normalFrame(), presentation(frontView: true)),
            ("front view, frame without line values", normalFrame(lines: false), presentation(frontView: true)),
            ("front view, generic knee label", normalFrame(), presentation(frontView: true, topOfKneeOffset: 0.1)),
            ("hole frame", holeFrame(), presentation()),
            ("hole frame carrying a skeleton", holeFrameCarryingSkeleton(), presentation()),
            ("no detection", noDetectionFrame(), presentation()),
            ("trimmed frame", trimmedFrame(), presentation()),
            ("trimmed frame carrying a skeleton", { var f = normalFrame(); f.isTrimmed = true; return f }(), presentation()),
            ("ambiguous (empty frame)", OverlayFrame(time: 0), presentation(markerCount: 0)),
            ("unavailable (no frame)", nil, presentation(markerCount: 0)),
            ("30 markers", normalFrame(), presentation(markerCount: 30)),
            ("very long clip", normalFrame(time: 3725.3), presentation(markerCount: 30)),
            ("generic knee label", normalFrame(), presentation(topOfKneeOffset: 0.1)),
        ]
    }
}

// MARK: - Copy source check

enum CopySource {
    /// The text of Presentation/Copy.swift.
    static let text: String = (try? String(
        contentsOf: CopyLintTests.sources.appendingPathComponent("Presentation/Copy.swift"), encoding: .utf8)) ?? ""

    /// True when `s` is non-empty and appears as a whole string literal in Copy.swift (i.e. it came from Copy).
    static func containsLiteral(_ s: String) -> Bool {
        !s.isEmpty && text.contains("\"\(s)\"")
    }
}

// MARK: - Pixel harness

struct RGBA: Equatable, CustomStringConvertible {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8
    var description: String { "rgba(\(r), \(g), \(b), \(a))" }

    /// Opaque (alpha >= 250) and every channel within `tolerance` of `rgb` (0...255 scale).
    func matches(_ rgb: OverlayRGB, tolerance: Int = 16) -> Bool {
        a >= 250 && Self.close(r, rgb.red, tolerance) && Self.close(g, rgb.green, tolerance) && Self.close(b, rgb.blue, tolerance)
    }

    /// Same colour ignoring alpha (un-premultiplied), alpha > 0.
    func hasHue(_ rgb: OverlayRGB, tolerance: Int = 24) -> Bool {
        a > 0 && Self.close(r, rgb.red, tolerance) && Self.close(g, rgb.green, tolerance) && Self.close(b, rgb.blue, tolerance)
    }

    private static func close(_ v: UInt8, _ c: Double, _ tol: Int) -> Bool { abs(Int(v) - Int((c * 255).rounded())) <= tol }
}

/// An sRGB RGBA8 copy of a rendered image; `pixel(x, y)` with y from the TOP (view space), un-premultiplied.
struct Bitmap {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        width = w
        height = h
        bytes = buffer
    }

    func pixel(_ x: Int, _ y: Int) -> RGBA {
        guard x >= 0, y >= 0, x < width, y < height else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
        let i = (y * width + x) * 4
        let a = bytes[i + 3]
        guard a > 0 else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
        func un(_ v: UInt8) -> UInt8 { UInt8(min(255, (Int(v) * 255 + Int(a) / 2) / Int(a))) }
        return RGBA(r: un(bytes[i]), g: un(bytes[i + 1]), b: un(bytes[i + 2]), a: a)
    }

    func pixel(_ p: CGPoint) -> RGBA { pixel(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) }

    /// Every pixel position satisfying `predicate`, optionally limited to `region`.
    func positions(in region: CGRect? = nil, where predicate: (RGBA) -> Bool) -> [(x: Int, y: Int)] {
        let r = (region ?? CGRect(x: 0, y: 0, width: width, height: height)).integral
        let x0 = max(0, Int(r.minX)), x1 = min(width, Int(r.maxX))
        let y0 = max(0, Int(r.minY)), y1 = min(height, Int(r.maxY))
        var out: [(Int, Int)] = []
        guard x0 < x1, y0 < y1 else { return [] }
        for y in y0..<y1 { for x in x0..<x1 where predicate(pixel(x, y)) { out.append((x, y)) } }
        return out
    }

    func count(in region: CGRect? = nil, where predicate: (RGBA) -> Bool) -> Int { positions(in: region, where: predicate).count }

    /// Pixels outside `rect` (expanded by `margin`) whose alpha is not zero.
    func nonTransparentOutside(_ rect: CGRect, margin: CGFloat = 1) -> Int {
        let keep = rect.insetBy(dx: -margin, dy: -margin)
        var n = 0
        for y in 0..<height {
            for x in 0..<width where pixel(x, y).a != 0 {
                if !keep.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) { n += 1 }
            }
        }
        return n
    }
}

/// Renders `view` at exactly `size` points, scale 1 (1 pt = 1 px), transparent background.
@MainActor
func renderBitmap<V: View>(_ view: V, size: CGSize) -> Bitmap? {
    let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
    renderer.scale = 1
    renderer.isOpaque = false
    guard let image = renderer.cgImage, image.width == Int(size.width), image.height == Int(size.height) else { return nil }
    return Bitmap(image)
}
