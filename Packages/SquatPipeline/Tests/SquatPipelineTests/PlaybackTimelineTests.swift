import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore
import SquatCore
import Testing
@testable import SquatPipeline

// Milestone 4 (T1): MEASUREMENT tests of the AVFoundation behaviour the playback overlay relies on (plan D9,
// facts 5 and 8). `measured...` tests pin what AVFoundation actually does today (macOS 15+ toolchain used by
// swift test). The measurements in (a) are why D9's leading hold was DROPPED: inside an empty leading edit the
// player shows no image and the reader's sample at 0.0 is black, so the overlay draws nothing there.
//  (a) a clip whose first sample is at 1.5 s: what is shown during 0..1.5 s, and what the reader emits there;
//  (b) VideoProcessor kept times + originalStartTime == the asset's sample PTS from an independent reader,
//      and the image at (kept time + originalStartTime) is the frame the processor analysed;
//  (c) the upright aspect from naturalSize + preferredTransform == VideoProcessingResult.imageAspectRatio (0.5%);
//  (d) (b) and (c) for HLG/HEVC clips (TestHDRVideoWriter always starts at 0: no leading-gap HDR case).

// MARK: - Frame-index marker clips

/// Writes H.264 clips whose frame k is identifiable: left half grey `level(k % 7)`, right half grey
/// `level(k / 7)` (up to 49 frames). TestVideoWriter's frames are all identical, so it cannot tell frames apart.
/// Levels start at 40 so a black frame is never mistaken for a marker.
private enum Marker {
    static func level(_ digit: Int) -> Int { 40 + 30 * digit }  // 40, 70, ..., 220

    static func digit(_ grey: Int) -> Int? {
        let d = Int((Double(grey - 40) / 30).rounded())
        return (0..<7).contains(d) && abs(level(d) - grey) <= 13 ? d : nil
    }

    /// Frame index from the two half greys; nil for anything that is not a marker frame (e.g. black).
    static func decode(_ g: (left: Int, right: Int)) -> Int? {
        guard let a = digit(g.left), let b = digit(g.right) else { return nil }
        return a + 7 * b
    }

    /// - Parameters:
    ///   - timestamps: sample PTS in seconds (at most 49).
    ///   - sessionStart: `startSession(atSourceTime:)`; 0 (TestVideoWriter's choice) leaves an empty leading
    ///     edit when the first sample is later.
    static func write(timestamps: [Double], sessionStart: Double = 0, width: Int = 320, height: Int = 180) async throws -> URL {
        precondition(timestamps.count <= 49)
        let url = TestVideoWriter.temporaryURL(ext: "mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw TestVideoWriter.WriterError.failed("cannot add input") }
        writer.add(input)
        guard writer.startWriting() else { throw TestVideoWriter.WriterError.failed("startWriting \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: CMTime(seconds: sessionStart, preferredTimescale: 60_000))
        for (k, ts) in timestamps.enumerated() {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw TestVideoWriter.WriterError.failed("writer \(String(describing: writer.error))") }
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
            fill(buffer, left: UInt8(level(k % 7)), right: UInt8(level(k / 7)))
            guard adaptor.append(buffer, withPresentationTime: CMTime(seconds: ts, preferredTimescale: 60_000)) else {
                throw TestVideoWriter.WriterError.failed("append \(String(describing: writer.error))")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw TestVideoWriter.WriterError.failed("finish \(String(describing: writer.error))") }
        return url
    }

    private static func fill(_ buffer: CVPixelBuffer, left: UInt8, right: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            memset(row, Int32(left), (w / 2) * 4)  // B=G=R=A: grey (alpha unused by H.264)
            memset(row.advanced(by: (w / 2) * 4), Int32(right), (w - w / 2) * 4)
        }
    }

    /// Green channel at the centres of the left and right halves of a BGRA buffer.
    static func greys(_ buffer: CVPixelBuffer) -> (left: Int, right: Int) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        func g(_ x: Int) -> Int { Int((TestVideoWriter.pixel(buffer, x: x, y: h / 2) >> 8) & 0xFF) }
        return (g(w / 4), g(w * 3 / 4))
    }

    /// Same for a CGImage, drawn in its own colour space when possible (no colour conversion of the greys).
    static func greys(_ image: CGImage) throws -> (left: Int, right: Int) {
        let w = image.width, h = image.height
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let made = own.flatMap { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: $0, bitmapInfo: info) }
        let ctx = try #require(made ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb, bitmapInfo: info))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let base = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        func g(_ x: Int) -> Int { Int(base[(h / 2) * ctx.bytesPerRow + x * 4 + 1]) }  // BGRA little-endian: G at +1
        return (g(w / 4), g(w * 3 / 4))
    }
}

