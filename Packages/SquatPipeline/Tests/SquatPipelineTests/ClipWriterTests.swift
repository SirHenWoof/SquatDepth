import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import SquatPipeline

// C6: ClipWriter (AVAssetWriter wrapper for recorded sets).
//
// Pinned decisions (see the contract comment in Sources/SquatPipeline/Capture/ClipWriter.swift):
// - HEVC only (D8), NO H.264 fallback. On a machine without an HEVC encoder these suites are SKIPPED
//   (every iOS 18 device and every Apple-silicon Mac encodes HEVC, so the fallback would be dead code).
// - One video track, no audio (D3), QuickTime container.
// - preferredTransform == the iPhone-style display transform for the rotation (TestVideoWriter.transform).
// - The session starts at the first appended buffer's PTS: a clip whose first frame is stamped at
//   host time 1000 s plays from 0 with that frame first (no empty leading edit / black frame).
// - append returns an AppendResult: .accepted; .dropped for a skipped frame while the writer keeps
//   working (real-time input not ready, or a PTS not after the last accepted one); .stopped once the
//   writer is finished, cancelled, failed, or finishing. The helpers retry .dropped briefly so frame
//   counts are deterministic, and fail at once on .stopped. `isWriting` mirrors "not stopped".
// - Encoder settings come from ClipWriter.outputSettings(width:height:): HEVC; average bit rate
//   10_000_000 * (w*h) / (1920*1080), rounded, floor 2_000_000; expected source frame rate 30;
//   max key-frame interval 1.0 s.
// - cancel() after a successful finish() keeps the file (the caller owns it by then). cancel() racing
//   finish(): finish either returns with the file on disk, or throws .notWriting with no file.
//   A second finish() while one is in flight throws .notWriting.
//
// Not observable from the file (reviewer check): expectsMediaDataInRealTime == true.
//
// Synthetic frames: 420v (the capture format), BT.709-tagged, solid colours, 30 fps, timestamps on a
// 1 ns timescale like the capture clock.

// MARK: - Environment

enum HEVCEncoding {
    /// True when VideoToolbox has an HEVC encoder for a small 420v frame on this machine.
    static let isAvailable: Bool = {
        var encoderID: CFString?
        var properties: CFDictionary?
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: 640, height: 360, codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            encoderIDOut: &encoderID, supportedPropertiesOut: &properties)
        return status == noErr
    }()

    static let skipComment: Comment =
        "HEVC encoding is unavailable on this machine: ClipWriter pins HEVC (D8) with no H.264 fallback, so its tests are skipped"
}

// MARK: - Synthetic frames

private enum ClipTestError: Error { case setup(String), frameRejected(Int), writerStopped(Int) }

/// BT.709 video-range Y/Cb/Cr of a few solid colours.
private enum YUV {
    static let red: (y: UInt8, cb: UInt8, cr: UInt8) = (63, 102, 240)
    static let blue: (y: UInt8, cb: UInt8, cr: UInt8) = (32, 240, 118)
    static let grey: (y: UInt8, cb: UInt8, cr: UInt8) = (126, 128, 128)
}

private func make420v(width: Int, height: Int, _ c: (y: UInt8, cb: UInt8, cr: UInt8)) throws -> CVPixelBuffer {
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
    var out: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                     attrs as CFDictionary, &out)
    guard status == kCVReturnSuccess, let pb = out else { throw ClipTestError.setup("CVPixelBufferCreate \(status)") }
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
          let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { throw ClipTestError.setup("plane base") }
    memset(yBase, Int32(c.y), CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * CVPixelBufferGetHeightOfPlane(pb, 0))
    let uvRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    let uvRows = CVPixelBufferGetHeightOfPlane(pb, 1)
    let uv = uvBase.assumingMemoryBound(to: UInt8.self)
    for row in 0..<uvRows {
        for i in stride(from: 0, to: uvRow - 1, by: 2) {
            uv[row * uvRow + i] = c.cb
            uv[row * uvRow + i + 1] = c.cr
        }
    }
    CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    return pb
}

