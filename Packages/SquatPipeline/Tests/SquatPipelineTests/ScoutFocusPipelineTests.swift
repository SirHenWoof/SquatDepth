import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// P2b (docs/long-clip-perf-plan.md): scout-and-focus integration. Synthetic clips and fake providers only (no
/// Vision); the real-clip bar (`--fixtures --strict`, `LongClipStandInTests`) is checked separately.
///
/// CONTRACT
///  * `VideoProcessor.process(url:range:stride:timeOrigin:...)`: `range` = closed seconds on the normalized
///    timeline (decode only there); `stride` n keeps every n-th frame of those the frame-rate cap keeps (n < 1
///    counts as 1); `timeOrigin` = the clip's `originalStartTime`, so times stay whole-clip times and the
///    result's `originalStartTime` equals it; `index` counts delivered frames from 0.
///  * `PosePipeline.detectCandidates/report(..., scoutConfig:)`: non-nil (default) scouts clips of at least
///    `scoutConfig.scoutMinDuration` seconds: plain scout over the whole clip at stride `ScoutPlan.scoutStride`,
///    `ScoutPlan.plan`, then plain AND mirrored at full rate on the focus ranges only, then `ScoutMerge.merge`.
///    nil, or a shorter clip, is today's path (every frame, both passes). `scoutOutcome` gets the plan once
///    (`.noScout` when not scouted). One progress stream over both stages: non-decreasing, ends with 1.0 (only
///    last), always finished. Cancellation and `PauseGate` apply in both stages.
///  * `squat-cli --no-scout` disables the scout (A/B); it is documented in `--help`.
/// FAILING FIRST: the stubbed processor ignores range/stride/timeOrigin and the pipeline never scouts.

// MARK: - Fixtures

private let fps = 30.0

private enum Clips {
    /// Generated once per run: (frameCount) -> url. Files live in the temp dir (swept by the OS).
    actor Cache {
        static let shared = Cache()
        private var urls: [Int: URL] = [:]
        func url(frames: Int) async throws -> URL {
            if let u = urls[frames] { return u }
            let u = try await TestVideoWriter.constantFPS(fps: fps, frameCount: frames, width: 320, height: 180)
            urls[frames] = u
            return u
        }
    }

    /// One lifter, two clear passes: reps at ~24-26.5 s and ~27.1-29.6 s.
    static func crowd(frames: Int) -> SyntheticCrowd {
        let lifter = SyntheticCrowd.Person.squatter(
            cx: 0.6, depths: [0.4, 0.4], repDuration: 2.5, holdBefore: 24, rest: 0.6, hipKneeConfidence: nil)
        return SyntheticCrowd(people: [lifter], frameCount: frames, fps: fps, aspect: 320.0 / 180.0)
    }
}

/// Thread-safe call log for one fake provider.
private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    var times: [TimeInterval] { lock.withLock { recorded } }
    var count: Int { lock.withLock { recorded.count } }
    func add(_ t: TimeInterval) { lock.withLock { recorded.append(t) } }
}

private struct Sources: Sendable {
    var plain: CandidateSource
    var mirrored: CandidateSource
    var plainLog: CallLog
    var mirroredLog: CallLog
    /// Runs inside the call, after logging (cancel/close-gate hooks).
    var onPlain: (@Sendable (Int) -> Void)?
    var onMirrored: (@Sendable (Int) -> Void)?
}

private func sources(
    frames: Int, onPlain: (@Sendable (Int) -> Void)? = nil, onMirrored: (@Sendable (Int) -> Void)? = nil
) -> Sources {
    let perFrame = Clips.crowd(frames: frames).frames
    let plainLog = CallLog(), mirroredLog = CallLog()
    @Sendable func at(_ f: VideoFrame) -> [[SquatCore.Joint: Keypoint]] {
        let i = Int((f.time * fps).rounded())
        return perFrame.indices.contains(i) ? perFrame[i] : []
    }
    return Sources(
        plain: { f in
            plainLog.add(f.time)
            onPlain?(plainLog.count)
            return at(f)
        },
        mirrored: { f in
            mirroredLog.add(f.time)
            onMirrored?(mirroredLog.count)
            return at(f)
        },
        plainLog: plainLog, mirroredLog: mirroredLog, onPlain: onPlain, onMirrored: onMirrored)
}

private let longFrames = 1800   // 60 s: scouted by default (>= 45 s)
private let shortFrames = 900   // 30 s: never scouted by default