/// D9's seek rule: microsecond precision, rounded UP, so the seek never lands before the frame's PTS.
private func seekTime(_ seconds: Double) -> CMTime {
    CMTime(value: Int64((seconds * 1_000_000).rounded(.up)), timescale: 1_000_000)
}

private func isBlack(_ g: (left: Int, right: Int)) -> Bool { g.left <= 8 && g.right <= 8 }

// MARK: - Independent readers

private struct Sample: Sendable { var pts: Double; var greys: (left: Int, right: Int) }

/// Every sample PTS (seconds) from a plain AVAssetReader pass (no VideoProcessor), with marker greys.
private func referenceSamples(_ url: URL, hdr: Bool = false) async throws -> [Sample] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    if hdr {
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(out)
    #expect(reader.startReading())
    var samples: [Sample] = []
    while let sb = out.copyNextSampleBuffer() {
        guard let image = CMSampleBufferGetImageBuffer(sb) else { continue }  // marker-only samples carry no image
        samples.append(Sample(pts: CMSampleBufferGetPresentationTimeStamp(sb).seconds, greys: Marker.greys(image)))
    }
    return samples
}

private struct KeptFrame: Sendable { var time: Double; var greys: (left: Int, right: Int) }

private func processed(_ url: URL) async throws -> (result: VideoProcessingResult, frames: [KeptFrame]) {
    let seen = Recorder<KeptFrame>()
    let result = try await VideoProcessor().process(url: url) { f in
        seen.append(KeptFrame(time: f.time, greys: Marker.greys(f.pixelBuffer)))
        return [:]
    }
    return (result, seen.all)
}

private func zeroToleranceGenerator(_ url: URL) -> AVAssetImageGenerator {
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    g.appliesPreferredTrackTransform = true
    g.requestedTimeToleranceBefore = .zero
    g.requestedTimeToleranceAfter = .zero
    return g
}

/// Marker shown by the system decoder at `time` (zero tolerance) and the generator's actual time.
private func shown(_ g: AVAssetImageGenerator, at time: CMTime) async throws -> (marker: Int?, greys: (left: Int, right: Int), actual: Double) {
    let (image, actual) = try await g.image(at: time)
    let greys = try Marker.greys(image)
    return (Marker.decode(greys), greys, actual.seconds)
}

/// Upright display aspect (width / height) from the track's naturalSize and preferredTransform, the way the
/// overlay will compute it (SquatUI's uprightAspect(naturalSize:transform:) is expected to match this).
private func uprightAspect(naturalSize: CGSize, transform: CGAffineTransform) -> Double {
    let r = CGRect(origin: .zero, size: naturalSize).applying(transform)
    return Double(abs(r.width)) / Double(abs(r.height))
}

private func trackGeometry(_ url: URL) async throws -> (naturalSize: CGSize, transform: CGAffineTransform) {
    let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
    return (size, transform)
}

private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

// MARK: - (a) leading gap

@Suite("Playback timeline: leading gap (no D9 hold)", .avExclusive, .timeLimit(.minutes(2)))
struct PlaybackLeadingGapTests {
    private static let fps = 30.0
    private static let count = 6
    private static let start = 1.5
    private static var pts: [Double] { (0..<count).map { start + Double($0) / fps } }
    private static let gapTimes = [0.0, 0.75, 1.49]