private func makeSampleBuffer(_ pb: CVPixelBuffer, at pts: CMTime) throws -> CMSampleBuffer {
    var format: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) == noErr,
          let format else { throw ClipTestError.setup("format description") }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts,
                                    decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format,
                                                   sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
          let sample else { throw ClipTestError.setup("sample buffer") }
    return sample
}

enum AppendAPI: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case pixelBuffer, sampleBuffer
    var testDescription: String { rawValue }
}

/// Capture-clock PTS of frame `i` at 30 fps starting at `start` seconds (1 ns timescale).
private func pts(_ i: Int, start: Double) -> CMTime {
    CMTime(value: Int64((start * 1e9).rounded()) + Int64(i) * 33_333_333, timescale: 1_000_000_000)
}

private func append(_ writer: ClipWriter, _ pb: CVPixelBuffer, at time: CMTime,
                    via api: AppendAPI) throws -> ClipWriter.AppendResult {
    switch api {
    case .pixelBuffer: return writer.append(pb, at: time)
    case .sampleBuffer: return writer.append(try makeSampleBuffer(pb, at: time))
    }
}

/// Appends one frame, retrying briefly while the real-time input drops it. Throws at once on .stopped
/// and if never accepted (~0.5 s), so a broken writer fails fast instead of spinning.
private func appendRetrying(_ writer: ClipWriter, _ pb: CVPixelBuffer, at time: CMTime, via api: AppendAPI,
                            index: Int) async throws {
    for _ in 0..<250 {
        switch try append(writer, pb, at: time, via: api) {
        case .accepted: return
        case .stopped: throw ClipTestError.writerStopped(index)
        case .dropped: try await Task.sleep(for: .milliseconds(2))
        }
    }
    throw ClipTestError.frameRejected(index)
}

/// Presentation times (seconds) of every sample in the file, from a raw reader pass (no frame-rate cap).
private func sampleTimes(_ url: URL) async throws -> [Double] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(out)
    #expect(reader.startReading())
    var times: [Double] = []
    while let sb = out.copyNextSampleBuffer() {
        if CMSampleBufferGetNumSamples(sb) > 0 { times.append(CMSampleBufferGetPresentationTimeStamp(sb).seconds) }
    }
    return times.sorted()
}

/// Sync (key) flags of every sample in decode order, from compressed samples.
private func syncFlags(_ url: URL) async throws -> [Bool] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(out)
    #expect(reader.startReading())
    var flags: [Bool] = []
    while let sb = out.copyNextSampleBuffer() {
        guard CMSampleBufferGetNumSamples(sb) > 0 else { continue }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        flags.append(!notSync)
    }
    return flags
}

private let clipWidth = 640
private let clipHeight = 360

/// Writes `frameCount` frames at 30 fps (first frame red, the rest blue unless `firstRed` is false).
private func appendFrames(
    _ writer: ClipWriter, count frameCount: Int, start: Double = 1000, firstRed: Bool = true,
    via api: AppendAPI = .pixelBuffer
) async throws {
    let red = try make420v(width: writer.width, height: writer.height, YUV.red)
    let blue = try make420v(width: writer.width, height: writer.height, YUV.blue)
    for i in 0..<frameCount {
        let pb = (i == 0 && firstRed) ? red : blue
        try await appendRetrying(writer, pb, at: pts(i, start: start), via: api, index: i)
    }
}

private func newClipURL() -> URL { TestVideoWriter.temporaryURL(ext: "mov") }

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

// MARK: - File inspection

private struct ClipFileInfo {
    var trackCount: Int
    var videoTracks: Int
    var audioTracks: Int
    var codec: FourCharCode?
    var preferredTransform: CGAffineTransform
    var naturalSize: CGSize
    var duration: Double
    var fileTypeBrand: String
}

