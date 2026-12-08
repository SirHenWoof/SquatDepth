import CoreGraphics
import Foundation
import ImageIO
import SquatCore
import Testing
@testable import SquatPipeline

/// Task 8: debug bundle shows the subject selection. FAILING FIRST (stubs: no chosen_track column, no
/// track table, DebugPalette is a constant).
///
/// CONTRACT
///  frames.csv   header = the 18 existing columns, then `trimmed` (T4) and `chosen_track` (20 columns, last). Each row: the
///               chosen track's id in the last field when `selection.autoChoice` has a detection on that
///               frame, otherwise an EMPTY last field (still 20 fields).
///  summary.txt  status line  `selection: chosen (track N of M tracks)` | `selection: ambiguous ...` |
///               `selection: none ...`
///               then `tracks: none` when there are no tracks, else a line `tracks:` followed by a header row
///               `  id  frames  validCoverage  squatMotion  score  eligible  chosen` and one row per track
///               (sorted by id), exactly 7 whitespace-separated tokens each:
///               id, frames (Int), validCoverage `%.2f`, squatMotion `%.3f`, score `%.3f`,
///               eligible `yes|no`, chosen `*` (the autoChoice track) or `-`.
///  PNGs         every track with a detection on the frame is drawn; the skeleton's joint markers
///               (shoulder, hip, knee, ankle) are filled with `DebugPalette.color(forTrack:chosen:)`; the id
///               label is drawn ABOVE the person's highest joint (never over hip/knee/ankle).
///               With an empty selection the old drawing (poseFrames in confidence colours) is kept.
@Suite("DebugWriter selection output", .avExclusive, .serialized)
struct DebugSelectionOutputTests {
    private let fps = 30.0
    private let n = 60
    private let aspect = 640.0 / 360.0

    private func k(_ x: Double, _ y: Double, _ c: Double = 0.9) -> Keypoint { Keypoint(x: x, y: y, confidence: c) }

    private func person(x: Double, hipY: Double) -> PersonDetection {
        PersonDetection(joints: [
            .leftShoulder: k(x, hipY + 0.25), .leftHip: k(x, hipY), .leftKnee: k(x + 0.04, 0.30), .leftAnkle: k(x, 0.08),
        ])
    }

    private func squatterHipY(_ i: Int) -> Double {
        let t = Double(i) / fps
        let phase = min(max((t - 0.5) / 1.0, 0), 1)
        return 0.55 - 0.27 * sin(phase * .pi)
    }

    /// Track 0: static bystander (gap at frames 10..<20). Track 1: squatter (chosen). Track 2: brief extra.
    private func selection(choice: TrackID?, status: SubjectSelection.Status = .chosen) -> SubjectSelection {
        var bystander: [Int: PersonDetection] = [:]
        var squatter: [Int: PersonDetection] = [:]
        var extra: [Int: PersonDetection] = [:]
        for i in 0..<n {
            if !(10..<20).contains(i) { bystander[i] = person(x: 0.18, hipY: 0.50) }
            if !(40..<45).contains(i) { squatter[i] = person(x: 0.62, hipY: squatterHipY(i)) }
            if (5..<25).contains(i) { extra[i] = person(x: 0.88, hipY: 0.45) }
        }
        let tracks = [
            SubjectTrack(id: 0, detections: bystander, boxes: [:]),
            SubjectTrack(id: 1, detections: squatter, boxes: [:]),
            SubjectTrack(id: 2, detections: extra, boxes: [:]),
        ]
        let scores: [TrackID: TrackScore] = [
            0: TrackScore(frames: bystander.count, validCoverage: 0.83, squatMotion: 0.04, score: 0.041, eligible: true),
            1: TrackScore(frames: squatter.count, validCoverage: 0.92, squatMotion: 1.375, score: 1.402, eligible: true),
            2: TrackScore(frames: extra.count, validCoverage: 0.33, squatMotion: 0, score: 0.1, eligible: false),
        ]
        return SubjectSelection(tracks: tracks, scores: scores, autoChoice: choice, status: status, imageAspectRatio: aspect)
    }

