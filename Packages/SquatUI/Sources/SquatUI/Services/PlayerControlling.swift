import AVFoundation
import CoreMedia
import Foundation

/// The player calls `PlaybackModel` makes (D3: AVFoundation, no AVKit), behind a protocol so tests can fake
/// it. The real implementation is `AVPlayerAdapter`.
///
/// Contract (all on the main actor):
/// - `load(url:)` replaces the current item with one for `url` (paused at time zero). Never called for a file
///   that does not exist.
/// - `tearDown()` releases the current item (e.g. `replaceCurrentItem(with: nil)`). Idempotent; safe with no item.
/// - `play()` / `pause()` start/stop playback at rate 1 / 0.
/// - `seek(to:toleranceBefore:toleranceAfter:)` is a fire-and-forget seek with the given tolerances
///   (`PlaybackModel` always passes `.zero` for both).
/// - `currentTime()` is the current PLAYER time (asset timeline).
/// - `setPlaybackEndHandler(_:)` registers the closure to call (on the main actor) when the current item plays
///   to its end. Optional: the default implementation ignores it (a player that never reports the end).
/// - `setPeriodicTimeHandler(interval:_:)` registers ONE closure called on the main actor with the player time
///   about every `interval` seconds while playing (and when the time jumps). It drives the scrubber and the
///   time readout only (~10 Hz); the overlay reads `currentTime()` every display frame instead (D10).
///   The registration survives `tearDown()` / `load(url:)`: a player may stop observing while it has no item,
///   but the next `load(url:)` must deliver to the same handler again. Optional: the default never calls it.
/// - `itemDuration()` is the current item's duration in seconds from the asset, or nil when unknown (no item,
///   not loadable, indefinite). Optional: the default returns nil and `PlaybackModel` falls back to the last
///   analysed frame's player time.
@MainActor
protocol PlayerControlling: AnyObject {
    func load(url: URL)
    /// Trimmed playback (T2): replaces the current item with one that plays only `segments` (source-time ranges
    /// in seconds, ascending, non-overlapping) of `url`, joined back to back, then seeks to `time`, a DISPLAY
    /// time on the joined timeline. Empty `segments` is the same as `load(url:)` plus the seek. The default
    /// forwards to `load(url:)` and a zero-tolerance seek (no trimming); `AVPlayerAdapter` overrides it with an
    /// asynchronously built composition. A later `load` or `tearDown` makes an unfinished build a no-op.
    func load(url: URL, segments: [Range<TimeInterval>], startingAt time: CMTime)
    func tearDown()
    func play()
    func pause()
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime)
    func currentTime() -> CMTime
    func setPlaybackEndHandler(_ handler: @escaping @MainActor () -> Void)
    func setPeriodicTimeHandler(interval: TimeInterval, _ handler: @escaping @MainActor (CMTime) -> Void)
    func itemDuration() async -> TimeInterval?
    /// Registers ONE closure called (on the main actor) when the player's own playing/paused status changes
    /// (AVPlayerAdapter: KVO of `timeControlStatus`), e.g. an interruption pausing playback. Like the periodic
    /// handler, the registration survives `tearDown()` / `load(url:)`. Optional: the default never calls it.
    func setPlaybackStateHandler(_ handler: @escaping @MainActor (_ isPlaying: Bool) -> Void)
    /// Registers ONE closure called (on the main actor) when the CURRENT item fails and cannot play
    /// (AVPlayerAdapter: KVO of `AVPlayerItem.status == .failed`). Before calling it the player reports
    /// `isPlaying = false` through the playback state handler (an `AVPlayer` with a failed item otherwise stays
    /// at rate 1 / `.waitingToPlayAtSpecifiedRate`, i.e. "playing", forever). Like the other handlers, the
    /// registration survives `tearDown()` / `load(url:)`; a failure of an item that has since been replaced or
    /// released is not reported. Optional: the default never calls it.
    func setItemFailureHandler(_ handler: @escaping @MainActor () -> Void)
    /// Mutes or unmutes this player; kept across item replacement. Optional: the default ignores it.
    func setMuted(_ muted: Bool)
    /// Like `play()`, but the item's time starts advancing at `hostTime` (host clock). Optional: the default is
    /// `play()`.
    func play(atHostTime hostTime: CMTime)
}

