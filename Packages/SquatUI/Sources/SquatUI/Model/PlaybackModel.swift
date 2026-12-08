import CoreMedia
import Foundation
import Observation

/// Playback of the analysed clip with the overlay (D2, D4, D9, D10). Owned by `AnalysisViewModel`.
///
/// Contract (all on the main actor):
/// - `load(session:)` supersedes any previous load and pauses (`isPlaying = false`): the previous build's task
///   is cancelled (the builder stops at its next checkpoint and returns `.cancelled`) and any late result it
///   still produces is discarded. If `session.videoURL` has no file: `state = .unavailable`, overlay off, no
///   build and no `player.load(url:)` (any earlier item is released). Otherwise: synchronously
///   `player.load(url: session.videoURL)` and `state = .loading`, then runs `buildTimeline(session)` OFF the
///   main actor; when it returns (and the load is still current): `.ready(timeline)` with
///   `isOverlayEnabled = true` when the build is `.ready(t)` and at least one frame of `t` has a detection;
///   otherwise (`.mismatch`, or ambiguous / no subject = no frame with a detection) `.ready(nil)` with
///   `isOverlayEnabled = false` (plain video). A `.cancelled` build result NEVER changes state (it is not
///   plain video; the load that cancelled it owns the state).
/// - `toggleOverlay()` flips `isOverlayEnabled` only in `.ready(non-nil)`; a no-op otherwise.
/// - `play()` / `pause()`: only in `.ready` (with or without a timeline); call the player and set `isPlaying`.
/// - `seek(toPlayerTime:)`: in ANY `.ready` state (plain video can still be scrubbed), seeks to
///   `OverlayTimeline.seekTime(forPlayerTime:)` with zero tolerance. Does not change `isPlaying`.
/// - `beginScrubbing()` / `endScrubbing()` bracket a scrubber drag: begin (in `.ready`) remembers whether it
///   was playing and pauses, so the ~10 Hz playhead updates stop fighting the thumb; the drag's seeks go
///   through `seek(toPlayerTime:)`; end resumes with `play()` only if it was playing at begin. A repeated
///   `beginScrubbing()` during a drag does nothing (it keeps the first call's "was playing" and does not pause
///   again). `load`, `tearDown` and an item failure forget a drag in progress (no resume).
/// - `jump(toRep:)`: with a timeline, the marker whose `repNumber` matches: pause, then seek to
///   `OverlayTimeline.seekTime(forPlayerTime: marker.bottomTime)` with zero tolerance. Unknown rep or no
///   timeline: does nothing at all (no pause, no seek).
/// - `step(_:)`: with a timeline, `t.adjacentFrameTime(from: player.currentTime().seconds, direction:)`: pause,
///   then seek to `OverlayTimeline.seekTime(forPlayerTime:)` of it with zero tolerance. At either end (nil) or
///   without a timeline: does nothing at all (no pause, no seek).
/// - `canJumpToReps` is true only in `.ready(non-nil)`; the views hide every "Show in video" button (and the
///   frame-step controls) when it is false.
/// - When the player reports that the item played to its end, `isPlaying` becomes false (no looping).
/// - The player's own status (`setPlaybackStateHandler`, e.g. an audio interruption or route change pausing
///   it) is mirrored WITHOUT any player call, and only on a change: "paused" while `isPlaying` sets
///   `isPlaying = false` and `currentTime` from `player.currentTime()`; "playing" while not playing sets
///   `isPlaying = true` only in `.ready` (ignored in idle / loading / unavailable). A report that matches
///   `isPlaying` is ignored, so the echo of the model's own `play()` / `pause()` cannot overwrite a seek target.
/// - Item failure (`setItemFailureHandler`, registered at init and held weakly; e.g. a damaged / unplayable
///   file): in `.loading` or `.ready` -> one `player.pause()` (an `AVPlayer` with a failed item otherwise
///   stays at rate 1, waiting), `state = .unavailable` ("Video unavailable"; results stay),
///   `isPlaying = false`, `isOverlayEnabled = false`; any build still running for that load is superseded (its
///   late result is discarded); `currentTime` is left as it was. Ignored in `.idle` / `.unavailable` (no
///   player call). Like `.unavailable` from a missing file, play / seek / jump / step then make no player
///   calls; the next `load` starts afresh. A drag in progress is forgotten (no resume).
/// - `tearDown()`: cancels any build's task (the builder stops at its next checkpoint; any late result is
///   discarded), calls `player.pause()` then `player.tearDown()`,
///   `state = .idle`, `isPlaying = false`, `isOverlayEnabled = false`. Calls the player EVERY time (cheap and
///   idempotent at the player), so `AnalysisViewModel` can rely on it before deleting the file.
/// - `duration` (seconds, PLAYER timeline; drives the rep strip and the scrubber): the asset's duration from
///   `player.itemDuration()` once it is known for the current load, else the player time of the last analysed
///   frame (`candidates.times.last + candidates.originalStartTime`), else nil. Reset by `load` / `tearDown`.
///   The fallback can be up to one frame short of the real end; it only matters when the asset cannot say.
/// - `currentTime` (seconds, PLAYER timeline): the playhead for the scrubber and time readout, NOT the overlay.
///   Updated by the player's ~10 Hz periodic time handler, and immediately by `seek` / `jump` / `step` (to
///   the seek target), `pause` and the end of playback (to `player.currentTime()`); 0 after `load` /
///   `tearDown`. The overlay reads `overlayTime()` each display frame instead (D10).
/// - `replaceSession(_:)` (milestone 5, P5): same clip, another person. Keeps the player item (no `player.load`,
///   `player.tearDown` or `player.play`), pauses if playing, and rebuilds the overlay for the new session off the
///   main actor, superseding any build in flight; the result follows the `load` rule. From `.ready` (or an
///   earlier rebuild) the state is `.rebuilding` meanwhile (P9: the video stays visible, overlay off, no seek /
///   scrub / jump / step); from `.loading` it stays `.loading` (the video was not showing yet). A build finishing
///   after `tearDown()` is discarded. A no-op in `.idle` / `.unavailable`.
/// - `canSeek` is true only in `.ready` (with or without a timeline); `isRebuildingOverlay` only in `.rebuilding`,
///   which ends when the build lands (any result), on `tearDown()` and on an item failure.
/// - `waitForPendingBuild()`: test seam; suspends until every build this model started has finished and its
///   result has been applied or discarded.
@MainActor @Observable
final class PlaybackModel {
    enum State: Sendable, Equatable {
        case idle
        case loading
        /// `replaceSession` is rebuilding the overlay over a video that is already showing (P9): the video stays
        /// visible, the overlay is off and seeking is disabled until the new build lands.
        case rebuilding
        /// nil timeline = plain video, overlay disabled (mismatch, ambiguous / no subject).
        case ready(OverlayTimeline?)
        /// The working copy is gone ("Video unavailable"); results stay.
        case unavailable
    }