private func inAny(_ t: TimeInterval, _ ranges: [ClosedRange<TimeInterval>], slack: TimeInterval = 1.0 / 30) -> Bool {
    ranges.contains { t >= $0.lowerBound - slack && t <= $0.upperBound + slack }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<CandidateSet, Error>?
    func set(_ t: Task<CandidateSet, Error>) { lock.withLock { task = t } }
    func cancel() { lock.withLock { task }?.cancel() }
}

// MARK: - VideoProcessor: stride and range

@Suite("VideoProcessor stride and range (P2b)", .avExclusive, .timeLimit(.minutes(2)))
struct VideoProcessorScoutDecodeTests {
    @Test func strideKeepsEveryNthFrameWithOriginalTimes() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let seen = Recorder<VideoFrame>()
        let result = try await VideoProcessor().process(url: url, stride: 3) { f in seen.append(f); return [:] }
        #expect(result.poseFrames.count == 20, "got \(result.poseFrames.count)")
        #expect(seen.all.map(\.index) == Array(0..<20))
        let off = result.poseFrames.enumerated().filter { abs($1.time - Double($0) * 0.1) >= 1e-4 }.map(\.offset)
        #expect(off.isEmpty, "frames not at i * 0.1 s: \(off.prefix(5))")
    }

    @Test func strideBelowOneCountsAsOne() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 12)
        defer { try? FileManager.default.removeItem(at: url) }
        for s in [0, -2, 1] {
            let r = try await VideoProcessor().process(url: url, stride: s) { _ in [:] }
            #expect(r.poseFrames.count == 12, "stride \(s): \(r.poseFrames.count)")
        }
    }

    @Test func strideProgressIsMonotonicAndEndsAtOne() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 90)
        defer { try? FileManager.default.removeItem(at: url) }
        let (stream, cont) = AsyncStream<Double>.makeStream()
        _ = try await VideoProcessor().process(url: url, stride: 3, progress: cont) { _ in [:] }
        let values = try #require(await collect(stream))
        #expect(values.last == 1.0)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.dropLast().allSatisfy { $0 < 1.0 })
    }

    @Test func rangeDecodesOnlyThatSpanOnTheWholeClipTimeline() async throws {
        // A clip whose first sample is at source PTS 10 s. TestVideoWriter starts its session at 0, so the reader
        // emits VideoProcessor's documented leading black frame at PTS 0 (leading-frame policy, as in
        // VideoProcessorTests / PosePipelineSubjectTests): the clip's originalStartTime is 0 and its normalized
        // times equal the source PTS.
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 150, startTime: 10)
        defer { try? FileManager.default.removeItem(at: url) }
        let whole = try await VideoProcessor().process(url: url, stride: 3) { _ in [:] }
        #expect(abs(whole.originalStartTime) < 1e-6, "leading black frame at PTS 0, got \(whole.originalStartTime)")

        // The range is on the normalized timeline of the given origin: 11.0...12.0 = source 11-12 s.
        let seen = Recorder<VideoFrame>()
        let r = try await VideoProcessor().process(
            url: url, range: 11.0...12.0, timeOrigin: whole.originalStartTime) { f in seen.append(f); return [:] }
        #expect(r.poseFrames.count == 31, "11.0...12.0 at 30 fps is 31 frames, got \(r.poseFrames.count)")
        #expect(r.poseFrames.first.map { abs($0.time - 11.0) < 1e-3 } == true)
        #expect(r.poseFrames.last.map { abs($0.time - 12.0) < 1e-3 } == true)
        #expect(seen.all.map(\.index) == Array(0..<31))
        #expect(abs(r.originalStartTime - whole.originalStartTime) < 1e-6, "originalStartTime is the given origin")

        // A nonzero origin (the first real frame, source 10 s) shifts the range and the times: 1.0...2.0 is the
        // same source span, reported as 1.0...2.0 s after that origin.
        let shifted = Recorder<VideoFrame>()
        let s = try await VideoProcessor().process(
            url: url, range: 1.0...2.0, timeOrigin: 10) { f in shifted.append(f); return [:] }
        #expect(s.poseFrames.count == 31, "1.0...2.0 at 30 fps is 31 frames, got \(s.poseFrames.count)")
        #expect(s.poseFrames.first.map { abs($0.time - 1.0) < 1e-3 } == true)
        #expect(s.poseFrames.last.map { abs($0.time - 2.0) < 1e-3 } == true)
        #expect(shifted.all.map(\.index) == Array(0..<31))
        #expect(abs(s.originalStartTime - 10) < 1e-6, "originalStartTime is the given origin, got \(s.originalStartTime)")
    }

    @Test func rangeFramesAreTheSameFramesAsTheFullDecode() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 30, frameCount: 120)
        defer { try? FileManager.default.removeItem(at: url) }
        let full = try await VideoProcessor().process(url: url) { _ in [:] }
        let part = try await VideoProcessor().process(url: url, range: 1.5...2.5, timeOrigin: full.originalStartTime) { _ in [:] }
        let expected = full.poseFrames.map(\.time).filter { $0 >= 1.5 - 1e-3 && $0 <= 2.5 + 1e-3 }
        #expect(part.poseFrames.count == expected.count, "\(part.poseFrames.count) vs \(expected.count)")
        #expect(zip(part.poseFrames.map(\.time), expected).allSatisfy { abs($0 - $1) < 1e-4 })
    }

    /// Engineer-added (P2b): above the frame-rate cap (60 fps source, 30 cap) a range decode would restart the cap
    /// at its first frame and could keep the other phase; seeded from the scout's cap-kept times (as the pipeline
    /// does), it keeps exactly the whole-clip decode's frames. The scout's cap-kept times are the full decode's.
    @Test func seededRangeAboveTheCapKeepsTheWholeDecodesFrames() async throws {
        let url = try await TestVideoWriter.constantFPS(fps: 60, frameCount: 240)
        defer { try? FileManager.default.removeItem(at: url) }
        let full = try await VideoProcessor().process(url: url) { _ in [:] }
        let fullTimes = full.poseFrames.map(\.time)
        let scout = try await VideoProcessor().decode(
            url: url, plan: .init(stride: 3, recordsCapKept: true), progress: nil) { _ in [:] }
        #expect(scout.capKeptTimes.count == fullTimes.count)
        #expect(zip(scout.capKeptTimes, fullTimes).allSatisfy { abs($0 - $1) < 1e-9 }, "cap-kept = full decode")
        #expect(zip(scout.result.poseFrames.map(\.time), stride(from: 0, to: fullTimes.count, by: 3).map { fullTimes[$0] })
            .allSatisfy { abs($0 - $1) < 1e-9 }, "scout = every 3rd full-decode frame")
        // Ranges starting on a source frame the full decode drops (odd 60 fps frames) and on one it keeps.
        for range in [(61.0 / 60)...(2.0), (1.5)...(3.0 - 1.0 / 60)] {
            let seed = scout.capKeptTimes.last { $0 < range.lowerBound - VideoProcessor.rangeTolerance }
            let part = try await VideoProcessor().decode(
                url: url, plan: .init(range: range, timeOrigin: full.originalStartTime, capSeed: seed),
                progress: nil) { _ in [:] }
            let got = part.result.poseFrames.map(\.time)
            let expected = fullTimes.filter { $0 >= range.lowerBound - 1e-6 && $0 <= range.upperBound + 1e-6 }
            #expect(got.count == expected.count && zip(got, expected).allSatisfy { abs($0 - $1) < 1e-9 },
                    "range \(range): \(got.prefix(3)) vs \(expected.prefix(3))")
        }
    }
}