extension PlayerControlling {
    func load(url: URL, segments: [Range<TimeInterval>], startingAt time: CMTime) {
        load(url: url)
        seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func setPlaybackEndHandler(_ handler: @escaping @MainActor () -> Void) {}
    func setPeriodicTimeHandler(interval: TimeInterval, _ handler: @escaping @MainActor (CMTime) -> Void) {}
    func itemDuration() async -> TimeInterval? { nil }
    func setPlaybackStateHandler(_ handler: @escaping @MainActor (_ isPlaying: Bool) -> Void) {}
    func setItemFailureHandler(_ handler: @escaping @MainActor () -> Void) {}
    func setMuted(_ muted: Bool) {}
    func play(atHostTime hostTime: CMTime) { play() }
}

/// Placeholder player for the public `AnalysisViewModel` initializer on platforms without on-device playback
/// (the macOS build that runs `swift test`). Does nothing; `currentTime()` is always zero.
@MainActor
final class NoOpPlayer: PlayerControlling {
    init() {}
    func load(url: URL) {}
    func tearDown() {}
    func play() {}
    func pause() {}
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {}
    func currentTime() -> CMTime { .zero }
}

/// `PlayerControlling` over a single `AVPlayer` (AVFoundation only, no AVKit). The view layer attaches
/// `player` to an `AVPlayerLayer` (T12).
///
/// - `load(url:)` replaces the item with `AVPlayerItem(url:)`, paused at time zero.
/// - `load(url:segments:startingAt:)` (T2) plays a `TrimmedAssetBuilder` composition of the segments, built
///   asynchronously; every behaviour below applies to the composition item as well (see that method).
/// - No looping: the player pauses at the item's end and the end handler is called; a later `play()` starts
///   again from zero.
/// - Audio follows the default audio session (no category change), so the silent switch is respected.
/// - `itemDuration()` loads `.duration` from the current item's asset (an `AVURLAsset` after `load(url:)`).
/// - The periodic time handler is an `AVPlayer` periodic time observer on the main queue. It is installed
///   when the handler is registered and by every `load(url:)`, and removed by `tearDown()` and when the
///   adapter goes away; the handler itself is kept, so the next load observes again.
/// - The playback state handler is fed by KVO of `player.timeControlStatus`: `.playing` -> true, `.paused`
///   -> false, `.waitingToPlayAtSpecifiedRate` -> true (decision: buffering / waiting is still "playing" from
///   the user's point of view; the player resumes on its own, and reporting it as paused would flip the
///   play/pause button and the overlay's paused timeline on every stall). Consecutive identical reports are
///   collapsed. Installed, removed and reinstalled exactly like the periodic observer.
/// - Item failure: every `load(url:)` installs a KVO of the new item's `status` (released when the item is
///   replaced, by `tearDown()` and with the adapter). On `.failed` the adapter reports "not playing" through
///   the playback state handler (collapsed like any other report), then calls the item failure handler, both
///   on the main actor; later "playing" reports for that failed item are suppressed (the `AVPlayer` stays at
///   `.waitingToPlayAtSpecifiedRate`). A failure still hopping to the main actor from an item that has since
///   been replaced or released is dropped (generation token, as for the status KVO).
/// - Synchronized start (`play(atHostTime:)`, compare): `AVPlayer.setRate(_:time:atHostTime:)`, which raises
///   unless `automaticallyWaitsToMinimizeStalling` is false and the player is ready. So the flag is false only
///   from that call until the next `pause()`, `play()`, load or `tearDown()` (single-video playback always has the
///   default, true), and a start asked for before the player and its item are ready waits for them. A host time
///   already in the past starts at once, moved on by the delay, so two players given the same host time agree.
/// - A pause followed at once by a synchronized start: `AVPlayer` reports that pause again just after the start
///   ("paused", then "playing"). So during synchronized play a "paused" the adapter did not ask for is reported only
///   if the player is still paused after `pauseConfirmationDelay`.
@MainActor
final class AVPlayerAdapter: PlayerControlling {
    /// The underlying player, for the view layer's `AVPlayerLayer` only. Control it through this adapter.
    let player: AVPlayer