    private(set) var state: State = .idle
    private(set) var isPlaying = false
    private(set) var isOverlayEnabled = false
    /// Last known playhead (see the contract above). Not for the overlay: use `overlayTime()`.
    private(set) var currentTime: TimeInterval = 0

    /// Clip length on the PLAYER timeline: the asset's duration when known, else the last analysed frame's time.
    var duration: TimeInterval? { assetDuration ?? fallbackDuration }
    /// From `player.itemDuration()` for the current load.
    private var assetDuration: TimeInterval?
    /// Player time of the last analysed frame of the current session.
    private var fallbackDuration: TimeInterval?

    /// How often the scrubber / time readout is refreshed while playing (D10: ~10 Hz, not every frame).
    static let timeReadoutInterval: TimeInterval = 0.1

    /// True only with an overlay timeline (`.ready(non-nil)`): rep jumps and frame steps need analysed frames.
    /// When false the views hide the "Show in video" buttons rather than offering a control that does nothing.
    var canJumpToReps: Bool { timeline != nil }

    /// P9: true while `replaceSession` rebuilds the overlay over a video that is already showing (the video stays
    /// visible, overlay off, controls visible, seeking disabled). Contract: PlaybackRebuildTests.
    var isRebuildingOverlay: Bool { state == .rebuilding }

    /// P9: seeking (scrubber, `seek`, `beginScrubbing`) is possible: true only in `.ready`. Contract: PlaybackRebuildTests.
    var canSeek: Bool { isReady }

    @ObservationIgnored let player: any PlayerControlling
    @ObservationIgnored private let buildTimeline: @Sendable (AnalysisSession) -> OverlayBuildResult

    /// Identifies the build whose result may still be applied. Bumped by every load, `replaceSession`, teardown and
    /// item failure.
    @ObservationIgnored private var generation = 0
    /// Identifies the load (player item) whose asset duration may still be applied. Bumped by every load, teardown
    /// and item failure, but NOT by `replaceSession` (same item).
    @ObservationIgnored private var loadGeneration = 0
    /// A scrubber drag is in progress (between `beginScrubbing()` in `.ready` and `endScrubbing()`).
    @ObservationIgnored private var isScrubbing = false
    /// Playback was running when the current drag began (resume on `endScrubbing()`).
    @ObservationIgnored private var resumeAfterScrub = false
    /// Builds not yet finished (current and superseded), keyed by generation.
    @ObservationIgnored private var builds: [Int: Task<Void, Never>] = [:]
    /// Loads the asset duration for the current load; cancelled when superseded.
    @ObservationIgnored private var durationTask: Task<Void, Never>?