// MARK: - Pipeline

@Suite("PosePipeline scout and focus (P2b)", .avExclusive, .serialized, .timeLimit(.minutes(5)))
struct ScoutFocusPipelineTests {
    @Test func scoutsLongClipAndDecodesFocusOnlyAtFullRate() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let s = sources(frames: longFrames)
        let outcome = Recorder<ScoutPlan.Outcome>()
        let set = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: s.plain, mirroredSource: s.mirrored, scoutOutcome: { outcome.append($0) })
        guard case let .focus(ranges)? = outcome.all.first, outcome.count == 1 else {
            Issue.record("expected one .focus outcome, got \(outcome.all)"); return
        }
        #expect(ranges.count == 1)
        #expect(ranges.allSatisfy { $0.lowerBound > 5 && $0.upperBound < 55 }, "focus must exclude the idle ends: \(ranges)")
        // Mirrored pass: only inside the focus, every frame there.
        #expect(s.mirroredLog.count > 300)
        #expect(s.mirroredLog.times.allSatisfy { inAny($0, ranges) }, "mirrored pass ran outside the focus")
        // Plain pass: scout frames (every 3rd) everywhere, plus full-rate frames in the focus. Far fewer than 2x1800.
        #expect(s.plainLog.count < Int(Double(longFrames) * 0.75), "plain calls \(s.plainLog.count)")
        let outsidePlain = s.plainLog.times.filter { !inAny($0, ranges) }
        #expect(outsidePlain.allSatisfy { abs(($0 * fps / 3).rounded() - $0 * fps / 3) < 1e-3 }, "scout frames are every 3rd frame")
        #expect(outsidePlain.count >= (longFrames / 3) / 2)
        // Merged set: ascending unique times; full rate in the focus, every 3rd frame outside.
        #expect(zip(set.times, set.times.dropFirst()).allSatisfy { $0 < $1 })
        let inside = set.times.filter { inAny($0, ranges, slack: 0) }
        let gaps = zip(inside, inside.dropFirst()).map { $1 - $0 }
        #expect(gaps.allSatisfy { abs($0 - 1 / fps) < 1e-3 }, "focus frames are full rate")
        let outside = set.times.filter { !inAny($0, ranges) }
        #expect(outside.count < longFrames - mirroredCount(s), "scout frames are thinned")
        #expect(set.times.count < longFrames)
    }

    private func mirroredCount(_ s: Sources) -> Int { s.mirroredLog.count }

    @Test func sameRepsVerdictsAndPersonAsWithoutScout() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let a = sources(frames: longFrames), b = sources(frames: longFrames)
        let scouted = try await PosePipeline.report(
            videoAt: url, candidateSource: a.plain, mirroredSource: a.mirrored)
        let baseline = try await PosePipeline.report(
            videoAt: url, candidateSource: b.plain, mirroredSource: b.mirrored, scoutConfig: nil)
        #expect(b.plainLog.count == longFrames && b.mirroredLog.count == longFrames, "no scout = today's path")
        let x = scouted.analysis, y = baseline.analysis
        #expect(y.reps.count == 2, "baseline sanity: \(y.reps.count) reps")
        #expect(x.reps.count == y.reps.count)
        #expect(x.reps.map(\.verdict) == y.reps.map(\.verdict))
        #expect(x.sideUsed == y.sideUsed)
        #expect(zip(x.reps, y.reps).allSatisfy { abs($0.bottomTime - $1.bottomTime) <= 0.15 }, "bottoms \(x.reps.map(\.bottomTime)) vs \(y.reps.map(\.bottomTime))")
        #expect(scouted.diagnostics.analysisWindows.count == baseline.diagnostics.analysisWindows.count)
    }

    @Test func shortClipTakesTodaysPathUnchanged() async throws {
        let url = try await Clips.Cache.shared.url(frames: shortFrames)
        let a = sources(frames: shortFrames), b = sources(frames: shortFrames)
        let outcome = Recorder<ScoutPlan.Outcome>()
        let set = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: a.plain, mirroredSource: a.mirrored, scoutOutcome: { outcome.append($0) })
        let baseline = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: b.plain, mirroredSource: b.mirrored, scoutConfig: nil)
        #expect(outcome.all == [.noScout])
        #expect(a.plainLog.count == shortFrames && a.mirroredLog.count == shortFrames, "every frame, both passes, once")
        #expect(set == baseline)
    }

    @Test func nilScoutConfigReportsNoScoutOnALongClip() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let s = sources(frames: longFrames)
        let outcome = Recorder<ScoutPlan.Outcome>()
        _ = try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: s.plain, mirroredSource: s.mirrored, scoutConfig: nil, scoutOutcome: { outcome.append($0) })
        #expect(outcome.all == [.noScout])
        #expect(s.plainLog.count == longFrames)
    }

    @Test func progressIsMonotonicAcrossBothStagesAndEndsAtOne() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let s = sources(frames: longFrames)
        let (stream, cont) = AsyncStream<Double>.makeStream()
        _ = try await PosePipeline.detectCandidates(
            videoAt: url, progress: cont, candidateSource: s.plain, mirroredSource: s.mirrored)
        let values = try #require(await collect(stream), "progress must be finished")
        #expect(values.count > 10)
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }, "never goes backwards at the stage seam")
        #expect(values.last == 1.0)
        #expect(values.dropLast().allSatisfy { $0 < 1.0 }, "1.0 only once, at the very end")
        // Two stages of real work: something is reported before the focus stage starts and after it.
        #expect(values.contains { $0 > 0.2 && $0 < 0.8 })
    }

    @Test func cancelDuringScoutStopsBeforeAnyFocusWork() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let box = TaskBox()
        let s = sources(frames: longFrames, onPlain: { n in if n == 40 { box.cancel() } })
        let (stream, cont) = AsyncStream<Double>.makeStream()
        let task = Task { try await PosePipeline.detectCandidates(
            videoAt: url, progress: cont, candidateSource: s.plain, mirroredSource: s.mirrored) }
        box.set(task)
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(s.mirroredLog.count == 0, "the focus stage never started")
        #expect(s.plainLog.count < 80, "no more scout work after cancel (\(s.plainLog.count))")
        #expect(await collect(stream) != nil, "progress finished")
    }

    @Test func cancelDuringFocusStopsPromptly() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let box = TaskBox()
        let s = sources(frames: longFrames, onMirrored: { n in if n == 5 { box.cancel() } })
        let (stream, cont) = AsyncStream<Double>.makeStream()
        let task = Task { try await PosePipeline.detectCandidates(
            videoAt: url, progress: cont, candidateSource: s.plain, mirroredSource: s.mirrored) }
        box.set(task)
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(s.mirroredLog.count >= 5 && s.mirroredLog.count < 40, "mirrored calls \(s.mirroredLog.count)")
        #expect(await collect(stream) != nil, "progress finished")
    }

    @Test func pauseGateHoldsTheScoutStageAndResumes() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let gate = PauseGate(isOpen: false)
        let s = sources(frames: longFrames)
        let task = Task { try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: s.plain, mirroredSource: s.mirrored, pauseGate: gate) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(s.plainLog.count == 0, "nothing is detected while the gate is closed")
        gate.open()
        let set = try await task.value
        #expect(set.times.count > 500)
        #expect(s.mirroredLog.count > 300)
    }

    @Test func pauseGateHoldsTheFocusStageAndResumes() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let gate = PauseGate(isOpen: true)
        let s = sources(frames: longFrames, onMirrored: { n in if n == 3 { gate.close() } })
        let task = Task { try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: s.plain, mirroredSource: s.mirrored, pauseGate: gate) }
        try await Task.sleep(for: .milliseconds(1500))
        let held = s.mirroredLog.count
        #expect(held >= 3 && held < 10, "paused in the focus stage after \(held) mirrored calls")
        try await Task.sleep(for: .milliseconds(300))
        #expect(s.mirroredLog.count == held, "no mirrored work while the gate is closed")
        gate.open()
        _ = try await task.value
        #expect(s.mirroredLog.count > 300)
    }

    @Test func mergedSetRoundTripsThroughCodecsAndReplaysTheSameReport() async throws {
        let url = try await Clips.Cache.shared.url(frames: longFrames)
        let s = sources(frames: longFrames)
        let set = try await PosePipeline.detectCandidates(videoAt: url, candidateSource: s.plain, mirroredSource: s.mirrored)
        #expect(set.times.count < longFrames, "this run was scouted")

        let decoded = try CandidateSetCodec.decode(CandidateSetCodec.encode(set))
        #expect(decoded == set)

        let analyzer = SquatAnalyzer()
        let live = PosePipeline.reportWithSelection(from: set, analyzer: analyzer)
        let file = DiagnosticsFile(
            appVersion: "test", choice: .automatic, analyzerConfiguration: analyzer.configuration,
            selection: live.selection, candidates: set)
        let back = try DiagnosticsFileCodec.decode(DiagnosticsFileCodec.encode(file))
        #expect(back.candidates == set)
        let replay = back.debugReport().report.analysis
        #expect(replay.reps.map(\.verdict) == live.report.analysis.reps.map(\.verdict))
        #expect(replay.reps.map(\.bottomTime) == live.report.analysis.reps.map(\.bottomTime))
        #expect(!replay.reps.isEmpty)
    }
}