private func inspect(_ url: URL) async throws -> ClipFileInfo {
    let asset = AVURLAsset(url: url)
    let all = try await asset.load(.tracks)
    let video = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    let track = try #require(video.first)
    let (transform, size, descriptions) = try await track.load(.preferredTransform, .naturalSize, .formatDescriptions)
    let duration = try await asset.load(.duration).seconds
    let head = try FileHandle(forReadingFrom: url).read(upToCount: 12) ?? Data()
    let brand = head.count >= 12 ? String(decoding: head[4..<12], as: UTF8.self) : ""
    return ClipFileInfo(
        trackCount: all.count, videoTracks: video.count, audioTracks: audio.count,
        codec: descriptions.first.map { CMFormatDescriptionGetMediaSubType($0) },
        preferredTransform: transform, naturalSize: size, duration: duration, fileTypeBrand: brand)
}

private func approxEqual(_ a: CGAffineTransform, _ b: CGAffineTransform, tolerance: CGFloat = 0.001) -> Bool {
    abs(a.a - b.a) <= tolerance && abs(a.b - b.b) <= tolerance && abs(a.c - b.c) <= tolerance
        && abs(a.d - b.d) <= tolerance && abs(a.tx - b.tx) <= tolerance && abs(a.ty - b.ty) <= tolerance
}

private struct ReadBack: Sendable {
    var aspectRatio: Double
    var frameCount: Int
    var originalStartTime: Double
    var firstTime: Double
    var firstCenter: UInt32
    var secondCenter: UInt32?
}

/// Reads the clip the way the app does (VideoProcessor, stub handler) and samples frame centres.
private func readBack(_ url: URL) async throws -> ReadBack {
    let centers = Recorder<UInt32>()
    let times = Recorder<Double>()
    let result = try await VideoProcessor().process(url: url) { frame in
        if frame.index < 2 {
            let w = CVPixelBufferGetWidth(frame.pixelBuffer), h = CVPixelBufferGetHeight(frame.pixelBuffer)
            centers.append(TestVideoWriter.pixel(frame.pixelBuffer, x: w / 2, y: h / 2))
            times.append(frame.time)
        }
        return [:]
    }
    let c = centers.all
    return ReadBack(
        aspectRatio: result.imageAspectRatio, frameCount: result.poseFrames.count,
        originalStartTime: result.originalStartTime, firstTime: times.all.first ?? .nan,
        firstCenter: c.first ?? 0, secondCenter: c.count > 1 ? c[1] : nil)
}

private let redBGRA = TestVideoWriter.red
private let blueBGRA = TestVideoWriter.blue

// MARK: - Output format

@Suite("ClipWriter: output file", .serialized, .avExclusive, .timeLimit(.minutes(3)),
       .enabled(if: HEVCEncoding.isAvailable, HEVCEncoding.skipComment))
struct ClipWriterOutputTests {

    @Test("the codec constant is HEVC (D8, no fallback)")
    func codecConstant() {
        #expect(ClipWriter.codec == .hevc)
    }

