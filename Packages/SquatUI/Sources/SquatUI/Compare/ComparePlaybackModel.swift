import CoreMedia
import Foundation
import Observation

/// One transport over two `PlaybackModel`s on a `CompareTimeline`.
/// Contract: Tests/SquatUITests/ComparePlaybackModelTests.swift.
///
/// - `time` is SHARED time; each side shows `timeline.displayTime(side, at: time)`.
/// - `activate()` (when both sides have results) mutes both, takes the players' compare callbacks, applies
///   `CompareAlignment.standard` and seeks to 0; while a side is still loading, the last two wait for it. Does
///   nothing when already active, so a re-pick of the person keeps the alignment. A side whose video was released
///   starts afresh once it is loaded again. `deactivate()` pauses and nils the callbacks.
/// - `play()` restarts at 0 from the end. It starts every side that is not at its end at `hostClock() + 0.1 s`,
///   delayed by the side's `startTime` still ahead. A side that has ended is never played (the player would restart
///   it from zero).
/// - A seek, alignment or nudge while playing stops both, moves them and starts them again together.
/// - Ending a scrub resumes what was playing, except at the end: it stays there.
/// - A new alignment or nudge keeps A on its frame and moves B.
/// - A side paused by the system pauses both, except when that side is at its end (within 0.1 s).
/// - `canControl` is false (and both pause) while a side is loading or rebuilding; with one side unavailable the
///   other still plays, on its own length.
@MainActor @Observable
final class ComparePlaybackModel {
    static let frameDuration = 1.0 / 30.0
    /// Time both players get to prepare before a synchronized start.
    private static let startDelay = 0.1
    /// A side that stops this close to its end has played to its end.
    private static let endTolerance = 0.1
    /// Moments closer than this show the same frame.
    private static let sameFrame = frameDuration / 2

    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var alignment: CompareAlignment = .starts
    /// Frames added to B's anchor.
    private(set) var nudgeFrames = 0

    /// The alignment's anchors. Stored, because a side has no markers while it is rebuilding.
    private var anchors: (a: TimeInterval, b: TimeInterval) = (0, 0)
    /// Between `activate()` and `deactivate()`.
    private(set) var isActive = false

    @ObservationIgnored private let a: PlaybackModel
    @ObservationIgnored private let b: PlaybackModel
    @ObservationIgnored private let hostClock: @MainActor () -> CMTime
    /// The standard alignment and the seek to 0 are still to be applied, once both sides have settled.
    @ObservationIgnored private var awaitsStandardAlignment = false
    /// Host time and shared time of the last synchronized start.
    @ObservationIgnored private var start: (host: CMTime, time: TimeInterval) = (.zero, 0)
    /// Sides that played to their end and have not been moved since.
    @ObservationIgnored private var ended: Set<CompareSide> = []
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var resumeAfterScrub = false

