import Foundation
import Testing
@testable import SquatPipeline

// C11: ClipTimeline (clip duration from accepted frame times) and CaptureRecordingTracker (per-writer events).
// Pinned (header of Sources/SquatPipeline/Capture/ClipTimeline.swift):
// - accept(t): only finite t strictly after the last recorded time; otherwise ignored (false, no change).
// - frameDuration: median of consecutive recorded intervals once >= 1 interval (even count: mean of the two middle
//   values); 1/30 s before that.
// - duration = last - first + frameDuration; nil with no frames; one frame -> 1/30 s.
// - Tracker: first .accepted -> [.recordingStarted(url)]; .dropped -> nothing, not recorded; first .stopped ->
//   [.writerStopped(url)], then everything is ignored; finishEvent: cancelled -> nil, success ->
//   .writerFinished(url, duration ?? 0), error -> .writerFailed(url) (the tracker's url); creation failure ->
//   [.writerFailed(url)].

private let tolerance = 1e-9

private func timeline(_ times: [TimeInterval]) -> ClipTimeline {
    var t = ClipTimeline()
    for time in times { t.accept(time) }
    return t
}

private func approx(_ a: TimeInterval?, _ b: TimeInterval) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance
}

@Suite("ClipTimeline")
struct ClipTimelineTests {

    @Test("default frame duration is 1/30 s")
    func defaultFrameDuration() {
        #expect(ClipTimeline.defaultFrameDuration == 1.0 / 30)
    }

    @Test("no frames: no duration, no first/last, default frame duration")
    func empty() {
        let t = ClipTimeline()
        #expect(t.duration == nil)
        #expect(t.first == nil && t.last == nil)
        #expect(t.frameCount == 0)
        #expect(t.frameDuration == 1.0 / 30)
    }

    @Test("a single frame lasts one default frame (1/30 s)")
    func singleFrame() {
        let t = timeline([1000])
        #expect(t.first == 1000 && t.last == 1000)
        #expect(t.frameCount == 1)
        #expect(t.frameDuration == 1.0 / 30)
        #expect(approx(t.duration, 1.0 / 30))
    }

    @Test("accept returns true for a recorded time and false for an ignored one")
    func acceptResult() {
        var t = ClipTimeline()
        var results: [Bool] = []
        for time in [5, 5, 4.9, 5.1, .nan, .infinity, -.infinity] { results.append(t.accept(time)) }
        // equal and earlier times are ignored (matches ClipWriter's PTS rule); non-finite never recorded
        #expect(results == [true, false, false, true, false, false, false])
        #expect(t.frameCount == 2)
    }

    @Test("two frames at 60 fps: frame duration 1/60, duration 2/60")
    func twoFrames60fps() {
        let t = timeline([10, 10 + 1.0 / 60])
        #expect(approx(t.frameDuration, 1.0 / 60))
        #expect(approx(t.duration, 2.0 / 60))
    }

    @Test("30 frames at 30 fps from host time 1000 s last 1 s")
    func oneSecond() {
        let t = timeline((0..<30).map { 1000 + Double($0) / 30 })
        #expect(t.frameCount == 30)
        #expect(abs(t.frameDuration - 1.0 / 30) < 1e-9)
        #expect(abs((t.duration ?? 0) - 1.0) < 1e-9)
    }

    @Test("a gap (dropped frames) does not move the median frame duration")
    func gapUsesMedian() {
        // intervals 1/30, 1/30, 8/30, 1/30 -> median 1/30; duration = 11/30 + 1/30
        let t = timeline([0, 1.0 / 30, 2.0 / 30, 10.0 / 30, 11.0 / 30])
        #expect(approx(t.frameDuration, 1.0 / 30))
        #expect(approx(t.duration, 12.0 / 30))
    }

    @Test("even number of intervals: median is the mean of the two middle values")
    func evenMedian() {
        // intervals 0.1, 0.2 -> 0.15; duration = 0.3 + 0.15
        let t = timeline([0, 0.1, 0.3])
        #expect(approx(t.frameDuration, 0.15))
        #expect(approx(t.duration, 0.45))
        // intervals 0.1, 0.4, 0.2, 0.3 -> sorted 0.1 0.2 0.3 0.4 -> 0.25
        let u = timeline([0, 0.1, 0.5, 0.7, 1.0])
        #expect(approx(u.frameDuration, 0.25))
        #expect(approx(u.duration, 1.25))
    }

    @Test("odd number of intervals: median is the middle value")
    func oddMedian() {
        // intervals 0.1, 0.2, 0.1 -> 0.1; duration = 0.4 + 0.1
        let t = timeline([0, 0.1, 0.3, 0.4])
        #expect(approx(t.frameDuration, 0.1))
        #expect(approx(t.duration, 0.5))
    }

