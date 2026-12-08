import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import SquatUI

// AVPlayerAdapter against a real (tiny) H.264 clip on macOS. Serialized: real AVPlayers and AVAssetWriter
// in parallel only add noise (there is no shared AV gate in SquatUITests).

@MainActor
@Suite("AVPlayerAdapter", .serialized, .timeLimit(.minutes(1)))
struct AVPlayerAdapterTests {
    /// 30 frames at 30 fps: a 1 s clip.
    static let frameCount = 30
    static let fps = 30.0

    func clip() async throws -> URL {
        try await TinyVideoWriter.write(frameCount: Self.frameCount, fps: Self.fps)
    }

    // MARK: Item lifecycle (existing behaviour)

    @Test func loadInstallsAnItemAndTearDownReleasesIt() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        #expect(adapter.player.currentItem == nil)
        adapter.load(url: url)
        let item = try #require(adapter.player.currentItem, "load(url:) must install an item")
        #expect((item.asset as? AVURLAsset)?.url == url)
        #expect(adapter.player.rate == 0, "loaded paused")

        adapter.tearDown()
        #expect(adapter.player.currentItem == nil, "tearDown releases the item")
        adapter.tearDown()  // idempotent
        #expect(adapter.player.currentItem == nil)
    }

    @Test func tearDownWithoutAnyItemIsSafe() {
        let adapter = AVPlayerAdapter()
        adapter.tearDown()
        adapter.tearDown()
        #expect(adapter.player.currentItem == nil)
    }

    @Test func itemDurationIsTheClipLengthWithinAFrame() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)
        let duration = try #require(await adapter.itemDuration(), "a loaded clip has a duration")
        let nominal = Double(Self.frameCount) / Self.fps
        #expect(abs(duration - nominal) <= 1 / Self.fps + 1e-6, "got \(duration), nominal \(nominal)")
    }

    @Test func itemDurationIsNilWithoutAnItem() async throws {
        let adapter = AVPlayerAdapter()
        #expect(await adapter.itemDuration() == nil, "fresh adapter")
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        adapter.load(url: url)
        adapter.tearDown()
        #expect(await adapter.itemDuration() == nil, "after tearDown")
    }

    @Test func seekAndPlayWithoutAnItemDoNothing() {
        let adapter = AVPlayerAdapter()
        adapter.seek(to: CMTime(value: 1, timescale: 2), toleranceBefore: .zero, toleranceAfter: .zero)
        adapter.play()
        #expect(adapter.player.currentItem == nil)
        #expect(adapter.player.rate == 0, "play with no item must not start the player")
        #expect(adapter.player.timeControlStatus == .paused)
        let t = adapter.currentTime()
        #expect(!t.isNumeric || t.seconds == 0, "seek with no item must not move the playhead; got \(t.seconds)")
        adapter.pause()  // also harmless
    }

    @Test func seekAndPlayAfterTearDownDoNothing() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)
        adapter.tearDown()
        adapter.seek(to: CMTime(value: 1, timescale: 2), toleranceBefore: .zero, toleranceAfter: .zero)
        adapter.play()
        #expect(adapter.player.currentItem == nil)
        #expect(adapter.player.rate == 0)
    }

    // MARK: Periodic observer (NEW: removed by tearDown)

    @Test func tearDownRemovesThePeriodicTimeObserver() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPeriodicTimeHandler(interval: 0.1) { _ in }
        #expect(adapter.hasPeriodicObserver, "registering a handler installs the observer")
        adapter.load(url: url)
        adapter.tearDown()
        #expect(!adapter.hasPeriodicObserver, "NEW: tearDown must remove the periodic time observer")
        adapter.tearDown()  // a second teardown with no observer is safe
        #expect(!adapter.hasPeriodicObserver)
    }

    /// Guards the design: removing the observer on tearDown must not lose the handler for the next load
    /// (AnalysisViewModel tears down and then loads the next session through the same PlaybackModel/adapter).
    @Test func theNextLoadAfterTearDownReinstallsThePeriodicObserver() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPeriodicTimeHandler(interval: 0.1) { _ in }
        adapter.load(url: url)
        adapter.tearDown()
        adapter.load(url: url)
        #expect(adapter.hasPeriodicObserver, "load after tearDown must observe again with the registered handler")
        adapter.tearDown()
    }

    @Test func thePeriodicHandlerFiresAgainAfterTearDownAndReload() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = ShotBox()
        adapter.setPeriodicTimeHandler(interval: 0.05) { _ in box.shot?.fire(true) }
        adapter.load(url: url)
        adapter.tearDown()
        adapter.load(url: url)
        let shot = OneShot()
        box.shot = shot
        adapter.play()
        await awaitShot(shot, "a periodic tick after tearDown + load + play", timeout: .seconds(5))
        adapter.tearDown()
    }

    // MARK: Playback state (NEW: timeControlStatus KVO)

    @Test func thePlayersStatusIsReportedThroughThePlaybackStateHandler() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = StateBox()
        adapter.setPlaybackStateHandler { isPlaying in box.report(isPlaying) }
        adapter.load(url: url)
        let playing = box.expect(true)
        adapter.play()
        let sawPlaying = await awaitShot(playing, "the handler to report playing (timeControlStatus KVO)", timeout: .seconds(3))
        if sawPlaying {
            let paused = box.expect(false)
            adapter.pause()
            await awaitShot(paused, "the handler to report paused", timeout: .seconds(3))
        }
        adapter.tearDown()
    }

    // MARK: Status KVO lifecycle (review FAIL gap 3; `hasStatusObservation` is a test seam)

    @Test func loadWithAStateHandlerInstallsTheStatusObservation() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPlaybackStateHandler { _ in }
        adapter.load(url: url)
        #expect(adapter.hasStatusObservation, "after load the timeControlStatus KVO is installed")
        adapter.tearDown()
    }

    @Test func tearDownRemovesTheStatusObservation() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPlaybackStateHandler { _ in }
        adapter.load(url: url)
        adapter.tearDown()
        #expect(!adapter.hasStatusObservation, "NEW: tearDown must invalidate the timeControlStatus KVO")
        adapter.tearDown()  // idempotent
        #expect(!adapter.hasStatusObservation)
    }

    @Test func theNextLoadAfterTearDownReinstallsTheStatusObservation() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPlaybackStateHandler { _ in }
        adapter.load(url: url)
        adapter.tearDown()
        adapter.load(url: url)
        #expect(adapter.hasStatusObservation, "load after tearDown must observe again with the registered handler")
        adapter.tearDown()
    }

    @Test func theStateHandlerReportsPlayingAgainAfterTearDownAndReload() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = StateBox()
        adapter.setPlaybackStateHandler { isPlaying in box.report(isPlaying) }
        adapter.load(url: url)
        let first = box.expect(true)
        adapter.play()
        let ok = await awaitShot(first, "playing before tearDown", timeout: .seconds(3))
        try #require(ok)
        adapter.tearDown()
        adapter.load(url: url)
        let again = box.expect(true)
        adapter.play()
        await awaitShot(again, "the handler to report playing after tearDown + load + play", timeout: .seconds(3))
        adapter.tearDown()
    }

    // MARK: Unplayable item (review FAIL gap 4, lead-approved d)

    /// Verified headless on macOS (Darwin 25): an AVPlayerItem for random bytes in a .mov goes to
    /// `.failed` (AVFoundationErrorDomain -11829 "Cannot Open") within ~1 s, while the AVPlayer stays at
    /// rate 1 / `.waitingToPlayAtSpecifiedRate` forever, which the adapter currently reports as "playing".
    /// The test first confirms the item really failed, so an environment that cannot fail it shows up as a
    /// setup failure, not as an adapter verdict.
    @Test func anUnplayableItemReportsPausedAndFailure() async throws {
        let url = try writeGarbageMovie()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let adapter = AVPlayerAdapter()
        let log = StateLog()
        adapter.setPlaybackStateHandler { log.states.append($0) }
        let failed = OneShot()
        adapter.setItemFailureHandler { failed.fire(true) }
        adapter.load(url: url)
        let item = try #require(adapter.player.currentItem)
        adapter.play()
        let itemFailed = await waitForItemFailure(item)
        try #require(itemFailed, "setup: AVFoundation did not fail the garbage item (environment)")
        await awaitShot(failed, "NEW: the item failure handler (AVPlayerItem.status == .failed)", timeout: .seconds(3))
        #expect(log.states.last == false,
                "NEW: a failed item must be reported as not playing; reports were \(log.states), timeControlStatus \(adapter.player.timeControlStatus.rawValue)")
        adapter.tearDown()
    }

    @Test func aPlaybackModelOnAnUnplayableItemEndsUnavailableAndNotPlaying() async throws {
        let url = try writeGarbageMovie()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let adapter = AVPlayerAdapter()
        let model = PlaybackModel(player: adapter, buildTimeline: { _ in .mismatch })
        model.load(session: Fixtures.session(url: url))
        let item = try #require(adapter.player.currentItem)
        let ready = await waitForPlayback(model, "ready (plain video)") { $0.isReady || $0 == .unavailable }
        try #require(ready)
        model.play()  // a no-op if the failure already arrived; otherwise the "stuck playing" case
        let itemFailed = await waitForItemFailure(item)
        try #require(itemFailed, "setup: AVFoundation did not fail the garbage item (environment)")
        let unavailable = await waitForPlayback(model, "NEW: unavailable after the item failed") { $0 == .unavailable }
        #expect(unavailable, "NEW: got \(model.state)")
        #expect(!model.isPlaying, "NEW: a failed item must not leave the model playing")
        // The model's pause on failure must stop the real AVPlayer (it otherwise stays at rate 1). Under load,
        // AVFoundation briefly reports the in-flight play()'s rate 1 again just after that pause (measured: pause
        // reads 0, a moment later 1, then it settles at 0), so wait a bounded time for rate 0 instead of reading
        // it once, then check it stays there.
        var stopped = adapter.player.rate == 0
        for _ in 0..<100 where !stopped {
            try await Task.sleep(for: .milliseconds(20))
            stopped = adapter.player.rate == 0
        }
        #expect(stopped, "the real AVPlayer must end stopped after the item failed; rate \(adapter.player.rate)")
        // ...and stay stopped.
        try await Task.sleep(for: .milliseconds(200))
        #expect(adapter.player.rate == 0, "the real AVPlayer resumed after the failure; rate \(adapter.player.rate)")
        #expect(!model.isPlaying)
        model.tearDown()
    }

    /// Loading an unplayable item and immediately replacing it with a valid clip: the failure handler never
    /// fires and the valid clip still reports "playing" (the adapter did not mark the new item failed).
    /// Limitation (verified headless, macOS Darwin 25): once replaced, the garbage AVPlayerItem never reaches
    /// `.failed` (waited 5 s), so this does NOT deterministically exercise the in-flight generation guard in
    /// `itemDidFail(generation:)`; it guards against the failure being attributed to / suppressing the new item.
    @Test func aFailureFromAReplacedItemIsDropped() async throws {
        let garbage = try writeGarbageMovie()
        defer { try? FileManager.default.removeItem(at: garbage.deletingLastPathComponent()) }
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = StateBox()
        adapter.setPlaybackStateHandler { isPlaying in box.report(isPlaying) }
        var failures = 0
        adapter.setItemFailureHandler { failures += 1 }
        adapter.load(url: garbage)
        let replaced = try #require(adapter.player.currentItem)
        adapter.load(url: url)
        try #require(adapter.player.currentItem !== replaced, "setup: load(url:) must replace the item")
        // Bounded settle time for any failure report of the replaced item to hop to the main actor. Not a
        // race the test depends on: on the success path nothing fires either way.
        try await Task.sleep(for: .seconds(2))
        #expect(failures == 0, "a failure of a replaced item must not reach the failure handler; fired \(failures)x")
        let playing = box.expect(true)
        adapter.play()
        await awaitShot(playing, "the valid clip to report playing (the adapter must not mark it failed)", timeout: .seconds(3))
        adapter.tearDown()
    }

    // MARK: Trimmed composition (T2: load(url:segments:startingAt:))

    /// 1 s clip at 30 fps. Segments 0.1-0.3 and 0.5-0.8: a 0.5 s composition.
    static let trimSegments: [Range<TimeInterval>] = [0.1..<0.3, 0.5..<0.8]

    /// Polls (main actor) until the adapter's current item plays an `AVComposition`, or `timeout` passes.
    private func waitForCompositionItem(_ adapter: AVPlayerAdapter, timeout: Duration = .seconds(5)) async -> AVPlayerItem? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let item = adapter.player.currentItem, item.asset is AVComposition { return item }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    @Test func loadWithSegmentsReportsTheCompositionDuration() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        let item = await waitForCompositionItem(adapter)
        try #require(item != nil, "load with segments must end up with a composition item")
        let duration = try #require(await adapter.itemDuration())
        #expect(abs(duration - 0.5) <= 0.001, "got \(duration), the sum of the segments is 0.5")
        adapter.tearDown()
    }

    @Test func loadWithSegmentsStartsPausedAtTheRequestedDisplayTime() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: CMTime(seconds: 0.3, preferredTimescale: 600))
        try #require(await waitForCompositionItem(adapter) != nil)
        var t = adapter.currentTime().seconds
        for _ in 0..<100 where abs(t - 0.3) > 0.04 {
            try await Task.sleep(for: .milliseconds(20))
            t = adapter.currentTime().seconds
        }
        #expect(abs(t - 0.3) <= 0.04, "playhead should be at display 0.3, got \(t)")
        #expect(adapter.player.rate == 0, "loaded paused")
        adapter.tearDown()
    }

    @Test func loadWithEmptySegmentsIsAPlainLoad() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: [], startingAt: .zero)
        try await Task.sleep(for: .milliseconds(300))
        let item = try #require(adapter.player.currentItem)
        #expect((item.asset as? AVURLAsset)?.url == url, "no segments: the plain URL item, no composition")
        let duration = try #require(await adapter.itemDuration())
        #expect(abs(duration - 1.0) <= 1 / Self.fps + 1e-6)
        adapter.tearDown()
    }

    /// A reload with other segments while the first composition is still loading drops the stale one.
    @Test func aStaleCompositionLoadIsDropped() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: [0.0..<0.9], startingAt: .zero)  // 0.9 s: the stale one
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)  // 0.5 s: the current one
        try #require(await waitForCompositionItem(adapter) != nil)
        // Settle: a stale build finishing late must not replace the current item.
        try await Task.sleep(for: .seconds(1))
        let duration = try #require(await adapter.itemDuration())
        #expect(abs(duration - 0.5) <= 0.001, "the stale 0.9 s composition replaced the current one: \(duration)")
        adapter.tearDown()
    }

    @Test func aCompositionLoadSupersededByAPlainLoadIsDropped() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        adapter.load(url: url)
        try await Task.sleep(for: .seconds(1))
        let item = try #require(adapter.player.currentItem)
        #expect(item.asset is AVURLAsset, "the late composition must not replace the plain item")
        adapter.tearDown()
    }

    @Test func tearDownDuringACompositionBuildLeavesNoItem() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        adapter.tearDown()
        try await Task.sleep(for: .seconds(1))
        #expect(adapter.player.currentItem == nil, "a build that finishes after tearDown must be discarded")
        #expect(await adapter.itemDuration() == nil)
    }

    /// (T2 engineer addition) Seek and play issued while the composition is still building apply to the new
    /// item: it starts at the last seek's display time and plays; `currentTime()` reports that time meanwhile.
    @Test func aSeekAndPlayDuringTheBuildAreHonouredByTheCompositionItem() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        let target = CMTime(seconds: 0.25, preferredTimescale: 600)
        adapter.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(adapter.currentTime() == target, "the pending start time is reported while building")
        adapter.play()
        try #require(await waitForCompositionItem(adapter) != nil)
        #expect(adapter.player.rate == 1, "a play during the build starts the composition item")
        #expect(adapter.currentTime().seconds >= 0.25 - 0.02, "started at the pending seek, got \(adapter.currentTime().seconds)")
        adapter.tearDown()
    }

    @Test func aPauseDuringTheBuildCancelsAnEarlierPlay() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        adapter.play()
        adapter.pause()
        try #require(await waitForCompositionItem(adapter) != nil)
        #expect(adapter.player.rate == 0)
        adapter.tearDown()
    }

    /// (Review fix) `itemDuration()` called straight after a trimmed load, with no wait, waits for the build
    /// and answers for the composition (not the previous item, not nil).
    @Test func itemDurationStraightAfterATrimmedLoadIsTheCompositions() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url)  // a previous 1 s item, so a stale answer would be visible
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        let duration = try #require(await adapter.itemDuration())
        #expect(abs(duration - 0.5) <= 0.001, "got \(duration), the composition is 0.5 s")
        adapter.tearDown()
    }

    @Test func itemDurationOfASupersededTrimmedLoadIsNil() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        async let duration = adapter.itemDuration()
        adapter.tearDown()
        #expect(await duration == nil)
    }

    /// (Review fix) Every segment clamped away gives a zero-duration composition: reported like an item failure
    /// ("not playing", then the failure handler) and no item is left.
    @Test func aZeroDurationCompositionIsReportedAsAnItemFailure() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let log = StateLog()
        adapter.setPlaybackStateHandler { log.states.append($0) }
        let failed = OneShot()
        adapter.setItemFailureHandler { failed.fire(true) }
        adapter.load(url: url, segments: [5.0..<6.0, 9.0..<10.0], startingAt: .zero)
        await awaitShot(failed, "the item failure handler for a zero-duration composition", timeout: .seconds(5))
        #expect(log.states.last == false, "reports were \(log.states)")
        #expect(adapter.player.currentItem == nil)
        #expect(await adapter.itemDuration() == nil)
        adapter.tearDown()
    }

    // Existing behaviours on the composition item.

    @Test func thePeriodicHandlerFiresWhilePlayingAComposition() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = ShotBox()
        adapter.setPeriodicTimeHandler(interval: 0.05) { _ in box.shot?.fire(true) }
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        try #require(await waitForCompositionItem(adapter) != nil)
        #expect(adapter.hasPeriodicObserver)
        let shot = OneShot()
        box.shot = shot
        adapter.play()
        await awaitShot(shot, "a periodic tick on the composition item", timeout: .seconds(5))
        adapter.tearDown()
    }

    @Test func theStateHandlerReportsPlayingForAComposition() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let box = StateBox()
        adapter.setPlaybackStateHandler { box.report($0) }
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        try #require(await waitForCompositionItem(adapter) != nil)
        #expect(adapter.hasStatusObservation)
        let playing = box.expect(true)
        adapter.play()
        await awaitShot(playing, "playing reported for the composition item", timeout: .seconds(3))
        adapter.tearDown()
    }

    @Test func theEndHandlerFiresAtTheEndOfTheComposition() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        let ended = OneShot()
        adapter.setPlaybackEndHandler { ended.fire(true) }
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        try #require(await waitForCompositionItem(adapter) != nil)
        adapter.play()
        await awaitShot(ended, "end of the 0.5 s composition", timeout: .seconds(5))
        adapter.tearDown()
    }

    @Test func tearDownRemovesTheObserversOfACompositionItem() async throws {
        let url = try await clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let adapter = AVPlayerAdapter()
        adapter.setPeriodicTimeHandler(interval: 0.1) { _ in }
        adapter.setPlaybackStateHandler { _ in }
        adapter.load(url: url, segments: Self.trimSegments, startingAt: .zero)
        try #require(await waitForCompositionItem(adapter) != nil)
        adapter.tearDown()
        #expect(adapter.player.currentItem == nil)
        #expect(!adapter.hasPeriodicObserver)
        #expect(!adapter.hasStatusObservation)
    }

    /// Waits (KVO, watchdog only on failure) until `item.status == .failed`. Not the code under test.
    private func waitForItemFailure(_ item: AVPlayerItem) async -> Bool {
        let shot = OneShot()
        let observation = item.observe(\.status, options: [.initial, .new]) { i, _ in
            if i.status == .failed { shot.fire(true) }
        }
        let ok = await awaitShot(shot, "AVPlayerItem.status == .failed", timeout: .seconds(5))
        observation.invalidate()
        return ok
    }
}

/// 4 KiB of random bytes named .mov in a fresh temp directory (the caller removes the directory).
private func writeGarbageMovie() throws -> URL {
    let url = try Fixtures.tempDirectory().appendingPathComponent("broken.mov")
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<4096).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    try Data(bytes).write(to: url)
    return url
}

@MainActor
private final class StateLog {
    var states: [Bool] = []
}

@MainActor
private final class ShotBox {
    var shot: OneShot?
}

@MainActor
private final class StateBox {
    private var waiters: [(value: Bool, shot: OneShot)] = []
    func expect(_ value: Bool) -> OneShot {
        let shot = OneShot()
        waiters.append((value, shot))
        return shot
    }
    func report(_ isPlaying: Bool) {
        let hit = waiters.filter { $0.value == isPlaying }
        waiters.removeAll { $0.value == isPlaying }
        hit.forEach { $0.shot.fire(true) }
    }
}