    @Test("outputSettings: HEVC, the stored size, expected frame rate 30 and a 1 s max key-frame interval")
    func outputSettingsBasics() throws {
        let settings = ClipWriter.outputSettings(width: 1920, height: 1080)
        #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == .hevc
                || settings[AVVideoCodecKey] as? String == AVVideoCodecType.hevc.rawValue,
                "codec \(String(describing: settings[AVVideoCodecKey]))")
        #expect((settings[AVVideoWidthKey] as? NSNumber)?.intValue == 1920)
        #expect((settings[AVVideoHeightKey] as? NSNumber)?.intValue == 1080)
        let compression = try #require(settings[AVVideoCompressionPropertiesKey] as? [String: Any],
                                       "missing AVVideoCompressionPropertiesKey")
        #expect((compression[AVVideoExpectedSourceFrameRateKey] as? NSNumber)?.intValue == 30)
        #expect((compression[AVVideoMaxKeyFrameIntervalDurationKey] as? NSNumber)?.doubleValue == 1.0)
    }

    /// Pinned: 10_000_000 * (w * h) / (1920 * 1080), rounded to the nearest bit/s, floor 2_000_000.
    @Test("outputSettings: average bit rate is 10 Mbps at 1080p, scaled by pixel count, 2 Mbps floor",
          arguments: [
            (1920, 1080, 10_000_000), (1080, 1920, 10_000_000), (3840, 2160, 40_000_000),
            (2160, 3840, 40_000_000), (1280, 720, 4_444_444), (960, 540, 2_500_000),
            (640, 360, 2_000_000), (16, 16, 2_000_000),
          ])
    func outputSettingsBitRate(width: Int, height: Int, expected: Int) throws {
        let settings = ClipWriter.outputSettings(width: width, height: height)
        let compression = try #require(settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        let rate = (compression[AVVideoAverageBitRateKey] as? NSNumber)?.intValue
        #expect(rate == expected, "\(width)x\(height): \(String(describing: rate))")
    }

    @Test("the written file honours the 1 s max key-frame interval (a sync sample at least every 30 frames)")
    func keyFrameInterval() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 90)
        _ = try await writer.finish()

        let flags = try await syncFlags(url)
        #expect(flags.count == 90, "samples \(flags.count)")
        #expect(flags.first == true, "the first sample must be a sync sample")
        let syncIndices = flags.indices.filter { flags[$0] }
        #expect(syncIndices.count >= 3, "sync samples at \(syncIndices)")
        let gaps = zip(syncIndices, syncIndices.dropFirst()).map { $1 - $0 } + [flags.count - (syncIndices.last ?? 0)]
        #expect(gaps.allSatisfy { $0 <= 30 }, "sync samples at \(syncIndices)")
    }

    @Test("a finished clip is a QuickTime .mov with exactly one HEVC video track and no audio")
    func oneHEVCVideoTrackNoAudio() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        try await appendFrames(writer, count: 30)
        let finished = try await writer.finish()
        #expect(finished.standardizedFileURL == url.standardizedFileURL)

        let info = try await inspect(url)
        #expect(info.trackCount == 1)
        #expect(info.videoTracks == 1)
        #expect(info.audioTracks == 0)
        #expect(info.codec == kCMVideoCodecType_HEVC, "codec \(String(describing: info.codec))")
        #expect(info.fileTypeBrand == "ftypqt  ", "brand \(info.fileTypeBrand)")
        #expect(info.naturalSize == CGSize(width: clipWidth, height: clipHeight), "stored size is not rotated")
    }

    @Test("preferredTransform equals the requested rotation; VideoProcessor reads the upright aspect",
          arguments: ClipWriter.Rotation.allCases)
    func rotation(_ rotation: ClipWriter.Rotation) async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: rotation)
        try await appendFrames(writer, count: 15)
        _ = try await writer.finish()

        let expected = TestVideoWriter.transform(width: clipWidth, height: clipHeight, rotationDegrees: rotation.rawValue)
        let info = try await inspect(url)
        #expect(approxEqual(info.preferredTransform, expected),
                "rotation \(rotation.rawValue): got \(info.preferredTransform), want \(expected)")

        let display = TestVideoWriter.displaySize(width: clipWidth, height: clipHeight, rotationDegrees: rotation.rawValue)
        let read = try await readBack(url)
        #expect(abs(read.aspectRatio - Double(display.width) / Double(display.height)) < 0.01,
                "rotation \(rotation.rawValue): aspect \(read.aspectRatio)")
        #expect(abs(read.frameCount - 15) <= 1, "frames \(read.frameCount)")
    }

    @Test("portrait recording (stored 640x360, 90 degrees) is read as portrait 360:640")
    func portraitAspect() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        try await appendFrames(writer, count: 10)
        _ = try await writer.finish()
        let read = try await readBack(url)
        #expect(abs(read.aspectRatio - 360.0 / 640.0) < 0.01)
        #expect(read.aspectRatio < 1)
    }

    @Test("VideoProcessor reads the appended frame count (+-1) through either append API",
          arguments: AppendAPI.allCases)
    func frameCount(_ api: AppendAPI) async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        try await appendFrames(writer, count: 60, via: api)
        _ = try await writer.finish()

        let read = try await readBack(url)
        #expect(abs(read.frameCount - 60) <= 1, "\(api): frames \(read.frameCount)")
        let info = try await inspect(url)
        #expect(abs(info.duration - 2.0) <= 2.0 / 30, "\(api): duration \(info.duration)")
    }

    @Test("the session starts at the first buffer: host-clock PTS 1000 s plays from 0 with the first frame")
    func sessionStartsAtFirstBuffer() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 30, start: 1000, firstRed: true)
        _ = try await writer.finish()

        let info = try await inspect(url)
        // Starting the session at 0 instead would add a ~1000 s empty leading edit.
        #expect(abs(info.duration - 1.0) <= 2.0 / 30, "duration \(info.duration)")

        let read = try await readBack(url)
        #expect(abs(read.originalStartTime) < 0.5 / 30, "first PTS \(read.originalStartTime)")
        #expect(read.firstTime == 0)
        // The first delivered image is the first appended buffer (red), not a black gap frame or frame 2.
        #expect(TestVideoWriter.isClose(read.firstCenter, redBGRA),
                "first frame centre \(String(read.firstCenter, radix: 16)) is not red")
        let second = try #require(read.secondCenter)
        #expect(TestVideoWriter.isClose(second, blueBGRA),
                "second frame centre \(String(second, radix: 16)) is not blue")
    }

    @Test("a session starting at an arbitrary non-zero time keeps 30 fps spacing")
    func spacingPreserved() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 30, start: 123_456.789)
        _ = try await writer.finish()

        let times = try await sampleTimes(url)
        #expect(abs(times.count - 30) <= 1, "samples \(times.count)")
        #expect(abs((times.first ?? .nan)) < 0.5 / 30, "first PTS \(String(describing: times.first))")
        for (a, b) in zip(times, times.dropFirst()) {
            #expect(abs((b - a) - 1.0 / 30) < 0.002, "gap \(b - a)")
        }
    }
}

