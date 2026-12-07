// Renders the SquatDepth app icon (1024 px PNGs): a side-view skeleton at the bottom of a squat, hip glowing red
// just below a solid red depth line, on black.
// Usage: swift tools/icon/AppIcon.swift <output-dir>
// Writes AppIcon.png (any), AppIcon-Dark.png (dark) and AppIcon-Tinted.png (tinted, grayscale on transparent).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let S = 1024.0
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
let P = { (x: Double, y: Double) in CGPoint(x: x, y: y) }

enum Variant { case light, dark, tinted }

func render(_ v: Variant) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)  // y down

    let accent = v == .tinted ? c(0xFFFFFF) : c(0xFF2D3B)
    let bone = v == .tinted ? c(0xC8C8C8) : c(0xF6F2F2)
    let core = v == .tinted ? c(0x000000) : c(0x110405)

    switch v {
    case .light:
        let g = CGGradient(colorsSpace: cs, colors: [c(0x2A0A0E), c(0x110405), c(0x050102)] as CFArray, locations: nil)!
        ctx.drawRadialGradient(g, startCenter: P(512, 380), startRadius: 0, endCenter: P(512, 512), endRadius: 780,
                               options: [.drawsAfterEndLocation])
    case .dark:
        let g = CGGradient(colorsSpace: cs, colors: [c(0x1C0609), c(0x080203), c(0x000000)] as CFArray, locations: nil)!
        ctx.drawRadialGradient(g, startCenter: P(512, 380), startRadius: 0, endCenter: P(512, 512), endRadius: 780,
                               options: [.drawsAfterEndLocation])
    case .tinted:
        break  // transparent: the system tints the grayscale artwork
    }

    func stroke(_ pts: [CGPoint], _ w: CGFloat) {
        ctx.saveGState()
        if v != .tinted { ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 26, color: c(0, 0.4)) }
        ctx.setStrokeColor(bone); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: pts[0]); for p in pts.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath(); ctx.restoreGState()
    }
    func dot(_ p: CGPoint, _ r: CGFloat, _ col: CGColor, glow: CGColor? = nil, blur: CGFloat = 50) {
        ctx.saveGState()
        if let glow { ctx.setShadow(offset: .zero, blur: blur, color: glow) }
        ctx.setFillColor(col); ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        ctx.restoreGState()
    }

    // Pose: side view at the bottom of the squat, facing right; the hip is below the top of the knee.
    let head = P(544, 262), sh = P(482, 382), hip = P(326, 642), kn = P(610, 592), an = P(514, 806), toe = P(646, 812)
    let el = P(624, 452), ha = P(740, 430)
    let lineY = 568.0

    // Depth line: solid, glowing.
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 30, color: accent); ctx.setStrokeColor(accent)
    ctx.setLineWidth(20); ctx.setLineCap(.round)
    ctx.move(to: P(150, lineY)); ctx.addLine(to: P(874, lineY)); ctx.strokePath(); ctx.restoreGState()

    stroke([sh, hip, kn, an, toe], 58)
    stroke([sh, el, ha], 44)
    dot(head, 70, bone)
    // Joint cores: dark on the colour icons; cut out (transparent) on the tinted one.
    if v == .tinted { ctx.setBlendMode(.clear) }
    for j in [sh, kn, an, el] { dot(j, 13, core) }
    ctx.setBlendMode(.normal)
    dot(hip, 56, accent, glow: accent)
    if v == .tinted { ctx.setBlendMode(.clear) }
    dot(hip, 26, core)
    ctx.setBlendMode(.normal)
    return ctx.makeImage()!
}

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
for (v, name) in [(Variant.light, "AppIcon.png"), (.dark, "AppIcon-Dark.png"), (.tinted, "AppIcon-Tinted.png")] {
    let url = dir.appendingPathComponent(name)
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, render(v), nil)
    guard CGImageDestinationFinalize(d) else { fatalError("could not write \(url.path)") }
    print("wrote \(url.path)")
}