    @Test("non-monotonic and repeated timestamps are ignored entirely")
    func nonMonotonicIgnored() {
        let t = timeline([1, 2, 1.5, 2, 0, 3])
        #expect(t.frameCount == 3)
        #expect(t.first == 1 && t.last == 3)
        #expect(approx(t.frameDuration, 1))  // intervals 1, 1 (the ignored 1.5 contributes nothing)
        #expect(approx(t.duration, 3))
    }

    @Test("a backwards jump before the first frame is impossible; after one frame it is ignored")
    func backwardsAfterFirst() {
        let t = timeline([100, 50, 40])
        #expect(t.frameCount == 1)
        #expect(t.first == 100 && t.last == 100)
        #expect(approx(t.duration, 1.0 / 30))
    }

    @Test("non-finite times are never recorded")
    func nonFinite() {
        let t = timeline([.nan, .infinity, -.infinity])
        #expect(t.frameCount == 0)
        #expect(t.duration == nil)
        let u = timeline([.nan, 2, .nan, 2.5])
        #expect(u.first == 2 && u.last == 2.5)
        #expect(approx(u.duration, 1.0))
    }

    @Test("negative and zero times are fine as long as they increase")
    func negativeTimes() {
        let t = timeline([-1, -0.5, 0])
        #expect(t.frameCount == 3)
        #expect(approx(t.duration, 1.5))
    }

    @Test("a 5-minute 30 fps clip lasts 300 s")
    func fiveMinutes() {
        let t = timeline((0..<9000).map { 5000 + Double($0) / 30 })
        #expect(abs((t.duration ?? 0) - 300) < 1e-6)
        #expect(!RecordingLimits.standard.isTooShort(duration: t.duration ?? 0))
    }

    @Test("59 frames at 30 fps are too short to keep; 61 frames are not")
    func tooShortBoundary() {
        let short = timeline((0..<59).map { Double($0) / 30 })
        #expect(abs((short.duration ?? 0) - 59.0 / 30) < 1e-9)
        #expect(RecordingLimits.standard.isTooShort(duration: short.duration ?? .nan))
        let long = timeline((0..<61).map { Double($0) / 30 })
        #expect(!RecordingLimits.standard.isTooShort(duration: long.duration ?? .nan))
    }

    @Test("60 frames from real host-clock nanosecond timestamps are exactly 2 s, so they are kept")
    func sixtyRealFramesAreKept() {
        // Truncated 33_333_333 ns steps (sum just under 2 s) and floor(i*1e9/30) ns from a large host base.
        let truncated = timeline((0..<60).map { Double($0 * 33_333_333) / 1e9 })
        #expect(!RecordingLimits.standard.isTooShort(duration: truncated.duration ?? .nan))
        let base: Int64 = 123_456_789_000_000
        let hosted = timeline((0..<60).map { Double(base + Int64((Double($0) * 1e9 / 30).rounded(.down))) / 1e9 })
        #expect(!RecordingLimits.standard.isTooShort(duration: hosted.duration ?? .nan))
        let short = timeline((0..<59).map { Double($0 * 33_333_333) / 1e9 })
        #expect(RecordingLimits.standard.isTooShort(duration: short.duration ?? .nan))
    }
}

@Suite("CaptureRecordingTracker")
struct CaptureRecordingTrackerTests {
    let url = URL(fileURLWithPath: "/tmp/SquatDepthImports/abc/recording.mov")

