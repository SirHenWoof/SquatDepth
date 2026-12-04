import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import SquatCore
import UniformTypeIdentifiers

/// Writes a frame-by-frame debug bundle for one analyzed clip:
/// `frames.csv` (every frame), `summary.txt`, `keyframe_*.png` (ONLY `AnalysisTrace.keyFrames()`,
/// annotated) and `index.html`. The bundle contains images of people: keep it out of git
/// (`Fixtures/debug/` is gitignored).
///
/// Key-frame images come from a second streaming pass over the video through `VideoProcessor`
/// (same orientation/downscale path as analysis); only the wanted frames are rendered, the pass stops
/// after the last one, and no frames are retained.
public enum DebugWriter {
    public struct Output: Sendable, Equatable {
        public var directory: URL
        public var csv: URL
        public var summary: URL
        public var index: URL
        /// PNGs actually written, in time order.
        public var pngs: [URL]
        public var keyFrames: [KeyFrame]
    }

    /// Writes everything under `outputDirectory` (created if needed; existing files are overwritten; stale generated keyframe_*.png files are removed).
    public static func write(
        _ debug: DebugReport, clipName: String, videoURL: URL, outputDirectory: URL,
        processor: VideoProcessor = VideoProcessor()
    ) async throws -> Output {
        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // Remove stale key-frame images from a previous run so the folder matches this run.
        for old in (try? fm.contentsOfDirectory(at: outputDirectory, includingPropertiesForKeys: nil)) ?? []
        where isGeneratedKeyFrameName(old.lastPathComponent) {
            try? fm.removeItem(at: old)
        }

        let csvURL = outputDirectory.appendingPathComponent("frames.csv")
        let summaryURL = outputDirectory.appendingPathComponent("summary.txt")
        let indexURL = outputDirectory.appendingPathComponent("index.html")
        try csv(debug).write(to: csvURL, atomically: true, encoding: .utf8)

        let keyFrames = debug.trace.keyFrames()
        let items = keyFrames.enumerated().map { annotation(for: $1, number: $0, debug: debug) }
        try summary(debug, clipName: clipName, keyFrames: keyFrames).write(to: summaryURL, atomically: true, encoding: .utf8)

        var written: [Item] = []
        if !items.isEmpty {
            try await renderKeyFrames(items, videoURL: videoURL, directory: outputDirectory, processor: processor)
            written = items.filter { fm.fileExists(atPath: outputDirectory.appendingPathComponent($0.fileName).path) }
        }
        try indexHTML(clipName: clipName, items: written, debug: debug)
            .write(to: indexURL, atomically: true, encoding: .utf8)
        return Output(
            directory: outputDirectory, csv: csvURL, summary: summaryURL, index: indexURL,
            pngs: written.map { outputDirectory.appendingPathComponent($0.fileName) }, keyFrames: keyFrames)
    }

    // MARK: - frames.csv