    @Test func measuredLeadingReaderSampleIsBlack() async throws {
        let url = try await Marker.write(timestamps: Self.pts)
        defer { remove(url) }
        let ref = try await referenceSamples(url)
        print("PlaybackTimeline measured [leading gap]: reader PTS \(ref.map(\.pts)) greys \(ref.map(\.greys))")
        try #require(ref.count == Self.count + 1, "reader emits one extra sample for the empty edit")
        #expect(ref[0].pts == 0)
        #expect(isBlack(ref[0].greys), "leading sample is black, got \(ref[0].greys)")
        for (k, s) in ref.dropFirst().enumerated() {
            #expect(abs(s.pts - Self.pts[k]) < 1e-6)
            #expect(Marker.decode(s.greys) == k)
        }
        // VideoProcessor keeps it: times [0, 1.5, 1.533, ...], offset 0, frame 0 black.
        let (result, frames) = try await processed(url)
        #expect(result.originalStartTime == 0)
        #expect(result.poseFrames.map(\.time).first == 0)
        #expect(result.poseFrames.count == Self.count + 1)
        #expect(frames.first.map { isBlack($0.greys) } == true)
        #expect(frames.dropFirst().map { Marker.decode($0.greys) } == (0..<Self.count).map { Optional($0) })
        // The stock quadrant clip agrees: all four quadrants black at 0.0, upright colours from 1.5 s.
        let quad = try await TestVideoWriter.constantFPS(fps: Self.fps, frameCount: 6, startTime: Self.start)
        defer { remove(quad) }
        let seen = Recorder<[UInt32]>()
        _ = try await VideoProcessor().process(url: quad) { f in seen.append(TestVideoWriter.displayQuadrantPixels(f.pixelBuffer)); return [:] }
        let q = seen.all
        try #require(q.count == 7)
        #expect(q[0].allSatisfy { TestVideoWriter.isClose($0, 0xFF00_0000, tolerance: 8) }, "quadrant clip leading frame \(q[0].map { String($0, radix: 16) })")
        for (got, want) in zip(q[1], TestVideoWriter.expectedDisplayQuadrants) { #expect(TestVideoWriter.isClose(got, want)) }
    }

    @Test func measuredGeneratorCannotDecodeInsideTheEmptyEdit() async throws {
        let url = try await Marker.write(timestamps: Self.pts)
        defer { remove(url) }
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let segments = try await track.load(.segments)
        try #require(segments.count == 2)
        #expect(segments[0].isEmpty && abs(segments[0].timeMapping.target.duration.seconds - Self.start) < 1e-6)
        let g = zeroToleranceGenerator(url)
        for t in Self.gapTimes {
            await #expect(throws: (any Error).self, "generator inside the empty edit at \(t) s") {
                _ = try await g.image(at: seekTime(t))
            }
        }
        // From the first sample on, the frame at or before the time is shown, never the next one.
        #expect(try await shown(g, at: seekTime(Self.start)).marker == 0)
        #expect(try await shown(g, at: seekTime(Self.start + 0.5 / Self.fps)).marker == 0)
        #expect(try await shown(g, at: seekTime(Self.start + 1 / Self.fps - 1e-4)).marker == 0)
        #expect(try await shown(g, at: seekTime(Self.start + 1 / Self.fps)).marker == 1)
    }

    @Test func measuredPlayerOutputHasNoImageInsideTheEmptyEdit() async throws {
        // A real AVPlayer, zero-tolerance seeks, frames pulled with AVPlayerItemVideoOutput.
        let url = try await Marker.write(timestamps: Self.pts)
        defer { remove(url) }
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        for _ in 0..<300 where item.status != .readyToPlay { try await Task.sleep(for: .milliseconds(10)) }
        try #require(item.status == .readyToPlay)
        func frame(at t: Double) async throws -> Int?? {
            let time = seekTime(t)
            _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            for _ in 0..<50 {
                if let pb = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) { return .some(Marker.decode(Marker.greys(pb))) }
                try await Task.sleep(for: .milliseconds(10))
            }
            return .none  // no image at all
        }
        for t in Self.gapTimes {
            let f = try await frame(at: t)
            print("PlaybackTimeline measured [player output] at \(t): \(String(describing: f))")
            #expect(f == nil, "player output inside the empty edit at \(t) s: \(String(describing: f))")
        }
        // Control: from the first sample on the output delivers the right frame.
        #expect(try await frame(at: Self.start) == .some(0))
        #expect(try await frame(at: Self.start + 1 / Self.fps) == .some(1))
    }
}

// MARK: - (b) timeline identity

@Suite("Playback timeline: kept times + offset == asset PTS", .avExclusive, .timeLimit(.minutes(3)))
struct PlaybackTimeIdentityTests {
    enum Clip: String, CaseIterable, Sendable {
        case startAtZero, leadingGap, sessionStartsAtFirstSample, variableRate, sixtyFPS

        var timestamps: [Double] {
            switch self {
            case .startAtZero: (0..<12).map { Double($0) / 30 }
            case .leadingGap, .sessionStartsAtFirstSample: (0..<12).map { 1.5 + Double($0) / 30 }
            case .variableRate: [0, 0.04, 0.10, 0.25, 0.29, 0.50, 0.90, 1.00, 1.40, 1.45, 2.30]
            case .sixtyFPS: (0..<24).map { Double($0) / 60 }
            }
        }
        /// `.sessionStartsAtFirstSample` is the only one whose session starts at its first sample (no empty edit).
        var sessionStart: Double { self == .sessionStartsAtFirstSample ? 1.5 : 0 }
    }