    private var endHandler: (@MainActor () -> Void)?
    /// The registered periodic handler and interval, kept across `tearDown()` so `load(url:)` can reinstall.
    private var periodicHandler: (interval: TimeInterval, handler: @MainActor (CMTime) -> Void)?
    /// The installed periodic time observer (nil = none). Removes itself from `player` when released, which
    /// also covers the adapter going away.
    private var timeObserver: PeriodicObservation?
    /// The registered playback state handler, kept across `tearDown()` so `load(url:)` can reinstall the KVO.
    private var stateHandler: (@MainActor (Bool) -> Void)?
    /// KVO of `player.timeControlStatus` (nil = none); invalidated when released (tearDown, replace, deinit).
    private var statusObservation: NSKeyValueObservation?
    /// Last value given to `stateHandler`, to collapse repeats (e.g. playing -> waiting -> playing).
    private var lastReportedPlaying: Bool?
    /// Bumped by every (re)install / removal of the KVO, so a report still hopping to the main actor from an
    /// observation that has since been removed is dropped.
    private var statusGeneration = 0
    /// Observes `didPlayToEndTimeNotification` for the current item; replaced with the item, nil without one.
    private var endObservation: NotificationObservation?
    /// The current item played to its end and nothing has moved the playhead since.
    private var reachedEnd = false
    /// The registered item failure handler, kept across `tearDown()` / `load(url:)`.
    private var itemFailureHandler: (@MainActor () -> Void)?
    /// KVO of the current item's `status` (nil without an item); invalidated when released.
    private var itemStatusObservation: NSKeyValueObservation?
    /// Bumped by every item replacement / release, so a failure report from an earlier item is dropped.
    private var itemGeneration = 0
    /// The current item failed: it can never play, so "playing" reports for it are suppressed.
    private var currentItemFailed = false
    /// Bumped by every `load(url:)`, `load(url:segments:startingAt:)` and `tearDown()`: a trimmed composition
    /// build that finishes under an older value is discarded (T2).
    private var loadGeneration = 0
    /// The in-flight trimmed composition build, if any (cancelled when superseded; the generation check is
    /// what guarantees a stale result is dropped).
    private var buildTask: Task<Void, Never>?
    /// While a trimmed build is pending: the display time the new item starts at, whether it should play and, for
    /// a synchronized start, at which host time (set by `seek` / `play` / `play(atHostTime:)` / `pause` during the
    /// build). nil when no build is pending.
    private var pending: (time: CMTime, play: Bool, hostTime: CMTime?)?
    /// The host time of a synchronized start waiting for the player and its item to be ready (nil = none).
    private var waitingHostTime: CMTime?
    /// KVO of the player's and the item's `status` while `waitingHostTime` is set.
    private var readinessObservations: [NSKeyValueObservation] = []
    /// From a synchronized start until the next `pause()`, `play()`, load or `tearDown()`.
    private var isInSynchronizedPlay = false
    /// The unasked-for "paused" of synchronized play waiting to be confirmed.
    private var pauseConfirmation: Task<Void, Never>?
    private static let pauseConfirmationDelay: Duration = .milliseconds(100)

    init() {
        player = AVPlayer()
        player.actionAtItemEnd = .pause
    }

    func load(url: URL) {
        loadGeneration += 1
        install(AVPlayerItem(url: url), startingAt: .zero)
    }