    init(
        player: any PlayerControlling,
        buildTimeline: @escaping @Sendable (AnalysisSession) -> OverlayBuildResult = {
            OverlayTimelineBuilder.build(session: $0)
        }
    ) {
        self.player = player
        self.buildTimeline = buildTimeline
        player.setPlaybackEndHandler { [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.updateCurrentTime(self.player.currentTime())
        }
        player.setPeriodicTimeHandler(interval: Self.timeReadoutInterval) { [weak self] time in
            self?.updateCurrentTime(time)
        }
        player.setPlaybackStateHandler { [weak self] isPlaying in
            self?.playerReported(isPlaying: isPlaying)
        }
        player.setItemFailureHandler { [weak self] in
            self?.itemFailed()
        }
    }

    /// The current item cannot play (see the contract): playback becomes unavailable for this load.
    private func itemFailed() {
        switch state {
        case .idle, .unavailable:
            return
        case .loading, .rebuilding, .ready:
            supersedeBuilds()
            player.pause()
            state = .unavailable
            isPlaying = false
            isOverlayEnabled = false
        }
    }

    /// Mirrors the player's own status change (see the contract). Never calls the player.
    private func playerReported(isPlaying playing: Bool) {
        guard playing != isPlaying else { return }
        if playing {
            guard isReady else { return }
            isPlaying = true
        } else {
            isPlaying = false
            updateCurrentTime(player.currentTime())
        }
    }

    /// The player time the overlay should draw for, read once per display frame by the overlay's
    /// `TimelineView`: the live `player.currentTime()` while playing, the last seek target / pause time
    /// (`currentTime`) while paused, so a seek or frame step shows its frame at once even before the player
    /// has finished seeking. nil when the time is not usable.
    func overlayTime() -> TimeInterval? {
        let t = isPlaying ? player.currentTime().seconds : currentTime
        return t.isFinite ? t : nil
    }

    private func updateCurrentTime(_ time: CMTime) {
        let seconds = time.seconds
        guard seconds.isFinite, seconds != currentTime else { return }
        currentTime = max(seconds, 0)
    }

    private var timeline: OverlayTimeline? {
        if case .ready(let t?) = state { t } else { nil }
    }

    private var isReady: Bool {
        if case .ready = state { true } else { false }
    }

    // MARK: Trimmed playback (T3) - STUBS, the engineer implements (see Tests/SquatUITests/PlaybackTrim*Tests)

    enum Scope: Sendable, Equatable { case trimmed, full }

    /// Which video is showing: the analysed part only (default on every load) or the whole clip.
    private(set) var scope: Scope = .trimmed

    /// True when the clip was trimmed (the map is not the identity) and the scope can be switched: never for a
    /// saved (history) video.
    var canShowFullVideo: Bool { false }

    /// Switches the scope, keeping the playhead moment and the play state (reloads the player item).
    func setScope(_ scope: Scope) {}

    /// The markers on the DISPLAY timeline; markers outside every segment are dropped.
    var displayMarkers: [RepMarker] { timeline?.markers ?? [] }

    /// Whether `jump(toRep:)` has anywhere to go: the rep's marker survives the map.
    func canJump(toRep repNumber: Int) -> Bool { timeline?.markers.contains { $0.repNumber == repNumber } ?? false }

    /// History: plays a saved (already trimmed) file; `savedSegments` are the source-time ranges it holds.
    func load(session: AnalysisSession, savedSegments: [Range<TimeInterval>]?) { load(session: session) }

    // MARK: Loading

    func load(session: AnalysisSession) {
        supersedeBuilds()
        isPlaying = false
        isOverlayEnabled = false
        currentTime = 0
        assetDuration = nil
        fallbackDuration = nil

        let url = session.videoURL
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            player.pause()
            player.tearDown()  // release any earlier item
            state = .unavailable
            return
        }

        player.load(url: url)
        state = .loading
        fallbackDuration = Self.fallbackDuration(for: session)

        let load = loadGeneration
        durationTask = Task { [weak self] in
            guard let duration = await self?.player.itemDuration(), let self, self.loadGeneration == load else { return }
            self.assetDuration = duration
        }
        startBuild(for: session)
    }

    /// Runs `buildTimeline(session)` off the main actor for the current `generation`; its result is applied only
    /// while that generation is still current (see `apply(_:generation:)`).
    private func startBuild(for session: AnalysisSession) {
        let current = generation
        let build = buildTimeline
        builds[current] = Task { [weak self] in
            // Detached: the build is synchronous CPU work and must not run on the main actor. A detached task
            // does not inherit cancellation, so cancelling this (outer) task is forwarded to it explicitly.
            let work = Task.detached(priority: .userInitiated) { build(session) }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self else { return }
            self.apply(result, generation: current)
            self.builds[current] = nil
        }
    }