    static func csv(_ debug: DebugReport) -> String {
        func f(_ v: Double?, _ digits: Int = 5) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "" }
        func k(_ p: Keypoint?) -> String { "\(f(p?.x)),\(f(p?.y)),\(f(p?.confidence, 3))" }
        var s = "index,time,hip_x,hip_y,hip_conf,knee_x,knee_y,knee_conf,ankle_x,ankle_y,ankle_conf,"
            + "smooth_hip_y,smooth_knee_y,smooth_ankle_y,depthD,isHole,phase,repIndex\n"
        for (i, fr) in debug.trace.frames.enumerated() {
            s += "\(i),\(f(fr.time, 4)),\(k(fr.hip)),\(k(fr.knee)),\(k(fr.ankle)),"
            s += "\(f(fr.smoothedHipY)),\(f(fr.smoothedKneeY)),\(f(fr.smoothedAnkleY)),\(f(fr.depthD)),"
            s += "\(fr.isHole),\(phaseName(fr.phase)),\(fr.repIndex.map(String.init) ?? "")\n"
        }
        return s
    }

    // MARK: - summary.txt

    static func summary(_ debug: DebugReport, clipName: String, keyFrames: [KeyFrame]) -> String {
        let t = debug.trace, c = debug.configuration, a = debug.report.analysis, d = debug.report.diagnostics
        var s = "clip: \(clipName)\n"
        s += "frames: \(t.frames.count) (\(d.framesWithLegDetected) with whole leg, detection rate \(String(format: "%.0f%%", d.detectionRate * 100)))\n"
        s += "aspect ratio (w/h): \(String(format: "%.4f", debug.imageAspectRatio))\n"
        s += "side: \(a.sideUsed.map { $0 == .left ? "left" : "right" } ?? "none")\n"
        s += String(format: "thighLength: %.5f (aspect-corrected hip-knee, image-height units)\n", t.thighLength)
        s += String(format: "baselineY: %.5f (standing hip y, y-up)\n", t.baselineY)
        s += String(format: "minExcursion: %.5f (= %.2f thigh lengths)\n", t.minExcursion, c.minExcursion)
        s += String(format: "depthBand: %.3f thigh lengths (pass if d >= band, fail if d <= -band, else uncertain)\n", c.depthBand)
        if let m = t.frontViewMedianRatio, let fr = t.frontViewOverFraction {
            s += String(format: "front-view separation: median %.3f thigh lengths (threshold %.2f); %.0f%% of frames over it (warning above %.0f%%)\n",
                        m, c.frontViewRatio, fr * 100, c.frontViewFrameFraction * 100)
        } else {
            s += "front-view separation: n/a (no frame with both shoulders or both hips)\n"
        }
        let holes = t.frames.filter(\.isHole).count
        s += "hole frames: \(holes)\n"
        if a.reps.isEmpty { s += "reps: none detected\n" } else {
            s += "reps: \(a.reps.count)   (#N here = repIndex N-1 in frames.csv)\n"
            for (i, r) in a.reps.enumerated() {
                let angle = r.minHipKneeAnkleAngleDegrees.map { String(format: "%.0f deg", $0) } ?? "n/a"
                s += String(format: "  #%d  %@  angle %@  bottom %.2fs  duration %.2fs  confidence %.2f\n",
                            i + 1, verdictName(r.verdict) as NSString, angle as NSString, r.bottomTime, r.duration, r.confidence)
            }
        }
        s += "warnings: " + (a.warnings.isEmpty ? "none" : a.warnings.map(warningName).joined(separator: ", ")) + "\n"
        if keyFrames.isEmpty {
            s += "key frames: none (no reps detected; no PNGs written)\n"
        } else {
            s += "key frames: \(keyFrames.count)\n"
            for k in keyFrames {
                s += String(format: "  frame %d  t=%.3fs  %@\n", k.frameIndex, k.time, reasonName(k.reason) as NSString)
            }
        }
        return s
    }

    // MARK: - Annotation model

    struct Item: Sendable {
        var keyFrame: KeyFrame
        var fileName: String
        var frame: FrameTrace
        var shoulder: Keypoint?
        var lines: [String]
        var holeLine: String?
        var baselineY: Double
        var kneeLineY: Double?
        var hipLineY: Double?
        var validConfidence: Double
        /// Rows for index.html.
        var detail: String
    }

    static func annotation(for k: KeyFrame, number: Int, debug: DebugReport) -> Item {
        let t = debug.trace, c = debug.configuration
        let fr = t.frames[k.frameIndex]
        var shoulder: Keypoint?
        if debug.poseFrames.count == t.frames.count, abs(debug.poseFrames[k.frameIndex].time - fr.time) < 1e-6,
           let side = t.sideUsed {
            shoulder = debug.poseFrames[k.frameIndex].keypoints[side == .left ? .leftShoulder : .rightShoulder]
        }
        let rep = fr.repIndex.flatMap { $0 < debug.report.analysis.reps.count ? debug.report.analysis.reps[$0] : nil }
        let repText = fr.repIndex.map { "rep #\($0 + 1)" } ?? "no rep"
        var lines = [
            String(format: "t=%.3fs  frame %d  [%@]", k.time, k.frameIndex, reasonName(k.reason).uppercased() as NSString),
            "phase: \(phaseName(fr.phase))   \(repText)",
        ]
        if let d = fr.depthD {
            let side = d >= c.depthBand ? "pass side" : (d <= -c.depthBand ? "fail side" : "inside band")
            lines.append(String(format: "d = %+.3f thigh (band +/-%.3f): %@", d, c.depthBand, side as NSString))
        } else {
            lines.append("d = n/a (no smoothed hip/knee)")
        }
        if k.reason == .bottom, let rep, let r = fr.repIndex {
            let angle = rep.minHipKneeAnkleAngleDegrees.map { String(format: "%.0f deg", $0) } ?? "n/a"
            lines.append(String(format: "rep #%d verdict: %@  angle %@  conf %.2f", r + 1, verdictName(rep.verdict).uppercased() as NSString, angle as NSString, rep.confidence))
        }
        let holeLine = fr.isHole ? "HOLE: no usable measurement on this frame" : nil
        let fileName = String(format: "keyframe_%03d_f%04d_%@.png", number + 1, k.frameIndex, reasonName(k.reason))
        let detail = lines.dropFirst().joined(separator: " | ") + (holeLine.map { " | " + $0 } ?? "")
        return Item(
            keyFrame: k, fileName: fileName, frame: fr, shoulder: shoulder, lines: lines, holeLine: holeLine,
            baselineY: t.baselineY,
            kneeLineY: fr.smoothedKneeY.map { $0 + c.topOfKneeOffset * t.thighLength } ?? fr.knee?.y,
            hipLineY: fr.smoothedHipY ?? fr.hip?.y,
            validConfidence: c.validConfidence, detail: detail)
    }

    // MARK: - Second pass + drawing

    private struct StopPass: Error {}

    private static func renderKeyFrames(
        _ items: [Item], videoURL: URL, directory: URL, processor: VideoProcessor
    ) async throws {
        let byIndex = Dictionary(uniqueKeysWithValues: items.map { ($0.keyFrame.frameIndex, $0) })
        let last = items.map(\.keyFrame.frameIndex).max() ?? 0
        do {
            // The handler returns no keypoints (Vision is not re-run); it renders wanted frames and
            // stops the pass after the last one. Frame index i here is the same i as in the first pass:
            // the kept-frame choice depends only on timestamps.
            _ = try await processor.process(url: videoURL) { frame in
                if let item = byIndex[frame.index] {
                    try render(item, pixelBuffer: frame.pixelBuffer, to: directory.appendingPathComponent(item.fileName))
                }
                if frame.index >= last { throw StopPass() }
                return [:]
            }
        } catch is StopPass {}
    }

    /// True only for names this writer generates: `keyframe_NNN_fNNNN_<reason>.png` (3 digits, 4+ digits,
    /// known reason). Anything else the user put in the folder is left alone.
    static func isGeneratedKeyFrameName(_ name: String) -> Bool {
        let reasons = ["standing", "descentStart", "bottom", "ascentEnd", "hole"].joined(separator: "|")
        return name.range(of: "^keyframe_[0-9]{3}_f[0-9]{4,}_(\(reasons))\\.png$", options: .regularExpression) != nil
    }

    /// Draws on a private copy of the frame. A bitmap CGContext already has a bottom-left, y-up
    /// user space (row 0 of memory is the TOP of the image), exactly SquatCore's convention, so keypoints
    /// are drawn at (x * width, y * height) with no flip.
    static func render(_ item: Item, pixelBuffer: CVPixelBuffer, to url: URL) throws {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
        guard let src = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let dst = ctx.data else { throw CocoaError(.fileWriteUnknown) }
        let srcStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for row in 0..<h { memcpy(dst + row * ctx.bytesPerRow, src + row * srcStride, min(srcStride, ctx.bytesPerRow, w * 4)) }

        draw(item, in: ctx, width: Double(w), height: Double(h))

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func draw(_ item: Item, in ctx: CGContext, width w: Double, height h: Double) {
        let unit = max(0.6, h / 900)  // line widths/fonts scale with resolution
        func px(_ k: Keypoint) -> CGPoint { CGPoint(x: k.x * w, y: k.y * h) }
        func color(_ conf: Double) -> CGColor {
            conf >= 0.7 ? CGColor(red: 0.1, green: 0.9, blue: 0.2, alpha: 1)
                : (conf >= item.validConfidence ? CGColor(red: 1, green: 0.85, blue: 0, alpha: 1) : CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1))
        }
        func hline(_ y: Double, _ col: CGColor, dashed: Bool, label: String) {
            ctx.saveGState()
            ctx.setStrokeColor(col); ctx.setLineWidth(1.5 * unit)
            if dashed { ctx.setLineDash(phase: 0, lengths: [8 * unit, 6 * unit]) }
            ctx.move(to: CGPoint(x: 0, y: y * h)); ctx.addLine(to: CGPoint(x: w, y: y * h)); ctx.strokePath()
            ctx.restoreGState()
            text(ctx, label, x: w - 4 * unit, y: y * h + 3 * unit, size: 11 * unit, color: col, align: .right, background: false)
        }
        hline(item.baselineY, CGColor(red: 1, green: 1, blue: 1, alpha: 0.9), dashed: true, label: "standing baseline (hip)")
        if let y = item.kneeLineY { hline(y, CGColor(red: 0, green: 0.9, blue: 1, alpha: 1), dashed: false, label: "knee y (depth ref)") }
        if let y = item.hipLineY { hline(y, CGColor(red: 1, green: 0.3, blue: 0.9, alpha: 1), dashed: false, label: "hip y") }

        // Skeleton of the used side (raw detections), joints colored by confidence.
        let chain: [Keypoint?] = [item.shoulder, item.frame.hip, item.frame.knee, item.frame.ankle]
        ctx.setLineWidth(3 * unit)
        for (a, b) in zip(chain, chain.dropFirst()) {
            guard let a, let b else { continue }
            ctx.setStrokeColor(color(min(a.confidence, b.confidence)))
            ctx.move(to: px(a)); ctx.addLine(to: px(b)); ctx.strokePath()
        }
        for case let k? in chain {
            let r = 6 * unit
            let p = px(k)
            ctx.setFillColor(color(k.confidence))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(1 * unit)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }

        // Text block, top-left (y-up: top is h).
        var y = h - 6 * unit - 14 * unit
        for line in item.lines {
            text(ctx, line, x: 6 * unit, y: y, size: 14 * unit, color: CGColor(gray: 1, alpha: 1), align: .left, background: true)
            y -= 19 * unit
        }
        if let hole = item.holeLine {
            text(ctx, hole, x: 6 * unit, y: y, size: 14 * unit, color: CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 1), align: .left, background: true)
        }
    }

    private enum Align { case left, right }

    private static func text(_ ctx: CGContext, _ string: String, x: Double, y: Double, size: Double,
                             color: CGColor, align: Align, background: Bool) {
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let originX = align == .left ? x : x - width
        if background {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
            ctx.fill(CGRect(x: originX - 3, y: y - size * 0.3, width: width + 6, height: size * 1.4))
        }
        ctx.textPosition = CGPoint(x: originX, y: y)
        CTLineDraw(line, ctx)
    }

    // MARK: - index.html

    static func indexHTML(clipName: String, items: [Item], debug: DebugReport) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var h = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(esc(clipName)) debug</title>"
        h += "<style>body{font-family:-apple-system,sans-serif;margin:16px}figure{display:inline-block;margin:0 12px 16px 0;vertical-align:top;max-width:420px}"
        h += "img{width:100%;border:1px solid #888}figcaption{font:12px Menlo,monospace}.hole{color:#d00;font-weight:bold}</style></head><body>"
        h += "<h1>\(esc(clipName))</h1><p><a href=\"summary.txt\">summary.txt</a> &middot; <a href=\"frames.csv\">frames.csv</a> &middot; "
        h += "\(debug.trace.frames.count) frames, \(items.count) key frames</p>"
        if items.isEmpty { h += "<p>No key frames (no reps detected, or no PNGs could be rendered).</p>" }
        for item in items {
            let f = item.frame
            h += "<figure><a href=\"\(item.fileName)\"><img src=\"\(item.fileName)\" loading=\"lazy\"></a><figcaption>"
            h += String(format: "<b>%@</b> t=%.3fs frame %d<br>", esc(reasonName(item.keyFrame.reason)), item.keyFrame.time, item.keyFrame.frameIndex)
            h += esc(item.detail.replacingOccurrences(of: "HOLE: no usable measurement on this frame", with: ""))
            if f.isHole { h += "<br><span class=\"hole\">HOLE (no usable measurement)</span>" }
            h += "</figcaption></figure>\n"
        }
        return h + "</body></html>\n"
    }

    // MARK: - Names

    static func phaseName(_ p: FrameTrace.Phase) -> String {
        switch p { case .standing: "standing"; case .descent: "descent"; case .bottom: "bottom"; case .ascent: "ascent" }
    }

    static func reasonName(_ r: KeyFrameReason) -> String {
        switch r {
        case .standing: "standing"
        case .descentStart: "descentStart"
        case .bottom: "bottom"
        case .ascentEnd: "ascentEnd"
        case .hole: "hole"
        }
    }

    static func verdictName(_ v: DepthVerdict) -> String {
        switch v { case .pass: "pass"; case .fail: "fail"; case .uncertain: "uncertain" }
    }

    static func warningName(_ w: AnalysisWarning) -> String {
        switch w {
        case .frontViewSuspected: "frontViewSuspected"
        case .insufficientData: "insufficientData"
        case .lowOverallConfidence: "lowOverallConfidence"
        }
    }
}