    init(
        a: PlaybackModel, b: PlaybackModel,
        hostClock: @escaping @MainActor () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) }
    ) {
        self.a = a
        self.b = b
        self.hostClock = hostClock
    }

    /// An unavailable side has no length: nothing would ever play its part.
    var timeline: CompareTimeline {
        CompareTimeline(
            durationA: a.state == .unavailable ? nil : a.duration,
            durationB: b.state == .unavailable ? nil : b.duration,
            anchorA: anchors.a, anchorB: anchors.b + Double(nudgeFrames) * Self.frameDuration)
    }

    var canControl: Bool {
        isActive && isSettled(a) && isSettled(b) && (a.canSeek || b.canSeek)
    }

    /// The overlay shows on at least one side (a side without an overlay never does).
    var isOverlayEnabled: Bool { a.isOverlayEnabled || b.isOverlayEnabled }

    func activate() {
        guard !isActive else { return }
        isActive = true
        awaitsStandardAlignment = true
        for side in CompareSide.allCases {
            let model = model(side)
            model.setMuted(true)
            model.onTimeUpdate = { [weak self] in self?.tick() }
            model.onPlayedToEnd = { [weak self] in self?.sideReachedEnd(side) }
            model.onSystemPlaybackChange = { [weak self] in self?.systemChanged(side, isPlaying: $0) }
            model.onStateChange = { [weak self] in self?.sideStateChanged() }
        }
        sideStateChanged()
    }

    func deactivate() {
        // Once another transport has taken the sides over, the callbacks are not this one's to remove.
        guard isActive else { return }
        stop()
        isActive = false
        isScrubbing = false
        resumeAfterScrub = false
        for model in [a, b] {
            model.onTimeUpdate = nil
            model.onPlayedToEnd = nil
            model.onSystemPlaybackChange = nil
            model.onStateChange = nil
        }
    }

    /// nil for an unavailable side: it shows no frame to hold.
    func hold(_ side: CompareSide) -> CompareHold? {
        model(side).state == .unavailable ? nil : timeline.hold(side, at: time)
    }

    /// The side's display markers with their times on the shared clock.
    func sharedMarkers(_ side: CompareSide) -> [RepMarker] {
        let timeline = timeline
        return model(side).displayMarkers.map { m in
            RepMarker(
                repNumber: m.repNumber, bottomTime: timeline.sharedTime(side, displayTime: m.bottomTime),
                startTime: m.startTime.map { timeline.sharedTime(side, displayTime: $0) },
                endTime: m.endTime.map { timeline.sharedTime(side, displayTime: $0) }, kind: m.kind)
        }
    }

    func repNumbers(_ side: CompareSide) -> [Int] { model(side).displayMarkers.map(\.repNumber) }

    // MARK: Controls

    func play() {
        guard canControl, !isPlaying else { return }
        if playableSides.isEmpty { move(to: 0) }
        startPlayableSides()
    }

    func pause() {
        guard isPlaying else { return }
        stop()
        settleOnTime()
    }

    func seek(to shared: TimeInterval) {
        guard canControl, shared.isFinite else { return }
        move(to: shared)
    }

    func beginScrubbing() {
        guard canControl, !isScrubbing else { return }
        isScrubbing = true
        resumeAfterScrub = isPlaying
        pause()
    }

    func endScrubbing() {
        let resume = resumeAfterScrub
        isScrubbing = false
        resumeAfterScrub = false
        // Released at the end: stay there. Only the Play button starts over.
        if resume, !playableSides.isEmpty { play() }
    }

    func step(_ d: OverlayTimeline.Direction) {
        guard canControl else { return }
        stop()
        switch d {
        case .next: move(to: time + Self.frameDuration)
        case .previous: move(to: time - Self.frameDuration)
        }
    }

    func toggleOverlay() { setOverlay(!isOverlayEnabled) }

    /// Also resets the nudge. Ignored when a side lacks the rep.
    func setAlignment(_ a: CompareAlignment) {
        guard canControl, isValid(a) else { return }
        realign(a, nudge: 0)
    }

    func nudge(frames: Int) {
        guard canControl, frames != 0 else { return }
        realign(alignment, nudge: nudgeFrames + frames)
    }

    /// A pair: lines the two reps up and shows both bottoms. One rep only (or one that has no marker): goes to the
    /// other's bottom on the current alignment. Neither: does nothing.
    func jump(a repA: Int?, b repB: Int?) {
        guard canControl else { return }
        if let repA, let repB, isValid(.reps(a: repA, b: repB)) {
            stop()
            lineUp(.reps(a: repA, b: repB), nudge: 0)
            move(to: timeline.sharedTime(.a, displayTime: anchors.a))
        } else if let marker = sharedMarker(.a, rep: repA) ?? sharedMarker(.b, rep: repB) {
            stop()
            move(to: marker.bottomTime)
        }
    }

    // MARK: Sides

    private func model(_ side: CompareSide) -> PlaybackModel {
        switch side {
        case .a: a
        case .b: b
        }
    }

    private func isSettled(_ model: PlaybackModel) -> Bool { model.canSeek || model.state == .unavailable }

    private func isValid(_ alignment: CompareAlignment) -> Bool {
        alignment.isValid(a: a.displayMarkers, b: b.displayMarkers)
    }

    private func sharedMarker(_ side: CompareSide, rep: Int?) -> RepMarker? {
        rep.flatMap { rep in sharedMarkers(side).first { $0.repNumber == rep } }
    }

    private func setOverlay(_ enabled: Bool) {
        for model in [a, b] where model.isOverlayEnabled != enabled { model.toggleOverlay() }
    }

    // MARK: Moving

    private func lineUp(_ alignment: CompareAlignment, nudge: Int) {
        self.alignment = alignment
        nudgeFrames = nudge
        anchors = alignment.anchors(a: a.displayMarkers, b: b.displayMarkers)
    }

    /// Lines the sides up differently, keeping A on its frame (A's start can move on the shared clock).
    private func realign(_ alignment: CompareAlignment, nudge: Int) {
        let now = isPlaying ? clockTime : time
        let sinceStartOfA = now - timeline.startTime(.a)
        lineUp(alignment, nudge: nudge)
        move(to: timeline.startTime(.a) + sinceStartOfA)
    }

    /// Moves both sides to a shared time, clamped; playback goes on from there.
    private func move(to shared: TimeInterval) {
        let wasPlaying = isPlaying
        stop()
        time = min(max(shared, 0), timeline.duration)
        for side in CompareSide.allCases { place(side) }
        if wasPlaying { startPlayableSides() }
    }

    private func place(_ side: CompareSide) {
        ended.remove(side)
        model(side).seek(toPlayerTime: timeline.displayTime(side, at: time))
    }

    /// After a stop: the players stop a moment apart, and that offset would add up over several pauses.
    private func settleOnTime() {
        let timeline = timeline
        for side in CompareSide.allCases
        where abs(model(side).currentTime - timeline.displayTime(side, at: time)) > Self.sameFrame {
            place(side)
        }
    }

    // MARK: Playing

    /// Ready and not at its end.
    private var playableSides: [CompareSide] {
        let timeline = timeline
        return CompareSide.allCases.filter {
            model($0).canSeek && !ended.contains($0) && time < timeline.endTime($0) - Self.sameFrame
        }
    }

    private func startPlayableSides() {
        let sides = playableSides
        guard !sides.isEmpty else { return }
        let timeline = timeline
        let host = hostClock() + Self.hostInterval(Self.startDelay)
        start = (host, time)
        isPlaying = true
        for side in sides {
            let wait = max(timeline.startTime(side) - time, 0)
            model(side).play(atHostTime: host + Self.hostInterval(wait))
        }
    }

    private static func hostInterval(_ seconds: TimeInterval) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
    }

    /// Shared time by the host clock while playing.
    private var clockTime: TimeInterval {
        min(start.time + max((hostClock() - start.host).seconds, 0), timeline.duration)
    }

    /// Pauses both sides where they are; `time` is the moment of the stop.
    private func stop() {
        guard isPlaying else { return }
        time = clockTime
        isPlaying = false
        for model in [a, b] where model.isPlaying { model.pause() }
    }

    private func finish() {
        stop()
        time = timeline.duration
        settleOnTime()
    }

    // MARK: Player callbacks

    private func tick() {
        guard isPlaying else { return }
        time = clockTime
        if time >= timeline.duration { finish() }
    }

    /// The side holds its last frame while the other plays on. No tick may follow the end of the longer side.
    private func sideReachedEnd(_ side: CompareSide) {
        ended.insert(side)
        let timeline = timeline
        if isPlaying, timeline.endTime(side) >= timeline.duration - Self.sameFrame { finish() }
    }

    private func systemChanged(_ side: CompareSide, isPlaying sideIsPlaying: Bool) {
        let model = model(side)
        if sideIsPlaying {
            if !isPlaying { model.pause() }  // never one side alone
            return
        }
        guard isPlaying else { return }
        // The player pauses itself at the end, before or after it reports the end.
        if let duration = model.duration, model.currentTime >= duration - Self.endTolerance {
            sideReachedEnd(side)
            return
        }
        // The report can come late (the app was suspended): the clock ran on, the side did not.
        let stoppedAt = timeline.sharedTime(side, displayTime: model.currentTime)
        stop()
        time = min(time, stoppedAt)
        settleOnTime()
    }

    /// A side was loaded, released, rebuilt for another person, or failed.
    private func sideStateChanged() {
        if a.state == .idle || b.state == .idle { awaitsStandardAlignment = true }
        guard canControl else {
            resumeAfterScrub = false
            pause()
            return
        }
        if awaitsStandardAlignment {
            awaitsStandardAlignment = false
            lineUp(.standard(a: a.displayMarkers, b: b.displayMarkers), nudge: 0)
            move(to: 0)
        } else if isValid(alignment) {
            realign(alignment, nudge: nudgeFrames)  // the reps may have moved
        } else {
            realign(.standard(a: a.displayMarkers, b: b.displayMarkers), nudge: 0)
        }
        // A rebuilt side comes back with its overlay on: both follow.
        if isOverlayEnabled { setOverlay(true) }
    }
}