    /// Same clip, different subject (milestone 5, P5): keeps the player item (no `player.load`, no teardown) and
    /// only rebuilds the overlay timeline for `session` off the main actor, superseding any build in flight.
    /// Contract: Tests/SquatUITests/PlaybackReplaceSessionTests.swift.
    ///
    /// - `.ready` / `.rebuilding` / `.loading`: pauses if playing (one `player.pause()`, never a `play`), cancels any
    ///   build in flight (its late result is discarded), `state = .rebuilding` (`.loading` stays `.loading`: the
    ///   video was not showing yet), overlay off until the new build lands; then the same
    ///   rule as `load` (`.ready(t)` with the overlay on when `t` has a detection, else `.ready(nil)`). The asset
    ///   duration and the playhead are kept (same item); the fallback duration follows the new session.
    /// - `.idle` / `.unavailable`: nothing to rebuild for (no item, or it cannot play); a no-op.
    func replaceSession(_ session: AnalysisSession) {
        switch state {
        case .idle, .unavailable:
            return
        case .loading, .rebuilding, .ready:
            break
        }
        if isPlaying { pause() }
        invalidateBuilds()
        isScrubbing = false
        resumeAfterScrub = false
        isOverlayEnabled = false
        if state != .loading { state = .rebuilding }
        fallbackDuration = Self.fallbackDuration(for: session)
        startBuild(for: session)
    }

    func tearDown() {
        supersedeBuilds()
        player.pause()
        player.tearDown()
        state = .idle
        isPlaying = false
        isOverlayEnabled = false
        currentTime = 0
        assetDuration = nil
        fallbackDuration = nil
    }

    func waitForPendingBuild() async {
        while let (key, task) = builds.first {
            await task.value
            // The task removes itself right after applying; drop it here too in case self was the last owner.
            builds[key] = nil
        }
    }

    /// Invalidates every in-flight build: cancels its task (forwarded into the detached build, which returns
    /// `.cancelled` at its next checkpoint) and bumps `generation` so any result that still arrives is discarded.
    /// Also forgets a drag in progress and abandons the current load's duration lookup.
    private func supersedeBuilds() {
        invalidateBuilds()
        loadGeneration += 1
        isScrubbing = false
        resumeAfterScrub = false
        durationTask?.cancel()
        durationTask = nil
    }

    /// Cancels every build in flight and bumps `generation` so a late result is discarded; keeps the load's
    /// duration lookup (used alone by `replaceSession`, which keeps the item).
    private func invalidateBuilds() {
        generation += 1
        for task in builds.values { task.cancel() }
    }

    /// Player time of the last analysed frame of `session`, when finite and positive.
    private static func fallbackDuration(for session: AnalysisSession) -> TimeInterval? {
        session.candidates.times.last.map { $0 + session.candidates.originalStartTime }
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    private func apply(_ result: OverlayBuildResult, generation built: Int) {
        guard built == generation, state == .loading || state == .rebuilding else { return }
        switch result {
        case .cancelled:
            // Never a state change: not plain video, just a build that stopped early.
            return
        case .ready(let t) where t.frames.contains(where: \.hasDetection):
            state = .ready(t)
            isOverlayEnabled = true
        case .ready, .mismatch:
            state = .ready(nil)
            isOverlayEnabled = false
        }
    }

    // MARK: Controls

    func play() {
        guard isReady else { return }
        player.play()
        isPlaying = true
    }

    func pause() {
        guard isReady else { return }
        player.pause()
        isPlaying = false
        updateCurrentTime(player.currentTime())
    }

    func toggleOverlay() {
        guard timeline != nil else { return }
        isOverlayEnabled.toggle()
    }

    func seek(toPlayerTime time: TimeInterval) {
        guard isReady else { return }
        seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: time))
    }

    func beginScrubbing() {
        guard isReady, !isScrubbing else { return }
        isScrubbing = true
        resumeAfterScrub = isPlaying
        if isPlaying { pause() }
    }

    func endScrubbing() {
        let resume = resumeAfterScrub
        isScrubbing = false
        resumeAfterScrub = false
        if resume { play() }
    }

    func jump(toRep repNumber: Int) {
        guard let t = timeline, let marker = t.markers.first(where: { $0.repNumber == repNumber }) else { return }
        pause()
        seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: marker.bottomTime))
    }

    func step(_ direction: OverlayTimeline.Direction) {
        guard let t = timeline,
              let target = t.adjacentFrameTime(from: player.currentTime().seconds, direction: direction)
        else { return }
        pause()
        seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: target))
    }

    private func seekExactly(to time: CMTime) {
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        updateCurrentTime(time)
    }
}