    @Test(arguments: Clip.allCases)
    func keptTimesPlusOriginalStartAreSamplePTS(clip: Clip) async throws {
        let url = try await Marker.write(timestamps: clip.timestamps, sessionStart: clip.sessionStart)
        defer { remove(url) }
        let ref = try await referenceSamples(url)
        let (result, frames) = try await processed(url)
        let restored = result.poseFrames.map { $0.time + result.originalStartTime }
        print("PlaybackTimeline measured [\(clip)]: reader PTS \(ref.map(\.pts)) originalStartTime \(result.originalStartTime)")
        #expect(abs(result.originalStartTime - (ref.first?.pts ?? .nan)) < 1e-9, "originalStartTime must be the first reader PTS")
        if clip == .sixtyFPS {
            // Thinned: every kept time is a sample PTS, about every second one.
            for t in restored { #expect(ref.contains { abs($0.pts - t) < 1e-9 }, "kept \(t) is not a sample PTS") }
            #expect((11...13).contains(restored.count))
        } else {
            #expect(restored.count == ref.count, "every sample must be kept: \(restored.count) vs \(ref.count)")
            for (a, b) in zip(restored, ref.map(\.pts)) { #expect(abs(a - b) < 1e-9, "kept+offset \(a) != PTS \(b)") }
        }
        // The processor's frame k is the image the reader produced at that PTS.
        for (f, t) in zip(frames, restored) {
            let r = try #require(ref.first { abs($0.pts - t) < 1e-9 })
            #expect(Marker.decode(f.greys) == Marker.decode(r.greys) && isBlack(f.greys) == isBlack(r.greys),
                    "frame at \(t): processor \(f.greys) vs reader \(r.greys)")
        }
    }

    @Test(arguments: Clip.allCases)
    func playerImageAtKeptTimePlusOffsetIsTheAnalysedFrame(clip: Clip) async throws {
        // The overlay's mapping: player time = analysed time + originalStartTime, seeked with D9's rounded-up
        // microsecond time. The system decoder (zero tolerance) must show the very frame the processor analysed.
        // The only frame with no image is the black empty-edit frame of the leading-gap clip.
        let url = try await Marker.write(timestamps: clip.timestamps, sessionStart: clip.sessionStart)
        defer { remove(url) }
        let (result, frames) = try await processed(url)
        let g = zeroToleranceGenerator(url)
        var mismatches: [String] = [], undecodable: [Double] = []
        for f in frames {
            let t = f.time + result.originalStartTime
            do {
                let s = try await shown(g, at: seekTime(t))
                if s.marker != Marker.decode(f.greys) || s.marker == nil {
                    mismatches.append("t=\(t): shown \(s.greys) (actual \(s.actual)) analysed \(f.greys)")
                }
            } catch {
                undecodable.append(t)
                #expect(isBlack(f.greys), "only the black empty-edit frame may lack a player image; t=\(t)")
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches)")
        #expect(undecodable == (clip == .leadingGap ? [0.0] : []), "frames with no player image: \(undecodable)")
    }

    @Test func measuredNaiveSecondsConversionCanLandOneTickBeforeTheFrame() async throws {
        // Why D9 rounds seeks UP: CMTime(seconds:preferredTimescale:) truncates, so 22/30 s at timescale 600000
        // becomes 439999 ticks, before the sample at 440000, and a zero-tolerance decode shows frame 21.
        let t = 22.0 / 30
        let naive = CMTime(seconds: t, preferredTimescale: 600_000)
        print("PlaybackTimeline measured: CMTime(seconds: 22/30, preferredTimescale: 600000).value = \(naive.value)")
        #expect(naive.value < 440_000)
        #expect(seekTime(t).seconds >= t && seekTime(t).seconds < t + 1e-5)
        let url = try await Marker.write(timestamps: (0..<24).map { Double($0) / 30 })
        defer { remove(url) }
        let g = zeroToleranceGenerator(url)
        #expect(try await shown(g, at: naive).marker == 21)
        #expect(try await shown(g, at: seekTime(t)).marker == 22)
    }

    @Test func measuredSessionStartedAtFirstSampleHasNoOffset() async throws {
        // Fact 5's "nonzero originalStartTime" branch could NOT be produced: with startSession(atSourceTime: 1.5)
        // and the first sample at 1.5 s, the movie timeline starts at that sample (reader PTS 0, no empty edit).
        let url = try await Marker.write(timestamps: Clip.sessionStartsAtFirstSample.timestamps, sessionStart: 1.5)
        defer { remove(url) }
        let ref = try await referenceSamples(url)
        let (result, frames) = try await processed(url)
        #expect(ref.first?.pts == 0)
        #expect(result.originalStartTime == 0)
        #expect(frames.map { Marker.decode($0.greys) } == (0..<12).map { Optional($0) })
        for (k, f) in frames.enumerated() { #expect(abs(f.time - Double(k) / 30) < 1e-6) }
    }
}

// MARK: - (c) upright aspect

@Suite("Playback timeline: upright aspect", .avExclusive, .timeLimit(.minutes(2)))
struct PlaybackAspectTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var width: Int, height: Int, rotation: Int
        var testDescription: String { "\(width)x\(height)@\(rotation)" }
    }

    static let cases: [Case] = [0, 90, 180, 270].flatMap { r in
        [Case(width: 640, height: 360, rotation: r), Case(width: 1918, height: 1078, rotation: r)]
    } + [Case(width: 3840, height: 2160, rotation: 90), Case(width: 480, height: 320, rotation: 270)]

    private func check(url: URL, label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let geo = try await trackGeometry(url)
        let expected = uprightAspect(naturalSize: geo.naturalSize, transform: geo.transform)
        let result = try await VideoProcessor().process(url: url) { _ in [:] }
        let rel = abs(expected - result.imageAspectRatio) / result.imageAspectRatio
        print("PlaybackTimeline measured [\(label)]: naturalSize \(geo.naturalSize) transform \(geo.transform) upright \(expected) processor \(result.imageAspectRatio) rel \(rel)")
        #expect(rel <= 0.005, "\(label): upright \(expected) vs imageAspectRatio \(result.imageAspectRatio)", sourceLocation: sourceLocation)
    }

    @Test(arguments: cases)
    func sdr(c: Case) async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 3, width: c.width, height: c.height, rotationDegrees: c.rotation)
        defer { remove(url) }
        try await check(url: url, label: "SDR \(c.testDescription)")
    }

    @Test func iPhonePortrait() async throws {
        let url = try await TestVideoWriter.portrait(frameCount: 3)
        defer { remove(url) }
        try await check(url: url, label: "SDR portrait()")
    }

    @Test func leadingGapClip() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 3, rotationDegrees: 90, startTime: 1.5)
        defer { remove(url) }
        try await check(url: url, label: "SDR 90 with 1.5 s leading gap")
    }
}