    /// Trimmed load (T2). Empty `segments`: `load(url:)` plus a zero-tolerance seek to `time`. Otherwise the
    /// player is paused at once, the current item's end / failure observations are released (so nothing the
    /// old item does is reported any more) and the composition is built asynchronously on the main actor.
    /// When the build finishes and no later `load` / `tearDown` has happened (generation token), the
    /// composition item replaces the current item exactly like `load(url:)` (end, status, periodic and
    /// `timeControlStatus` observers) and is seeked to the DISPLAY time `time` with zero tolerance; it stays
    /// paused. A stale build is discarded. A build that fails (unreadable source, no video track) or yields a
    /// zero-duration composition (every segment clamped away) releases the item and is reported like an item
    /// failure: "not playing", then the item failure handler.
    ///
    /// While the build runs the previous item stays on screen (paused, no flash to black) but is no longer
    /// controlled: `seek(to:)` replaces the pending start time (last wins; applied with zero tolerance, which
    /// is all `PlaybackModel` uses), `play()` / `pause()` set whether the
    /// new item starts playing, and `currentTime()` returns the pending start time (a DISPLAY time). So a
    /// caller can load, seek and play at once and the composition item honours all three.
    func load(url: URL, segments: [Range<TimeInterval>], startingAt time: CMTime) {
        guard !segments.isEmpty else {
            load(url: url)
            seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        stopPlayer()
        endObservation = nil
        reachedEnd = false
        releaseItemStatusObservation()
        buildTask?.cancel()
        pending = (time.isNumeric ? time : .zero, false, nil)
        buildTask = Task { @MainActor [weak self] in
            let composition: AVMutableComposition
            do {
                composition = try await TrimmedAssetBuilder.build(asset: AVURLAsset(url: url), segments: segments)
            } catch {
                guard let self, generation == self.loadGeneration, !Task.isCancelled else { return }
                self.buildDidFail()
                return
            }
            guard let self, generation == self.loadGeneration, !Task.isCancelled else { return }
            // Every segment clamped away (e.g. all past the end): nothing can play, same as a failed build.
            guard composition.duration.isNumeric, composition.duration > .zero else {
                self.buildDidFail()
                return
            }
            let start = self.pending ?? (time, false, nil)
            self.install(AVPlayerItem(asset: composition), startingAt: start.time)
            guard start.play else { return }
            if let hostTime = start.hostTime { self.startSynchronized(at: hostTime) } else { self.player.play() }
        }
    }

    /// Replaces the current item with `item`, paused at `time` (zero tolerance), and (re)installs every
    /// observer for it. Shared by the plain and the trimmed load.
    private func install(_ item: AVPlayerItem, startingAt time: CMTime) {
        buildTask?.cancel()
        buildTask = nil
        pending = nil
        stopPlayer()
        endObservation = nil
        reachedEnd = false
        releaseItemStatusObservation()
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        observeStatus(of: item)
        player.seek(to: time.isNumeric ? time : .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        if timeObserver == nil { installPeriodicObserver() }
        if statusObservation == nil { installStatusObservation() }
    }

    /// The trimmed build failed for the current load: no item can play, so report it like an item failure.
    private func buildDidFail() {
        buildTask = nil
        pending = nil
        if player.currentItem != nil { player.replaceCurrentItem(with: nil) }
        itemDidFail(generation: itemGeneration)
    }

    func tearDown() {
        loadGeneration += 1  // an unfinished trimmed build is dropped
        buildTask?.cancel()
        buildTask = nil
        pending = nil
        stopPlayer()
        endObservation = nil
        reachedEnd = false
        timeObserver = nil  // removes the periodic observer; the handler is kept for the next load
        statusObservation = nil  // invalidates the KVO; the handler is kept for the next load
        statusGeneration += 1
        lastReportedPlaying = nil
        releaseItemStatusObservation()
        if player.currentItem != nil { player.replaceCurrentItem(with: nil) }
    }

    func play() {
        if pending != nil { pending?.play = true; pending?.hostTime = nil; return }
        guard player.currentItem != nil else { return }
        // After play(atHostTime:): a start scheduled for later already has rate 1, so play() alone would not
        // bring it forward.
        if !player.automaticallyWaitsToMinimizeStalling { stopPlayer() }
        rewindIfEnded()
        player.play()
    }

    func play(atHostTime hostTime: CMTime) {
        if pending != nil { pending?.play = true; pending?.hostTime = hostTime; return }
        guard player.currentItem != nil, !currentItemFailed else { return }
        rewindIfEnded()
        startSynchronized(at: hostTime)
    }

    func pause() {
        if pending != nil { pending?.play = false }
        stopPlayer()
    }

    func setMuted(_ muted: Bool) { player.isMuted = muted }

    private func rewindIfEnded() {
        guard reachedEnd else { return }
        reachedEnd = false
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Starts the current item at `hostTime`, now or as soon as the player and the item are ready (see the type's
    /// documentation). A seek still in flight keeps its target.
    private func startSynchronized(at hostTime: CMTime) {
        player.automaticallyWaitsToMinimizeStalling = false  // before setRate, which raises otherwise
        waitingHostTime = hostTime
        startWaitingPlayIfReady()
        guard waitingHostTime != nil, let item = player.currentItem else { return }
        player.pause()  // an earlier plain play() would otherwise start as soon as the item is ready
        let statusChanged: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.startWaitingPlayIfReady() }
        }
        readinessObservations = [
            player.observe(\.status) { _, _ in statusChanged() },
            item.observe(\.status) { _, _ in statusChanged() },
        ]
        startWaitingPlayIfReady()  // in case the status changed before the observation began
    }

    private func startWaitingPlayIfReady() {
        guard let hostTime = waitingHostTime, player.status == .readyToPlay,
              player.currentItem?.status == .readyToPlay else { return }
        waitingHostTime = nil
        readinessObservations = []
        isInSynchronizedPlay = true
        player.setRate(1, time: .invalid, atHostTime: hostTime)
    }

    /// Forgets a synchronized start still waiting and restores the default stalling behaviour.
    private func endSynchronizedPlay() {
        waitingHostTime = nil
        readinessObservations = []
        isInSynchronizedPlay = false
        player.automaticallyWaitsToMinimizeStalling = true
    }

    /// Pauses because the caller asked for it: reported at once, whatever was playing.
    private func stopPlayer() {
        isInSynchronizedPlay = false
        if let unreported = pauseConfirmation {
            unreported.cancel()
            pauseConfirmation = nil
            if !Self.isPlaying(player.timeControlStatus) { lastReportedPlaying = false }
        }
        player.pause()
        endSynchronizedPlay()
    }

    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        if pending != nil {
            if time.isNumeric { pending?.time = time }
            return
        }
        guard player.currentItem != nil else { return }
        reachedEnd = false
        player.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter)
    }

