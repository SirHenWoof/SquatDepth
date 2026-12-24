import CoreMedia
import Foundation
import Observation

/// One transport over two `PlaybackModel`s on a `CompareTimeline`.
/// Contract: Tests/SquatUITests/ComparePlaybackModelTests.swift.
///
/// - `time` is SHARED time; each side shows `timeline.displayTime(side, at: time)`.
/// - `activate()` (when both sides have results) mutes both, takes the players' compare callbacks, applies
///   `CompareAlignment.standard` and seeks to 0. `deactivate()` pauses and nils the callbacks.
/// - `play()` restarts at 0 from the end. It starts every side that is not holding its last frame at
///   `hostClock() + 0.1 s`, delayed by the side's `startTime` still ahead. A side that has ended is never played.
/// - A side paused by the system pauses both, except when that side is at its end (within 0.1 s).
/// - `canControl` is false (and both pause) while a side is loading or rebuilding; with one side unavailable the
///   other still plays.
@MainActor @Observable
final class ComparePlaybackModel {
    static let frameDuration = 1.0 / 30.0

    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var alignment: CompareAlignment = .starts
    /// Frames added to B's anchor.
    private(set) var nudgeFrames = 0

    var timeline: CompareTimeline { CompareTimeline(durationA: nil, durationB: nil, anchorA: 0, anchorB: 0) }
    var canControl: Bool { false }
    var isOverlayEnabled: Bool { false }

    init(
        a: PlaybackModel, b: PlaybackModel,
        hostClock: @escaping @MainActor () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) }
    ) {
        // Stub (task E4).
    }

    func activate() {}
    func deactivate() {}
    func hold(_ side: CompareSide) -> CompareHold? { nil }
    /// The side's display markers with their times on the shared clock.
    func sharedMarkers(_ side: CompareSide) -> [RepMarker] { [] }
    func repNumbers(_ side: CompareSide) -> [Int] { [] }
    func play() {}
    func pause() {}
    func seek(to shared: TimeInterval) {}
    func beginScrubbing() {}
    func endScrubbing() {}
    func step(_ d: OverlayTimeline.Direction) {}
    func toggleOverlay() {}
    func setAlignment(_ a: CompareAlignment) {}
    func nudge(frames: Int) {}
    func jump(a: Int?, b: Int?) {}
}