// MARK: - CLI

@Suite("squat-cli --no-scout (P2b)", .serialized, .timeLimit(.minutes(1)))
struct ScoutCLITests {
    private final class BundleToken {}

    private func run(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        var dir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        var bin: URL?
        for _ in 0..<3 {
            let c = dir.appendingPathComponent("squat-cli")
            if FileManager.default.isExecutableFile(atPath: c.path) { bin = c; break }
            dir.deleteLastPathComponent()
        }
        let exe = try #require(bin, "squat-cli binary not found next to the test bundle (run `swift build` first)")
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let errData = Recorder<Data>()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { errData.append(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: outData, as: UTF8.self),
                String(decoding: errData.all.first ?? Data(), as: UTF8.self))
    }

    @Test func helpDocumentsNoScoutAndTheOptionIsKnown() throws {
        let r = try run(["--no-scout", "--help"])
        #expect(r.status == 0, "exit \(r.status): \(r.stderr)")
        #expect(r.stdout.contains("--no-scout"), "usage must document --no-scout")
        #expect(!r.stderr.contains("unknown option"))
    }

    @Test func noScoutIsRejectedWithReplay() throws {
        let r = try run(["--replay", "--no-scout", "/nonexistent.squatdiag"])
        #expect(r.status == 2, "exit \(r.status): \(r.stderr)")
        #expect(r.stderr.contains("--no-scout"))
        #expect(!r.stderr.contains("unknown option"), "known option, rejected with --replay: \(r.stderr)")
    }
}
