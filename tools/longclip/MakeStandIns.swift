// Builds the long-clip stand-ins used for performance work (docs/long-clip-perf-plan.md, P0).
//
//   swift tools/longclip/MakeStandIns.swift <IMG_7327.MOV> <out-dir>
//
// Writes, by passthrough export (no re-encode) of an AVMutableComposition:
//   long-2m22.mov  IMG_7327 as is
//   long-3m30.mov  IMG_7327 + its first 68 s
//   long-4m45.mov  IMG_7327 twice
// The out-dir is normally Fixtures/videos/long/ (gitignored by Fixtures/**/*.mov). Never commit the videos.
// Only the first video track (its rotation transform kept) and the first audio track are copied; the source's
// other audio and timed-metadata tracks are dropped. Re-running gives the same media bytes: only the movie
// header's creation/modification times differ, so the LongClipStandInTests pins hold for any rebuild.
import AVFoundation
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String }

func build(source: AVURLAsset, segments: [CMTimeRange], to url: URL) async throws {
    let composition = AVMutableComposition()
    let videoSrc = try await source.loadTracks(withMediaType: .video)
    guard let video = videoSrc.first else { throw Failure(description: "no video track") }
    let audioSrc = try await source.loadTracks(withMediaType: .audio).first
    let vTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    let aTrack = audioSrc == nil
        ? nil : composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    vTrack?.preferredTransform = try await video.load(.preferredTransform)
    var cursor = CMTime.zero
    for range in segments {
        try vTrack?.insertTimeRange(range, of: video, at: cursor)
        if let audioSrc { try aTrack?.insertTimeRange(range, of: audioSrc, at: cursor) }
        cursor = CMTimeAdd(cursor, range.duration)
    }
    try? FileManager.default.removeItem(at: url)
    guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
        throw Failure(description: "no export session")
    }
    try await session.export(to: url, as: .mov)
    print("wrote \(url.lastPathComponent): \(String(format: "%.2f", cursor.seconds)) s")
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: MakeStandIns.swift <IMG_7327> <out-dir>\n".utf8))
    exit(2)
}
let source = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let duration = try await source.load(.duration)
    let full = CMTimeRange(start: .zero, duration: duration)
    let head = CMTimeRange(start: .zero, duration: CMTime(seconds: 68, preferredTimescale: 600))
    try await build(source: source, segments: [full], to: outDir.appendingPathComponent("long-2m22.mov"))
    try await build(source: source, segments: [full, head], to: outDir.appendingPathComponent("long-3m30.mov"))
    try await build(source: source, segments: [full, full], to: outDir.appendingPathComponent("long-4m45.mov"))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