// MARK: - (d) HDR

@Suite("Playback timeline: HDR (HLG HEVC)", .avExclusive, .timeLimit(.minutes(3)))
struct PlaybackHDRTests {
    @Test(arguments: [0, 90, 180, 270])
    func keptTimesAndUprightAspect(rotation: Int) async throws {
        let url = try await TestHDRVideoWriter.write(width: 640, height: 360, frameCount: 8, rotationDegrees: rotation)
        defer { remove(url) }
        let ref = try await referenceSamples(url, hdr: true)
        let geo = try await trackGeometry(url)
        let expected = uprightAspect(naturalSize: geo.naturalSize, transform: geo.transform)
        let result = try await VideoProcessor().process(url: url) { _ in [:] }
        let restored = result.poseFrames.map { $0.time + result.originalStartTime }
        print("PlaybackTimeline measured [HDR \(rotation)]: reader PTS \(ref.map(\.pts)) originalStartTime \(result.originalStartTime) upright \(expected) processor \(result.imageAspectRatio)")
        #expect(abs(result.originalStartTime - (ref.first?.pts ?? .nan)) < 1e-9)
        #expect(restored.count == ref.count)
        for (a, b) in zip(restored, ref.map(\.pts)) { #expect(abs(a - b) < 1e-9, "HDR \(rotation): \(a) != \(b)") }
        #expect(abs(expected - result.imageAspectRatio) / result.imageAspectRatio <= 0.005,
                "HDR \(rotation): upright \(expected) vs imageAspectRatio \(result.imageAspectRatio)")
    }

    @Test func oddSizeRotated() async throws {
        let url = try await TestHDRVideoWriter.write(width: 1918, height: 1078, frameCount: 3, rotationDegrees: 90)
        defer { remove(url) }
        let geo = try await trackGeometry(url)
        let expected = uprightAspect(naturalSize: geo.naturalSize, transform: geo.transform)
        let result = try await VideoProcessor().process(url: url) { _ in [:] }
        print("PlaybackTimeline measured [HDR 1918x1078@90]: upright \(expected) processor \(result.imageAspectRatio)")
        #expect(abs(expected - result.imageAspectRatio) / result.imageAspectRatio <= 0.005)
    }
}