    func currentTime() -> CMTime {
        if let pending { return pending.time }
        return player.currentTime()
    }

    /// Test seam: true while a periodic time observer is installed on `player`.
    var hasPeriodicObserver: Bool { timeObserver != nil }

    /// Test seam: true while the `timeControlStatus` KVO is installed on `player`.
    var hasStatusObservation: Bool { statusObservation != nil }

    func setPlaybackEndHandler(_ handler: @escaping @MainActor () -> Void) {
        endHandler = handler
    }

    func setPeriodicTimeHandler(interval: TimeInterval, _ handler: @escaping @MainActor (CMTime) -> Void) {
        periodicHandler = (interval, handler)
        installPeriodicObserver()
    }

    func setPlaybackStateHandler(_ handler: @escaping @MainActor (_ isPlaying: Bool) -> Void) {
        stateHandler = handler
        installStatusObservation()
    }

    func setItemFailureHandler(_ handler: @escaping @MainActor () -> Void) {
        itemFailureHandler = handler
    }

    /// (Re)installs the periodic time observer for the registered handler, replacing any installed one.
    private func installPeriodicObserver() {
        timeObserver = nil  // remove the old observer first
        guard let (interval, handler) = periodicHandler else { return }
        let period = CMTime(seconds: max(interval, 0.01), preferredTimescale: 600)
        timeObserver = PeriodicObservation(player: player, interval: period, handler: handler)
    }