    @Test("the first accepted frame yields recordingStarted; later ones yield nothing")
    func firstAccepted() {
        var tracker = CaptureRecordingTracker(url: url)
        #expect(!tracker.hasStarted)
        do { let events = tracker.record(.accepted, at: 1); #expect(events == [.recordingStarted(url)]) }
        #expect(tracker.hasStarted)
        do { let events = tracker.record(.accepted, at: 1 + 1.0 / 30); #expect(events == []) }
        do { let events = tracker.record(.accepted, at: 1 + 2.0 / 30); #expect(events == []) }
        #expect(tracker.timeline.frameCount == 3)
    }

    @Test("dropped frames yield nothing and are not part of the clip")
    func dropped() {
        var tracker = CaptureRecordingTracker(url: url)
        do { let events = tracker.record(.dropped, at: 0.5); #expect(events == []) }
        #expect(!tracker.hasStarted)
        #expect(tracker.timeline.frameCount == 0)
        do { let events = tracker.record(.accepted, at: 1); #expect(events == [.recordingStarted(url)]) }
        do { let events = tracker.record(.dropped, at: 2); #expect(events == []) }
        #expect(tracker.timeline.last == 1)
    }

    @Test("stopped before any accepted frame yields writerStopped (it may precede recordingStarted)")
    func stoppedBeforeStart() {
        var tracker = CaptureRecordingTracker(url: url)
        do { let events = tracker.record(.stopped, at: 1); #expect(events == [.writerStopped(url)]) }
        #expect(tracker.isStopped)
        #expect(!tracker.hasStarted)
    }

    @Test("writerStopped is reported once; nothing after it counts")
    func stoppedOnce() {
        var tracker = CaptureRecordingTracker(url: url)
        _ = tracker.record(.accepted, at: 1)
        do { let events = tracker.record(.stopped, at: 2); #expect(events == [.writerStopped(url)]) }
        do { let events = tracker.record(.stopped, at: 3); #expect(events == []) }
        do { let events = tracker.record(.accepted, at: 4); #expect(events == []) }
        do { let events = tracker.record(.dropped, at: 5); #expect(events == []) }
        #expect(tracker.timeline.frameCount == 1)
        #expect(tracker.timeline.last == 1)
    }

    @Test("an accepted frame after stopped (impossible in practice) never yields recordingStarted")
    func acceptedAfterStoppedNeverStarts() {
        var tracker = CaptureRecordingTracker(url: url)
        _ = tracker.record(.stopped, at: 1)
        do { let events = tracker.record(.accepted, at: 2); #expect(events == []) }
        #expect(!tracker.hasStarted)
    }

    @Test("a successful finish reports writerFinished with the measured duration")
    func finished() {
        var tracker = CaptureRecordingTracker(url: url)
        for i in 0..<3 { _ = tracker.record(.accepted, at: 100 + Double(i) / 30) }
        let event = tracker.finishEvent(.success(url), wasCancelled: false)
        guard case .writerFinished(let u, let duration)? = event else {
            Issue.record("expected writerFinished, got \(String(describing: event))")
            return
        }
        #expect(u == url)
        #expect(abs(duration - 0.1) < 1e-9)
    }

    @Test("the tracker's url is reported, not the one inside the result")
    func trackerURLWins() {
        var tracker = CaptureRecordingTracker(url: url)
        _ = tracker.record(.accepted, at: 1)
        let other = URL(fileURLWithPath: "/tmp/other.mov")
        #expect(tracker.finishEvent(.success(other), wasCancelled: false) == .writerFinished(url, duration: 1.0 / 30))
    }

    @Test("success with no recorded frame reports duration 0 (judged too short)")
    func finishedWithoutFrames() {
        let tracker = CaptureRecordingTracker(url: url)
        #expect(tracker.finishEvent(.success(url), wasCancelled: false) == .writerFinished(url, duration: 0))
    }

    @Test("every finish error reports writerFailed", arguments: [ClipWriterError.cannotCreateFile, .noFrames,
                                                                 .writingFailed, .notWriting])
    func failed(error: ClipWriterError) {
        var tracker = CaptureRecordingTracker(url: url)
        _ = tracker.record(.accepted, at: 1)
        #expect(tracker.finishEvent(.failure(error), wasCancelled: false) == .writerFailed(url))
    }

    @Test("a cancelled writer reports nothing, whatever finish returned")
    func cancelled() {
        var tracker = CaptureRecordingTracker(url: url)
        _ = tracker.record(.accepted, at: 1)
        #expect(tracker.finishEvent(.success(url), wasCancelled: true) == nil)
        #expect(tracker.finishEvent(.failure(.notWriting), wasCancelled: true) == nil)
        #expect(tracker.finishEvent(.failure(.writingFailed), wasCancelled: true) == nil)
    }

    @Test("a ClipWriter that cannot be created reports writerFailed for that url")
    func creationFailed() {
        #expect(CaptureRecordingTracker.creationFailedEvents(url: url) == [.writerFailed(url)])
    }

    @Test("a typical run: exactly one recordingStarted and one terminal event")
    func typicalRun() {
        var tracker = CaptureRecordingTracker(url: url)
        var events: [CaptureControllerEvent] = []
        let results: [ClipWriter.AppendResult] = [.dropped, .accepted, .accepted, .dropped, .accepted]
        for (i, r) in results.enumerated() { events += tracker.record(r, at: Double(i) / 30) }
        if let terminal = tracker.finishEvent(.success(url), wasCancelled: false) { events.append(terminal) }
        // accepted at 1/30, 2/30, 4/30: intervals 1/30, 2/30 -> median 1.5/30; duration 3/30 + 1.5/30
        #expect(events.count == 2)
        #expect(events.first == .recordingStarted(url))
        guard case .writerFinished(_, let duration)? = events.last else {
            Issue.record("expected writerFinished last, got \(events)")
            return
        }
        #expect(abs(duration - 4.5 / 30) < 1e-9)
    }
}