    private func debugReport(_ sel: SubjectSelection, selectionOverride: SubjectSelection? = nil) -> DebugReport {
        let chosen = sel.tracks.first { $0.id == sel.autoChoice }
        let poses = (0..<n).map { PoseFrame(time: Double($0) / fps, keypoints: chosen?.detections[$0]?.joints ?? [:]) }
        let analyzer = SquatAnalyzer()
        let (result, trace) = analyzer.analyzeWithTrace(frames: poses, imageAspectRatio: aspect)
        return DebugReport(
            report: PipelineReport(analysis: result, diagnostics: PipelineDiagnostics(
                frameCount: n, framesWithLegDetected: n, detectionRate: 1, originalStartTime: 0, processingTime: 0)),
            trace: trace, poseFrames: poses, imageAspectRatio: aspect, configuration: analyzer.configuration, selection: selectionOverride ?? sel)
    }

    private struct Bundle {
        var out: DebugWriter.Output
        var dir: URL
    }

    private func write(_ debug: DebugReport, samples: Int = 0) async throws -> Bundle {
        let video = try await TestVideoWriter.constantFPS(fps: fps, frameCount: n)
        defer { try? FileManager.default.removeItem(at: video) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("debugsel-\(UUID().uuidString)", isDirectory: true)
        let out = try await DebugWriter.write(debug, clipName: "clip", videoURL: video, outputDirectory: dir, sampleCount: samples)
        return Bundle(out: out, dir: dir)
    }

    private func csvRows(_ url: URL) throws -> [[String]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    private let oldHeader = ("index,time,hip_x,hip_y,hip_conf,knee_x,knee_y,knee_conf,ankle_x,ankle_y,ankle_conf,"
        + "smooth_hip_y,smooth_knee_y,smooth_ankle_y,depthD,isHole,phase,repIndex").split(separator: ",").map(String.init)

    // MARK: palette

    @Test func nonChosenColoursAreDistinctAndSeparableForTheFirstTwelveTracks() {
        let colors = (0..<12).map { DebugPalette.color(forTrack: $0, chosen: false) }
        for i in 0..<12 {
            for j in (i + 1)..<12 {
                let d = max(abs(colors[i].r - colors[j].r), abs(colors[i].g - colors[j].g), abs(colors[i].b - colors[j].b))
                #expect(d > 0.1, "tracks \(i) and \(j) need visibly different colours")
            }
        }
        #expect(DebugPalette.size >= 12)
    }

    @Test func chosenColourDiffersFromEveryOtherTrackColour() {
        for chosen in 0..<14 {
            let c = DebugPalette.color(forTrack: chosen, chosen: true)
            for other in 0..<14 {
                let o = DebugPalette.color(forTrack: other, chosen: false)
                let d = max(abs(c.r - o.r), abs(c.g - o.g), abs(c.b - o.b))
                #expect(d > 0.1, "chosen \(chosen) vs non-chosen \(other)")
            }
        }
    }

    @Test func colourComponentsAreValidAndIdsBeyondThePaletteCycle() {
        for id in 0..<30 {
            for chosen in [false, true] {
                let c = DebugPalette.color(forTrack: id, chosen: chosen)
                #expect((0...1).contains(c.r) && (0...1).contains(c.g) && (0...1).contains(c.b))
            }
            #expect(DebugPalette.color(forTrack: id, chosen: false)
                    == DebugPalette.color(forTrack: id % DebugPalette.size, chosen: false))
        }
        #expect(DebugPalette.color(forTrack: 3, chosen: false) == DebugPalette.color(forTrack: 3, chosen: false), "deterministic")
    }

    @Test func chosenTrackIsDrawnThickerAndWidthsScaleWithHeight() {
        for h in [360.0, 1280.0] {
            #expect(DebugPalette.lineWidth(chosen: true, imageHeight: h) > DebugPalette.lineWidth(chosen: false, imageHeight: h))
            #expect(DebugPalette.lineWidth(chosen: false, imageHeight: h) >= 1)
        }
        #expect(DebugPalette.lineWidth(chosen: true, imageHeight: 1280) > DebugPalette.lineWidth(chosen: true, imageHeight: 360))
    }

    // MARK: frames.csv

    @Test func csvAppendsChosenTrackColumnAndKeepsTheFirstEighteenUnchanged() async throws {
        let sel = selection(choice: 1)
        let with = try await write(debugReport(sel))
        defer { try? FileManager.default.removeItem(at: with.dir) }
        let without = try await write(debugReport(sel, selectionOverride: .empty))
        defer { try? FileManager.default.removeItem(at: without.dir) }
        let rows = try csvRows(with.out.csv)
        try #require(rows.count == n + 1)
        #expect(rows[0].count == 20)  // T4 inserts `trimmed` before chosen_track
        #expect(Array(rows[0].prefix(18)) == oldHeader, "existing column order is unchanged")
        #expect(rows[0].last == "chosen_track")
        for (i, row) in rows.dropFirst().enumerated() {
            #expect(row.count == 20, "row \(i)")
            let expected = (40..<45).contains(i) ? "" : "1"
            let got = row.count > 19 ? row[19] : "<missing>"
            #expect(got == expected, "frame \(i) chosen_track")
        }
        // Same analysis input except the chosen frames: columns 0..<18 byte-identical to a no-selection run
        // of the same pose frames.
        let base = try csvRows(without.out.csv)
        #expect(base.count == rows.count)
        for (a, b) in zip(rows, base) { #expect(Array(a.prefix(18)) == Array(b.prefix(18))) }
        #expect(base.dropFirst().allSatisfy { $0.count == 20 && $0[19].isEmpty })
    }

    @Test func csvChosenTrackIsEmptyEverywhereWhenNothingWasChosen() async throws {
        let b = try await write(debugReport(selection(choice: nil, status: .ambiguous)))
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let rows = try csvRows(b.out.csv)
        try #require(rows.count == n + 1)
        #expect(rows[0].last == "chosen_track" && rows[0].count == 20)
        #expect(rows.dropFirst().allSatisfy { $0.count == 20 && $0[19].isEmpty })
    }

    @Test func csvWritesTheChosenTracksIdWhateverItIs() async throws {
        let b = try await write(debugReport(selection(choice: 0)))  // bystander chosen (e.g. user override)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let rows = try csvRows(b.out.csv).dropFirst()
        for (i, row) in rows.enumerated() { #expect(row.last == ((10..<20).contains(i) ? "" : "0"), "frame \(i)") }
    }

    // MARK: summary.txt

    private func summaryLines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func summaryHasStatusLineAndTrackTable() async throws {
        let b = try await write(debugReport(selection(choice: 1)))
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let lines = try summaryLines(b.out.summary)
        let status = try #require(lines.first { $0.hasPrefix("selection:") })
        #expect(status.hasPrefix("selection: chosen") && status.contains("track 1") && status.contains("3 tracks"), "\(status)")
        let headerTokens = ["id", "frames", "validCoverage", "squatMotion", "score", "eligible", "chosen"]
        let header = try #require(lines.firstIndex { (line: String) -> Bool in
            let t: [String] = line.split(separator: " ").map(String.init)
            return t == headerTokens
        })
        #expect(lines[..<header].contains("tracks:"))
        let rows = lines[(header + 1)...].prefix(3).map { $0.split(separator: " ").map(String.init) }
        try #require(rows.count == 3 && rows.allSatisfy { $0.count == 7 }, "rows: \(rows)")
        #expect(rows.map { $0[0] } == ["0", "1", "2"])
        #expect(rows.map { $0[1] } == ["50", "55", "20"])
        #expect(rows.map { $0[2] } == ["0.83", "0.92", "0.33"])
        #expect(rows.map { $0[3] } == ["0.040", "1.375", "0.000"])
        #expect(rows.map { $0[4] } == ["0.041", "1.402", "0.100"])
        #expect(rows.map { $0[5] } == ["yes", "yes", "no"])
        #expect(rows.map { $0[6] } == ["-", "*", "-"])
        // Pre-existing summary content is still there.
        for needle in ["thighLength:", "baselineY:", "minExcursion:", "reps:", "warnings:"] {
            #expect(lines.contains { $0.hasPrefix(needle) }, "missing \(needle)")
        }
    }

    @Test func summaryReportsAmbiguousWithNoChosenMarker() async throws {
        let b = try await write(debugReport(selection(choice: nil, status: .ambiguous)))
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let lines = try summaryLines(b.out.summary)
        let status = try #require(lines.first { $0.hasPrefix("selection:") })
        #expect(status.hasPrefix("selection: ambiguous"), "\(status)")
        var rows: [[String]] = []
        for line in lines {
            let t: [String] = line.split(separator: " ").map(String.init)
            if t.count == 7, Int(t[0]) != nil, t[6] == "*" || t[6] == "-" { rows.append(t) }
        }
        #expect(rows.count == 3 && rows.allSatisfy { $0[6] == "-" })
    }

    @Test func summaryWithNoSelectionStillWritesEverything() async throws {
        let b = try await write(debugReport(.empty), samples: 3)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let lines = try summaryLines(b.out.summary)
        let status = try #require(lines.first { $0.hasPrefix("selection:") })
        #expect(status.hasPrefix("selection: none"), "\(status)")
        #expect(lines.contains("tracks: none"))
        let rows = try csvRows(b.out.csv)
        #expect(rows.count == n + 1 && rows.allSatisfy { $0.count == 20 })
        #expect(FileManager.default.fileExists(atPath: b.out.index.path))
        #expect(b.out.samplePNGs.count == 3)
        for url in b.out.samplePNGs { _ = try Pixels(url) }
    }

    // MARK: PNGs

    private struct Pixels {
        var width: Int, height: Int, data: [UInt8]
        init(_ url: URL) throws {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.fileReadCorruptFile) }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            width = img.width; height = img.height
            data = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: img.width * img.height * 4))
        }
        /// Normalized y-up point to RGB 0...1.
        func rgb(x: Double, y: Double) -> DebugColor {
            let col = min(max(Int(x * Double(width)), 0), width - 1)
            let row = min(max(Int((1 - y) * Double(height)), 0), height - 1)
            let o = (row * width + col) * 4
            return DebugColor(r: Double(data[o]) / 255, g: Double(data[o + 1]) / 255, b: Double(data[o + 2]) / 255)
        }
    }

    private func close(_ a: DebugColor, _ b: DebugColor) -> Bool {
        max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) < 0.05
    }

    private func frameIndex(of url: URL) -> Int? {
        let name = url.lastPathComponent
        guard let r = name.range(of: "_f[0-9]{4,}", options: .regularExpression) else { return nil }
        return Int(name[r].dropFirst(2))
    }

    private func expectAllTracksDrawn(_ url: URL, sel: SubjectSelection) throws {
        let px = try Pixels(url)
        #expect(px.width == 640 && px.height == 360)
        let f = try #require(frameIndex(of: url))
        var checked = 0
        for track in sel.tracks {
            guard let det = track.detections[f] else { continue }
            let want = DebugPalette.color(forTrack: track.id, chosen: track.id == sel.autoChoice)
            for joint in [Joint.leftShoulder, .leftHip, .leftKnee, .leftAnkle] {
                let p = try #require(det.joints[joint])
                #expect(close(px.rgb(x: p.x, y: p.y), want), "\(url.lastPathComponent): track \(track.id) \(joint) marker colour")
                checked += 1
            }
        }
        #expect(checked >= 4)
    }

    @Test func samplePNGsDrawEveryCandidateTrackInItsOwnColour() async throws {
        let sel = selection(choice: 1)
        let b = try await write(debugReport(sel), samples: 6)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        try #require(b.out.samplePNGs.count == 6)
        var framesWithAllThree = 0
        for url in b.out.samplePNGs {
            try expectAllTracksDrawn(url, sel: sel)
            if let f = frameIndex(of: url), sel.tracks.allSatisfy({ $0.detections[f] != nil }) { framesWithAllThree += 1 }
        }
        #expect(framesWithAllThree >= 1, "at least one sample must show all three tracks at once")
    }

    @Test func keyFramePNGsDrawEveryCandidateTrackInItsOwnColour() async throws {
        let sel = selection(choice: 1)
        let debug = debugReport(sel)
        try #require(!debug.trace.keyFrames().isEmpty, "the squatter must produce key frames")
        let b = try await write(debug)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        try #require(!b.out.keyFramePNGs.isEmpty)
        for url in b.out.keyFramePNGs { try expectAllTracksDrawn(url, sel: sel) }
    }

    @Test func choosingADifferentTrackSwapsWhichMarkersUseTheHighlight() async throws {
        let sel = selection(choice: 0)
        let b = try await write(debugReport(sel), samples: 4)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        try #require(b.out.samplePNGs.count == 4)
        for url in b.out.samplePNGs { try expectAllTracksDrawn(url, sel: sel) }
    }

    @Test func ambiguousSelectionStillDrawsAllTracksWithNoHighlight() async throws {
        let sel = selection(choice: nil, status: .ambiguous)
        let b = try await write(debugReport(sel), samples: 4)
        defer { try? FileManager.default.removeItem(at: b.dir) }
        try #require(b.out.samplePNGs.count == 4)
        for url in b.out.samplePNGs { try expectAllTracksDrawn(url, sel: sel) }
    }
}

private extension SubjectSelection {
    /// Same frames, no selection info (autoChoice nil, no tracks).
    func withoutAnything() -> SubjectSelection { .empty }
}