// MARK: - Lifecycle

@Suite("ClipWriter: lifecycle", .serialized, .avExclusive, .timeLimit(.minutes(3)),
       .enabled(if: HEVCEncoding.isAvailable, HEVCEncoding.skipComment))
struct ClipWriterLifecycleTests {

    @Test("finish() returns a readable file")
    func finishGivesReadableFile() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        try await appendFrames(writer, count: 20)
        let finished = try await writer.finish()
        #expect(exists(finished))
        let asset = AVURLAsset(url: finished)
        #expect(try await asset.load(.isReadable))
        let read = try await readBack(finished)
        #expect(abs(read.frameCount - 20) <= 1)
    }

    @Test("cancel() deletes the partial file")
    func cancelDeletesFile() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        try await appendFrames(writer, count: 20)
        writer.cancel()
        #expect(!exists(url), "cancel left \(url.lastPathComponent) behind")
    }

    @Test("cancel() before any frame leaves no file")
    func cancelWithoutFrames() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        writer.cancel()
        #expect(!exists(url))
    }

    @Test("isWriting is true from init until finish() and false afterwards")
    func isWritingThroughFinish() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        #expect(writer.isWriting, "a fresh writer must be writing")
        try await appendFrames(writer, count: 5)
        #expect(writer.isWriting)
        _ = try await writer.finish()
        #expect(!writer.isWriting)
    }

    @Test("isWriting is false after cancel() and after a zero-frame finish()")
    func isWritingAfterCancelAndFailure() async throws {
        let a = newClipURL(), b = newClipURL()
        defer { remove(a); remove(b) }
        let cancelled = try ClipWriter(url: a, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(cancelled, count: 3)
        cancelled.cancel()
        #expect(!cancelled.isWriting)

        let empty = try ClipWriter(url: b, width: clipWidth, height: clipHeight, rotation: .none)
        await #expect(throws: ClipWriterError.noFrames) { _ = try await empty.finish() }
        #expect(!empty.isWriting)
        let pb = try make420v(width: clipWidth, height: clipHeight, YUV.grey)
        #expect(empty.append(pb, at: pts(0, start: 1000)) == .stopped)
    }

    @Test("a duplicate or earlier PTS is dropped, the writer keeps working and the next later frame lands",
          arguments: AppendAPI.allCases)
    func nonIncreasingPTSIsDropped(_ api: AppendAPI) async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        let pb = try make420v(width: clipWidth, height: clipHeight, YUV.blue)
        try await appendRetrying(writer, pb, at: pts(0, start: 1000), via: api, index: 0)
        try await appendRetrying(writer, pb, at: pts(1, start: 1000), via: api, index: 1)

        #expect(try append(writer, pb, at: pts(1, start: 1000), via: api) == .dropped, "duplicate PTS")
        #expect(try append(writer, pb, at: pts(0, start: 1000), via: api) == .dropped, "earlier PTS")
        #expect(try append(writer, pb, at: pts(-5, start: 1000), via: api) == .dropped, "before the session start")
        #expect(writer.isWriting, "a dropped frame must not stop the writer")

        try await appendRetrying(writer, pb, at: pts(2, start: 1000), via: api, index: 2)
        #expect(try append(writer, pb, at: pts(2, start: 1000), via: api) == .dropped, "duplicate of the last")
        try await appendRetrying(writer, pb, at: pts(3, start: 1000), via: api, index: 3)
        _ = try await writer.finish()

        let times = try await sampleTimes(url)
        #expect(times.count == 4, "samples \(times)")
        for (i, t) in times.enumerated() {
            #expect(abs(t - Double(i) / 30) < 0.002, "sample \(i) at \(t)")
        }
    }

    @Test("append after cancel() returns .stopped; finish() then throws notWriting; no file")
    func appendAfterCancel() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 5)
        writer.cancel()

        let pb = try make420v(width: clipWidth, height: clipHeight, YUV.grey)
        #expect(writer.append(pb, at: pts(10, start: 1000)) == .stopped)
        #expect(writer.append(try makeSampleBuffer(pb, at: pts(11, start: 1000))) == .stopped)
        writer.cancel()  // second cancel: no crash
        await #expect(throws: ClipWriterError.notWriting) { _ = try await writer.finish() }
        #expect(!exists(url))
    }

    @Test("append after finish() returns .stopped and leaves the file unchanged")
    func appendAfterFinish() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 15)
        let finished = try await writer.finish()
        let sizeBefore = try FileManager.default.attributesOfItem(atPath: finished.path)[.size] as? Int

        let pb = try make420v(width: clipWidth, height: clipHeight, YUV.grey)
        for i in 15..<25 {
            #expect(writer.append(pb, at: pts(i, start: 1000)) == .stopped)
            #expect(writer.append(try makeSampleBuffer(pb, at: pts(i, start: 1000))) == .stopped)
        }
        let sizeAfter = try FileManager.default.attributesOfItem(atPath: finished.path)[.size] as? Int
        #expect(sizeBefore == sizeAfter)
        let read = try await readBack(finished)
        #expect(abs(read.frameCount - 15) <= 1)
    }

    @Test("cancel() after a successful finish() keeps the file (the caller owns it)")
    func cancelAfterFinishKeepsFile() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 10)
        let finished = try await writer.finish()
        writer.cancel()
        #expect(exists(finished))
        let read = try await readBack(finished)
        #expect(abs(read.frameCount - 10) <= 1)
    }

    @Test("a second finish() does not crash or damage the file")
    func doubleFinish() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        try await appendFrames(writer, count: 10)
        let finished = try await writer.finish()
        do {
            let again = try await writer.finish()
            #expect(again.standardizedFileURL == finished.standardizedFileURL)
        } catch is ClipWriterError {
            // acceptable: typed error
        } catch {
            Issue.record("second finish threw an untyped error: \(error)")
        }
        #expect(exists(finished))
        let read = try await readBack(finished)
        #expect(abs(read.frameCount - 10) <= 1)
    }

    @Test("cancel() racing finish() (20 rounds): finish returned and the file exists, or it threw notWriting and no file exists")
    func cancelRacingFinish() async throws {
        var finished = 0, cancelled = 0
        for round in 0..<20 {
            let url = newClipURL()
            defer { remove(url) }
            let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
            try await appendFrames(writer, count: 10)

            let finishing = Task { try await writer.finish() }
            // Vary the interleaving: odd rounds cancel at once, even rounds let the finish task start.
            if round.isMultiple(of: 2) { await Task.yield() }
            writer.cancel()

            switch await finishing.result {
            case .success(let returned):
                finished += 1
                #expect(returned.standardizedFileURL == url.standardizedFileURL, "round \(round)")
                #expect(exists(url), "round \(round): finish returned but the file is gone")
                if exists(url) {
                    let count = try await sampleTimes(url).count
                    #expect(count == 10, "round \(round): \(count) samples")
                }
            case .failure(let error):
                cancelled += 1
                #expect(error as? ClipWriterError == .notWriting, "round \(round): finish threw \(error)")
                #expect(!exists(url), "round \(round): finish threw but a file was left behind")
            }
            #expect(!writer.isWriting, "round \(round)")
            let existed = exists(url)
            writer.cancel()  // a late cancel never changes the outcome
            #expect(exists(url) == existed, "round \(round): a late cancel changed the file")
        }
        #expect(finished + cancelled == 20)
    }

    @Test("a second finish() while one is in flight throws notWriting and does not disturb the first")
    func secondFinishWhileInFlight() async throws {
        for round in 0..<10 {
            let url = newClipURL()
            defer { remove(url) }
            let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
            try await appendFrames(writer, count: 30)

            let first = Task { try await writer.finish() }
            // isWriting turns false as soon as the first finish() takes over; finishWriting() then takes
            // milliseconds, so the second call below lands while it is in flight.
            var spins = 0
            while writer.isWriting, spins < 1_000_000 { await Task.yield(); spins += 1 }
            await #expect(throws: ClipWriterError.notWriting, "round \(round)") { _ = try await writer.finish() }

            let returned = try await first.value
            #expect(exists(returned), "round \(round)")
            let count = try await sampleTimes(returned).count
            #expect(count == 30, "round \(round): \(count) samples")
        }
    }

    @Test("finish() with zero frames throws noFrames and leaves no file")
    func zeroFrames() async throws {
        let url = newClipURL()
        defer { remove(url) }
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .clockwise90)
        await #expect(throws: ClipWriterError.noFrames) { _ = try await writer.finish() }
        #expect(!exists(url), "zero-frame finish left a file")
    }

    @Test("an unwritable path (missing directory) gives cannotCreateFile and leaves no file")
    func missingDirectory() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("squat-test-missing-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("clip.mov")
        defer { remove(dir) }
        try await expectCannotCreate(at: url)
        #expect(!exists(dir), "the writer must not create missing directories")
    }

    @Test("an unwritable path (read-only directory) gives cannotCreateFile and leaves no file")
    func readOnlyDirectory() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("squat-test-readonly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            remove(dir)
        }
        let url = dir.appendingPathComponent("clip.mov")
        try await expectCannotCreate(at: url)
    }
}

/// The error may surface from init or, at the latest, from finish(); appends in between must not crash.
private func expectCannotCreate(at url: URL) async throws {
    do {
        let writer = try ClipWriter(url: url, width: clipWidth, height: clipHeight, rotation: .none)
        let pb = try make420v(width: clipWidth, height: clipHeight, YUV.grey)
        for i in 0..<5 { _ = writer.append(pb, at: pts(i, start: 1000)) }
        do {
            _ = try await writer.finish()
            Issue.record("finish() succeeded for unwritable \(url.path)")
        } catch let error as ClipWriterError {
            #expect(error == .cannotCreateFile, "finish threw \(error)")
        } catch {
            Issue.record("finish threw an untyped error: \(error)")
        }
        #expect(!writer.isWriting)
        writer.cancel()  // no crash
    } catch let error as ClipWriterError {
        #expect(error == .cannotCreateFile, "init threw \(error)")
    } catch {
        Issue.record("init threw an untyped error: \(error)")
    }
    #expect(!exists(url), "a file was left at \(url.path)")
}
