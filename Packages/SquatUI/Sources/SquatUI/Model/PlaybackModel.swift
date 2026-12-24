import CoreMedia
import Foundation
import Observation

/// Playback of the analysed clip with the overlay (D2, D4, D9, D10). Owned by `AnalysisViewModel`.
///
/// Contract (all on the main actor):
/// - Two time scales (T3, docs/trimmed-playback-plan.md). The player, the scrubber, `seek`, `currentTime` and
///   `duration` are on the DISPLAY timeline (whatever item is loaded); the overlay timeline and its markers stay
///   in SOURCE player time (analysed time + `originalStartTime`). `PlaybackTimeMap` is the only bridge: the
///   session's `playbackTimeMap` (from the diagnostics windows) in the trimmed scope, the identity in the full
///   scope and for a clip with nothing trimmed (then every rule below is exactly as before T3).
/// - `load(session:)` supersedes any previous load and pauses (`isPlaying = false`), resets `scope` to
///   `.trimmed` (never persisted): the previous build's task
///   is cancelled (the builder stops at its next checkpoint and returns `.cancelled`) and any late result it
///   still produces is discarded. If `session.videoURL` has no file: `state = .unavailable`, overlay off, no
///   build and no player load (any earlier item is released). Otherwise: synchronously
///   the player load (identity map: `player.load(url:)`; trimmed: `player.load(url:segments:
///   map.segments.map(\.sourceRange), startingAt: .zero)`, never the plain load) and `state = .loading`, then runs `buildTimeline(session)` OFF the
///   main actor; when it returns (and the load is still current): `.ready(timeline)` with
///   `isOverlayEnabled = true` when the build is `.ready(t)` and at least one frame of `t` has a detection;
///   otherwise (`.mismatch`, or ambiguous / no subject = no frame with a detection) `.ready(nil)` with
///   `isOverlayEnabled = false` (plain video). A `.cancelled` build result NEVER changes state (it is not
///   plain video; the load that cancelled it owns the state).
/// - `load(session:savedSegments:)` (history): nil segments is exactly `load(session:)`. Otherwise the saved file
///   already holds only those source ranges: plain `player.load(url:)`, the map is
///   `PlaybackTimeMap(segments:frameTimes:)` over the candidate times in player time (the stored segments win
///   over re-measured windows), and the scope is fixed (`canShowFullVideo == false`; `replaceSession` keeps the
///   stored map).
/// - `scope` / `canShowFullVideo` / `setScope(_:)`: `canShowFullVideo` = non-identity map, not a saved video, and
///   not `.idle` / `.unavailable`. `setScope` does nothing (no player call) unless `.ready`, `canShowFullVideo`
///   and a different scope (so not while loading, rebuilding or unavailable). Otherwise it reloads the item for
///   the new scope (full: `load(url:segments: [], startingAt:)`; trimmed: the composition) starting at the same
///   moment: playhead (display) -> source through the old map -> display through the new one (a source time in a
///   gap or before the first segment snaps forward with `nearestDisplayTime`). `play()` after the reload only if
///   it was playing. The state stays `.ready`; the timeline, `isOverlayEnabled` and the build are kept. The
///   previous item's duration lookup is discarded (`loadGeneration` bumped) and a new one started; a drag in
///   progress is forgotten.
/// - `displayMarkers`: the timeline's markers with start, bottom and end mapped through
///   `displayTime(forSource:)` (nil where unmappable); a marker whose bottom is outside every segment is dropped.
///   `canJump(toRep:)` is true only for a marker that survives (and only with a timeline).
/// - `toggleOverlay()` flips `isOverlayEnabled` only in `.ready(non-nil)`; a no-op otherwise.
/// - `play()` / `pause()`: only in `.ready` (with or without a timeline); call the player and set `isPlaying`.
/// - `seek(toPlayerTime:)` (a DISPLAY time): in ANY `.ready` state (plain video can still be scrubbed), seeks to
///   `OverlayTimeline.seekTime(forPlayerTime:)` with zero tolerance. Does not change `isPlaying`.
/// - `beginScrubbing()` / `endScrubbing()` bracket a scrubber drag: begin (in `.ready`) remembers whether it
///   was playing and pauses, so the ~10 Hz playhead updates stop fighting the thumb; the drag's seeks go
///   through `seek(toPlayerTime:)`; end resumes with `play()` only if it was playing at begin. A repeated
///   `beginScrubbing()` during a drag does nothing (it keeps the first call's "was playing" and does not pause
///   again). `load`, `tearDown` and an item failure forget a drag in progress (no resume).
/// - `jump(toRep:)`: the `displayMarkers` entry whose `repNumber` matches: pause, then seek to
///   `OverlayTimeline.seekTime(forPlayerTime: marker.bottomTime)` (display time) with zero tolerance. Unknown or
///   dropped rep, or no timeline: does nothing at all (no pause, no seek).
/// - `step(_:)`: with a timeline. Identity map: `t.adjacentFrameTime(from: player.currentTime().seconds,
///   direction:)` (in the full scope this steps onto trimmed frames). Trimmed scope: from
///   `overlaySourceTime(forDisplay: player.currentTime())` (the frame being shown), repeated past every frame
///   with no display time (trimmed, or outside the stored segments), then mapped to display time. Pause, then a
///   zero-tolerance seek to `OverlayTimeline.seekTime(forPlayerTime:)` of it. At either end (nil) or without a
///   timeline: does nothing at all (no pause, no seek).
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
/// - `duration` (seconds, DISPLAY timeline; drives the rep strip and the scrubber): the item's duration from
///   `player.itemDuration()` once it is known for the current item, else in the trimmed scope of a trimmed clip
///   `map.displayDuration`, else the player time of the last analysed frame
///   (`candidates.times.last + candidates.originalStartTime`), else nil. Reset by `load` / `tearDown`; the
///   asset part also by a scope switch and an item reload in `replaceSession`.
///   The fallback can be up to one frame short of the real end; it only matters when the asset cannot say.
/// - `currentTime` (seconds, DISPLAY timeline): the playhead for the scrubber and time readout, NOT the overlay.
///   Updated by the player's ~10 Hz periodic time handler, and immediately by `seek` / `jump` / `step` (to
///   the seek target), `pause` and the end of playback (to `player.currentTime()`); 0 after `load` /
///   `tearDown`; the reload start after a scope switch / item reload. The overlay reads `overlayTime()` each
///   display frame instead (D10): the same playhead mapped to source time with `overlaySourceTime(forDisplay:)`
///   in the trimmed scope (no half-frame of nothing at a join).
/// - `replaceSession(_:)` (milestone 5, P5): same clip, another person. When the new session's map equals the
///   current one (always for a saved video), keeps the player item (no `player.load`, `player.tearDown` or
///   `player.play`; zero player calls when paused). When it differs (T3): the scope survives (it becomes
///   `.trimmed` if the new map is the identity); in the trimmed scope the item is reloaded with the new segments
///   (`load(url:segments:startingAt:)`, plain `[]` for an identity map) at the old playhead's source time mapped
///   into the new map (snapped forward in a gap), never torn down or played; in the full scope the plain item
///   is kept. Either way it pauses if playing, and rebuilds the overlay for the new session off the
///   main actor, superseding any build in flight; the result follows the `load` rule. From `.ready` (or an
///   earlier rebuild) the state is `.rebuilding` meanwhile (P9: the video stays visible, overlay off, no seek /
///   scrub / jump / step); from `.loading` it stays `.loading` (the video was not showing yet). A build finishing
///   after `tearDown()` is discarded. A no-op in `.idle` / `.unavailable`. `tearDown` also forgets the map and
///   the saved-video flag (`canShowFullVideo == false`, `displayMarkers` empty).
/// - `canSeek` is true only in `.ready` (with or without a timeline); `isRebuildingOverlay` only in `.rebuilding`,
///   which ends when the build lands (any result), on `tearDown()` and on an item failure.
/// - Compare hooks (C14; nil and unused for a single video): `setMuted(_:)` forwards in every state;
///   `play(atHostTime:)` is `play()` starting at a host time, with the same guard. `onTimeUpdate` fires for every
///   periodic tick and nothing else; `onPlayedToEnd` when the item plays to its end; `onSystemPlaybackChange` when
///   `isPlaying` followed a status report the model did not cause (never for the echo of its own calls; it may
///   also fire false just before `onPlayedToEnd`, since the player pauses itself there); `onStateChange` for every
///   change of `state`. Each is called after the model is up to date, and is kept across `tearDown()`.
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

    /// Assigned last wherever it changes, so `onStateChange` always sees an up-to-date model.
    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?() } }
    }
    private(set) var isPlaying = false
    private(set) var isOverlayEnabled = false
    /// Last known playhead (see the contract above). Not for the overlay: use `overlayTime()`.
    private(set) var currentTime: TimeInterval = 0

    /// Length of the DISPLAY timeline: the item's duration when known, else (trimmed scope of a trimmed clip) the
    /// map's display duration, else the last analysed frame's player time.
    var duration: TimeInterval? { assetDuration ?? fallbackDuration }
    /// From `player.itemDuration()` for the current item (a scope switch or a reload is a new item).
    private var assetDuration: TimeInterval?
    /// Player (source) time of the last analysed frame of the current session.
    private var lastFrameTime: TimeInterval?
    private var fallbackDuration: TimeInterval? {
        let map = activeMap
        return map.isIdentity ? lastFrameTime : map.displayDuration
    }

    /// The display<->source map of the current session (or of the saved file's stored segments); `.identity`
    /// when nothing was trimmed or nothing is loaded.
    private var map: PlaybackTimeMap = .identity
    /// The current load plays a saved (history) file: its scope is fixed to trimmed.
    private var isSavedVideo = false
    /// The map the player's timeline follows: `map` in the trimmed scope, the identity in the full scope.
    private var activeMap: PlaybackTimeMap { scope == .trimmed ? map : .identity }
    /// The source file of the current load (for scope switches and reloads).
    @ObservationIgnored private var videoURL: URL?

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

    // MARK: Compare hooks (C14). Callbacks are kept across `tearDown()`.

    /// Periodic ticks only, after `currentTime` is updated.
    @ObservationIgnored var onTimeUpdate: (@MainActor () -> Void)?
    /// The item played to its end.
    @ObservationIgnored var onPlayedToEnd: (@MainActor () -> Void)?
    /// The player started or stopped without this model asking.
    @ObservationIgnored var onSystemPlaybackChange: (@MainActor (Bool) -> Void)?
    /// Every change of `state`.
    @ObservationIgnored var onStateChange: (@MainActor () -> Void)?
    /// One of the model's own player calls is running: a status reported meanwhile is its echo.
    @ObservationIgnored private var isCommandingPlayer = false

    @ObservationIgnored private let buildTimeline: @Sendable (AnalysisSession) -> OverlayBuildResult

    /// Identifies the build whose result may still be applied. Bumped by every load, `replaceSession`, teardown and
    /// item failure.
    @ObservationIgnored private var generation = 0
    /// Identifies the load (player item) whose asset duration may still be applied. Bumped by every load, scope
    /// switch, teardown, item failure and a `replaceSession` that reloads the item (not one that keeps it).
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
            self.onPlayedToEnd?()
        }
        player.setPeriodicTimeHandler(interval: Self.timeReadoutInterval) { [weak self] time in
            guard let self else { return }
            self.updateCurrentTime(time)
            self.onTimeUpdate?()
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
            command { player.pause() }
            isPlaying = false
            isOverlayEnabled = false
            state = .unavailable
        }
    }

    /// Runs one of the model's own play / pause calls. The adapter reports the new status before the call returns,
    /// i.e. before `isPlaying` is updated, so that report must not count as a system change.
    private func command(_ call: () -> Void) {
        isCommandingPlayer = true
        call()
        isCommandingPlayer = false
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
        if !isCommandingPlayer { onSystemPlaybackChange?(playing) }
    }

    /// The player time the overlay should draw for, read once per display frame by the overlay's
    /// `TimelineView`: the live `player.currentTime()` while playing, the last seek target / pause time
    /// (`currentTime`) while paused, so a seek or frame step shows its frame at once even before the player
    /// has finished seeking. nil when the time is not usable. The playhead is a DISPLAY time; the result is the
    /// SOURCE player time the overlay timeline uses (`overlaySourceTime(forDisplay:)` in the trimmed scope, so a
    /// join never shows half a frame of nothing; unchanged in the full scope and for an untrimmed clip).
    func overlayTime() -> TimeInterval? {
        let t = isPlaying ? player.currentTime().seconds : currentTime
        guard t.isFinite else { return nil }
        let map = activeMap
        return map.isIdentity ? t : map.overlaySourceTime(forDisplay: t)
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

    // MARK: Trimmed playback (T3)

    enum Scope: Sendable, Equatable { case trimmed, full }

    /// Which video is showing: the analysed part only (default on every load, not persisted) or the whole clip.
    private(set) var scope: Scope = .trimmed

    /// True when the clip was trimmed (non-identity map), it is not a saved (history) video, and a video is
    /// loaded (not idle / unavailable). `setScope` additionally needs `.ready`.
    var canShowFullVideo: Bool {
        guard !isSavedVideo, !map.isIdentity else { return false }
        switch state {
        case .idle, .unavailable: return false
        case .loading, .rebuilding, .ready: return true
        }
    }

    /// Switches the scope, keeping the playhead moment and the play state (see the contract).
    func setScope(_ newScope: Scope) {
        guard isReady, canShowFullVideo, newScope != scope, let url = videoURL else { return }
        let wasPlaying = isPlaying
        let playhead = isPlaying ? player.currentTime().seconds : currentTime
        let source = activeMap.sourceTime(forDisplay: playhead.isFinite ? playhead : 0) ?? 0
        isScrubbing = false
        resumeAfterScrub = false
        // Not playing while the item is replaced: the player's own "paused" echo of the reload then matches.
        isPlaying = false
        scope = newScope
        reloadItem(url: url, atSource: source)
        if wasPlaying { play() }
    }

    /// The markers on the DISPLAY timeline (start, bottom and end through `displayTime(forSource:)`, nil where
    /// unmappable); a marker whose bottom is outside every segment is dropped. Source markers in the full scope.
    var displayMarkers: [RepMarker] {
        guard let t = timeline else { return [] }
        let map = activeMap
        if map.isIdentity { return t.markers }
        return t.markers.compactMap { m in
            guard let bottom = map.displayTime(forSource: m.bottomTime) else { return nil }
            return RepMarker(
                repNumber: m.repNumber, bottomTime: bottom,
                startTime: m.startTime.flatMap { map.displayTime(forSource: $0) },
                endTime: m.endTime.flatMap { map.displayTime(forSource: $0) }, kind: m.kind)
        }
    }

    /// Whether `jump(toRep:)` has anywhere to go: the rep's marker survives the map.
    func canJump(toRep repNumber: Int) -> Bool { displayMarker(repNumber) != nil }

    private func displayMarker(_ repNumber: Int) -> RepMarker? {
        displayMarkers.first { $0.repNumber == repNumber }
    }

    /// History: plays a saved file. `savedSegments` are the source-time ranges it holds (nil = an older entry
    /// with the whole clip: exactly `load(session:)`).
    func load(session: AnalysisSession, savedSegments: [Range<TimeInterval>]?) {
        load(session, savedSegments: savedSegments)
    }

    /// Reloads the current file for `activeMap` (composition in the trimmed scope of a trimmed clip, else the
    /// plain file) starting at the display time of `source` (a gap snaps forward). The state is unchanged; the
    /// duration of the previous item is discarded and looked up again for the new one.
    private func reloadItem(url: URL, atSource source: TimeInterval) {
        let map = activeMap
        let start = map.isIdentity ? source : (map.displayTime(forSource: source) ?? map.nearestDisplayTime(forSource: source))
        let startTime = OverlayTimeline.seekTime(forPlayerTime: start)
        player.load(url: url, segments: map.segments.map(\.sourceRange), startingAt: startTime)
        currentTime = max(startTime.seconds, 0)
        startDurationLookup()
    }

    /// Abandons the previous item's duration and looks it up for the current one (bumps `loadGeneration`).
    private func startDurationLookup() {
        loadGeneration += 1
        durationTask?.cancel()
        assetDuration = nil
        let load = loadGeneration
        durationTask = Task { [weak self] in
            guard let duration = await self?.player.itemDuration(), let self, self.loadGeneration == load else { return }
            self.assetDuration = duration
        }
    }

    // MARK: Loading

    func load(session: AnalysisSession) {
        load(session, savedSegments: nil)
    }

    private func load(_ session: AnalysisSession, savedSegments: [Range<TimeInterval>]?) {
        supersedeBuilds()
        isPlaying = false
        isOverlayEnabled = false
        currentTime = 0
        assetDuration = nil
        lastFrameTime = nil
        scope = .trimmed
        isSavedVideo = savedSegments != nil
        videoURL = nil
        if let savedSegments {
            let offset = session.candidates.originalStartTime
            map = PlaybackTimeMap(segments: savedSegments, frameTimes: session.candidates.times.map { $0 + offset })
        } else {
            map = session.playbackTimeMap
        }

        let url = session.videoURL
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            player.pause()
            player.tearDown()  // release any earlier item
            state = .unavailable
            return
        }

        videoURL = url
        if isSavedVideo || map.isIdentity {
            player.load(url: url)  // a plain file: untrimmed, or a saved file that already holds only the segments
        } else {
            player.load(url: url, segments: map.segments.map(\.sourceRange), startingAt: .zero)
        }
        lastFrameTime = Self.lastFrameTime(for: session)

        let load = loadGeneration
        durationTask = Task { [weak self] in
            guard let duration = await self?.player.itemDuration(), let self, self.loadGeneration == load else { return }
            self.assetDuration = duration
        }
        startBuild(for: session)
        state = .loading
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

    /// Same clip, different subject (milestone 5, P5): rebuilds the overlay timeline for `session` off the main
    /// actor, superseding any build in flight. Keeps the player item (no `player.load`, no teardown) unless the
    /// new session's trim map differs and the trimmed item is showing (T3: reloaded with the new segments at the
    /// same source moment; see the type's contract). Contract: Tests/SquatUITests/PlaybackReplaceSessionTests.swift
    /// and PlaybackTrimTests / PlaybackScopeSwitchTests.
    ///
    /// - `.ready` / `.rebuilding` / `.loading`: pauses if playing (one `player.pause()`, never a `play`), cancels any
    ///   build in flight (its late result is discarded), `state = .rebuilding` (`.loading` stays `.loading`: the
    ///   video was not showing yet), overlay off until the new build lands; then the same
    ///   rule as `load` (`.ready(t)` with the overlay on when `t` has a detection, else `.ready(nil)`). The asset
    ///   duration and the playhead are kept when the item is (an item reload looks the duration up again and moves the
    ///   playhead to the mapped start); the fallback duration follows the new session.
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
        // A saved file holds its stored segments whoever is chosen: its map never follows the new windows.
        let newMap = isSavedVideo ? map : session.playbackTimeMap
        if newMap != map {
            let source = activeMap.sourceTime(forDisplay: currentTime) ?? 0
            map = newMap
            if map.isIdentity { scope = .trimmed }  // nothing trimmed: the plain file is the only video
            // The full scope already shows the plain file; only the trimmed item depends on the map.
            if scope == .trimmed, let url = videoURL { reloadItem(url: url, atSource: source) }
        }
        lastFrameTime = Self.lastFrameTime(for: session)
        startBuild(for: session)
        if state != .loading { state = .rebuilding }
    }

    func tearDown() {
        supersedeBuilds()
        command {
            player.pause()
            player.tearDown()
        }
        isPlaying = false
        isOverlayEnabled = false
        currentTime = 0
        assetDuration = nil
        lastFrameTime = nil
        map = .identity
        isSavedVideo = false
        scope = .trimmed
        videoURL = nil
        state = .idle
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
    private static func lastFrameTime(for session: AnalysisSession) -> TimeInterval? {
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
            isOverlayEnabled = true
            state = .ready(t)
        case .ready, .mismatch:
            isOverlayEnabled = false
            state = .ready(nil)
        }
    }

    // MARK: Controls

    func play() {
        guard isReady else { return }
        command { player.play() }
        isPlaying = true
    }

    /// `play()` with the item's time starting to advance at `hostTime` (two videos on one clock).
    func play(atHostTime hostTime: CMTime) {
        guard isReady else { return }
        command { player.play(atHostTime: hostTime) }
        isPlaying = true
    }

    func setMuted(_ muted: Bool) { player.setMuted(muted) }

    func pause() {
        guard isReady else { return }
        command { player.pause() }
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
        guard let marker = displayMarker(repNumber) else { return }
        pause()
        seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: marker.bottomTime))
    }

    /// Frame step on the analysed frames. Full scope / untrimmed: as before, in player time. Trimmed scope: the
    /// display playhead goes to source time (`overlaySourceTime`, i.e. the frame being shown), the adjacent frame
    /// is searched there, frames outside every segment are skipped, and the target goes back to display time.
    func step(_ direction: OverlayTimeline.Direction) {
        guard let t = timeline else { return }
        let now = player.currentTime().seconds
        let map = activeMap
        if map.isIdentity {
            guard let target = t.adjacentFrameTime(from: now, direction: direction) else { return }
            pause()
            seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: target))
            return
        }
        guard now.isFinite, var source = map.overlaySourceTime(forDisplay: now) else { return }
        var display: TimeInterval?
        while display == nil {
            guard let next = t.adjacentFrameTime(from: source, direction: direction) else { return }
            source = next
            display = map.displayTime(forSource: next)
        }
        guard let display else { return }
        pause()
        seekExactly(to: OverlayTimeline.seekTime(forPlayerTime: display))
    }

    private func seekExactly(to time: CMTime) {
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        updateCurrentTime(time)
    }
}