    /// (Re)installs the `timeControlStatus` KVO for the registered handler, replacing any installed one.
    private func installStatusObservation() {
        statusObservation = nil  // invalidate the old observation first
        statusGeneration += 1
        lastReportedPlaying = nil
        guard stateHandler != nil else { return }
        let generation = statusGeneration
        // KVO may be delivered on whichever thread changed the status: read the value there, then report it
        // on the main actor (synchronously when already on the main thread, so order is preserved).
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] p, _ in
            let playing = Self.isPlaying(p.timeControlStatus)
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reportStatus(playing, generation: generation) }
            } else {
                Task { @MainActor in self?.reportStatus(playing, generation: generation) }
            }
        }
    }

    /// `.waitingToPlayAtSpecifiedRate` counts as playing (see the type's documentation).
    nonisolated private static func isPlaying(_ status: AVPlayer.TimeControlStatus) -> Bool {
        switch status {
        case .paused: false
        case .playing, .waitingToPlayAtSpecifiedRate: true
        @unknown default: false
        }
    }

    private func reportStatus(_ playing: Bool, generation: Int) {
        guard generation == statusGeneration, statusObservation != nil, playing != lastReportedPlaying else { return }
        if playing && currentItemFailed { return }  // a failed item never plays, whatever the player says
        if !playing && isInSynchronizedPlay {
            confirmPause(generation: generation)
            return
        }
        lastReportedPlaying = playing
        stateHandler?(playing)
    }

    /// Reports "paused" only if the player still is after a moment (see the type's documentation).
    private func confirmPause(generation: Int) {
        guard pauseConfirmation == nil else { return }
        pauseConfirmation = Task { [weak self] in
            try? await Task.sleep(for: Self.pauseConfirmationDelay)
            guard !Task.isCancelled, let self else { return }
            self.pauseConfirmation = nil
            guard !Self.isPlaying(self.player.timeControlStatus) else { return }
            self.isInSynchronizedPlay = false
            self.reportStatus(false, generation: generation)
        }
    }

    /// Invalidates the current item's `status` KVO and drops any failure report still in flight for it.
    private func releaseItemStatusObservation() {
        itemStatusObservation = nil
        itemGeneration += 1
        currentItemFailed = false
    }

    /// Observes `item.status` for `.failed` (see the type's documentation).
    private func observeStatus(of item: AVPlayerItem) {
        let generation = itemGeneration
        // Like the timeControlStatus KVO: read the value on the delivering thread, report on the main actor.
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] i, _ in
            guard i.status == .failed else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.itemDidFail(generation: generation) }
            } else {
                Task { @MainActor in self?.itemDidFail(generation: generation) }
            }
        }
    }

    private func itemDidFail(generation: Int) {
        guard generation == itemGeneration, !currentItemFailed else { return }
        currentItemFailed = true
        endSynchronizedPlay()
        if lastReportedPlaying != false {
            lastReportedPlaying = false
            stateHandler?(false)
        }
        itemFailureHandler?()
    }

    /// While a trimmed build is pending this waits for it, then answers for the item it installed: nil when
    /// the build failed, produced nothing, or a later `load` / `tearDown` superseded it.
    func itemDuration() async -> TimeInterval? {
        if let buildTask {
            let generation = loadGeneration
            await buildTask.value
            guard generation == loadGeneration else { return nil }
        }
        guard let asset = player.currentItem?.asset,
              let duration = try? await asset.load(.duration), duration.isNumeric
        else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private func observeEnd(of item: AVPlayerItem) {
        endObservation = NotificationObservation(
            name: AVPlayerItem.didPlayToEndTimeNotification, object: item
        ) { [weak self] in
            self?.itemDidPlayToEnd()
        }
    }

    private func itemDidPlayToEnd() {
        reachedEnd = true
        endHandler?()
    }
}

/// An `AVPlayer` periodic time observer delivered on the main queue, removed from its player when this object
/// goes away (tearDown, replacement, or the adapter's deinit, without nonisolated deinit access to the token).
private final class PeriodicObservation: @unchecked Sendable {
    // @unchecked: both are written once in init and only read in deinit.
    private let player: AVPlayer
    private let token: Any

    init(player: AVPlayer, interval: CMTime, handler: @escaping @MainActor (CMTime) -> Void) {
        self.player = player
        token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            MainActor.assumeIsolated { handler(time) }
        }
    }

    deinit {
        player.removeTimeObserver(token)
    }
}

/// A block-based NotificationCenter observation delivered on the main queue, removed when this object goes
/// away (so the adapter needs no nonisolated deinit access to its token).
private final class NotificationObservation: @unchecked Sendable {
    // @unchecked: `token` is written once in init and only read in deinit.
    private let token: any NSObjectProtocol

    init(name: Notification.Name, object: AnyObject, handler: @escaping @MainActor () -> Void) {
        token = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
