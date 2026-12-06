import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

/// M5 C8: the recorder's pure state machine (`RecordingPhase` / `RecordingEvent` / `RecordingReducer`).
///
/// Decisions pinned here (coordinator, after review):
/// 1. Once finishing, the writer decides: only `writerFinished`/`writerFailed` (same destination) and `close` leave it.
///    Camera loss while recording keeps the frames: `.failed(.cameraUnavailable)` -> `.finishing(interrupted: true, ...)`.
/// 2. Writer identity: recording/finishing carry the destination; writer events for any other URL are ignored.
/// 3. `stopTapped` during the countdown (any n, including 0) -> `.previewing`; `limitReached` there is ignored.
/// 4. Interruption/backgrounding while configuring -> `.previewInterrupted`; a late `configured` is absorbed there.
@Suite("RecordingReducer (C8)")
struct RecordingReducerTests {
    /// The destination of the writer the phase is waiting on.
    static let mine = URL(fileURLWithPath: "/fake/imports/rec-1/recording.mov")
    /// Some other writer's destination (a stale or foreign writer).
    static let stale = URL(fileURLWithPath: "/fake/imports/rec-2/recording.mov")
    /// A clip already handed out (interrupted / finished phases).
    static let clip = URL(fileURLWithPath: "/fake/imports/rec-3/recording.mov")

    var mine: URL { Self.mine }
    var stale: URL { Self.stale }
    var clip: URL { Self.clip }

    func reduce(_ phase: RecordingPhase, _ event: RecordingEvent, settings: RecordingSettings = .standard) -> RecordingPhase {
        RecordingReducer.reduce(phase, event: event, settings: settings)
    }

    // MARK: Representatives

    static let failures = RecordingFailure.allCases

    /// One representative of every phase shape.
    static var allPhases: [RecordingPhase] {
        [
            .checkingPermission, .permissionDenied, .permissionRestricted, .configuring, .previewing, .previewInterrupted,
            .countdown(remaining: 3), .countdown(remaining: 1), .countdown(remaining: 0),
            .recording(elapsed: 12.5, destination: mine),
            .finishing(interrupted: false, destination: mine), .finishing(interrupted: true, destination: mine),
            .interrupted(clip: clip), .interrupted(clip: nil),
        ] + failures.map { .failed($0) } + [.finished(clip), .closed]
    }

    /// One representative of every event; writer events for the phase's own destination and for another one.
    static var allEvents: [RecordingEvent] {
        [
            .permissionGranted, .permissionDenied, .permissionRestricted, .configured,
            .startTapped, .countdownTick, .countdownCancelled, .recordingStarted(destination: stale), .elapsed(20),
            .stopTapped, .limitReached,
            .writerStopped(mine), .writerStopped(stale),
            .writerFinished(mine, duration: 30), .writerFinished(mine, duration: 1.5), .writerFinished(stale, duration: 30),
            .writerFailed(mine), .writerFailed(stale),
        ] + failures.map { .failed($0) } + [
            .interruptionBegan, .interruptionEnded, .backgrounded, .analyzeInterrupted, .discard, .close, .retry,
        ]
    }

    // MARK: Transition table (standard settings: 5 s countdown, 2 s minimum clip)

    struct Row: CustomStringConvertible {
        let phase: RecordingPhase
        let event: RecordingEvent
        let expected: RecordingPhase
        init(_ phase: RecordingPhase, _ event: RecordingEvent, _ expected: RecordingPhase) {
            self.phase = phase; self.event = event; self.expected = expected
        }
        var description: String { "\(event) from \(phase) -> \(expected)" }
    }

    /// `phase` + `.failed(f)` -> `.failed(f)` for every failure.
    static func failsOnEveryFailure(_ phase: RecordingPhase) -> [Row] {
        failures.map { Row(phase, .failed($0), .failed($0)) }
    }

    /// Every NON-identity (phase, event) -> expected triple over the representatives. Every pair not listed here
    /// must leave the phase unchanged.
    static var table: [Row] {
        let recording = RecordingPhase.recording(elapsed: 12.5, destination: mine)
        let finishingNormal = RecordingPhase.finishing(interrupted: false, destination: mine)
        let finishingInterrupted = RecordingPhase.finishing(interrupted: true, destination: mine)
        var rows: [Row] = [
            // Permission
            Row(.checkingPermission, .permissionGranted, .configuring),
            Row(.checkingPermission, .permissionDenied, .permissionDenied),
            Row(.checkingPermission, .permissionRestricted, .permissionRestricted),
            // Configuring
            Row(.configuring, .configured, .previewing),
            Row(.configuring, .interruptionBegan, .previewInterrupted),
            Row(.configuring, .backgrounded, .previewInterrupted),
            // Previewing
            Row(.previewing, .startTapped, .countdown(remaining: 5)),
            Row(.previewing, .interruptionBegan, .previewInterrupted),
            Row(.previewing, .backgrounded, .previewInterrupted),
            // Interrupted preview (a late `configured` is absorbed: deliberately absent)
            Row(.previewInterrupted, .interruptionEnded, .previewing),
            // Countdown 3
            Row(.countdown(remaining: 3), .countdownTick, .countdown(remaining: 2)),
            Row(.countdown(remaining: 3), .countdownCancelled, .previewing),
            Row(.countdown(remaining: 3), .stopTapped, .previewing),
            Row(.countdown(remaining: 3), .interruptionBegan, .previewInterrupted),
            Row(.countdown(remaining: 3), .backgrounded, .previewInterrupted),
            // Countdown 1
            Row(.countdown(remaining: 1), .countdownTick, .countdown(remaining: 0)),
            Row(.countdown(remaining: 1), .countdownCancelled, .previewing),
            Row(.countdown(remaining: 1), .stopTapped, .previewing),
            Row(.countdown(remaining: 1), .interruptionBegan, .previewInterrupted),
            Row(.countdown(remaining: 1), .backgrounded, .previewInterrupted),
            // Countdown 0 (start requested; countdownCancelled and ticks are ignored, stop still backs out)
            Row(.countdown(remaining: 0), .recordingStarted(destination: stale), .recording(elapsed: 0, destination: stale)),
            Row(.countdown(remaining: 0), .stopTapped, .previewing),
            Row(.countdown(remaining: 0), .interruptionBegan, .previewInterrupted),
            Row(.countdown(remaining: 0), .backgrounded, .previewInterrupted),
            // Recording into `mine`
            Row(recording, .elapsed(20), .recording(elapsed: 20, destination: mine)),
            Row(recording, .stopTapped, finishingNormal),
            Row(recording, .limitReached, finishingNormal),
            Row(recording, .interruptionBegan, finishingInterrupted),
            Row(recording, .backgrounded, finishingInterrupted),
            Row(recording, .writerStopped(mine), .failed(.writerFailed)),
            Row(recording, .writerFailed(mine), .failed(.writerFailed)),
            Row(recording, .failed(.cameraUnavailable), finishingInterrupted),
            // Finishing: only the same writer decides
            Row(finishingNormal, .writerFinished(mine, duration: 30), .finished(mine)),
            Row(finishingNormal, .writerFinished(mine, duration: 1.5), .failed(.tooShort)),
            Row(finishingNormal, .writerFailed(mine), .failed(.writerFailed)),
            Row(finishingInterrupted, .writerFinished(mine, duration: 30), .interrupted(clip: mine)),
            Row(finishingInterrupted, .writerFinished(mine, duration: 1.5), .interrupted(clip: nil)),
            Row(finishingInterrupted, .writerFailed(mine), .failed(.writerFailed)),
            // After an interrupted recording
            Row(.interrupted(clip: clip), .analyzeInterrupted, .finished(clip)),
            Row(.interrupted(clip: clip), .discard, .configuring),
            Row(.interrupted(clip: nil), .discard, .configuring),
        ]
        // Capture/setup failures before recording.
        for phase: RecordingPhase in [
            .configuring, .previewing, .previewInterrupted, .countdown(remaining: 3), .countdown(remaining: 1),
            .countdown(remaining: 0),
        ] {
            rows += failsOnEveryFailure(phase)
        }
        // While recording, every failure except camera loss (listed above) ends the run.
        rows += failures.filter { $0 != .cameraUnavailable }.map { Row(recording, .failed($0), .failed($0)) }
        // Retry after any failure.
        rows += failures.map { Row(.failed($0), .retry, .configuring) }
        // Close from every phase except `.closed` itself (identity).
        rows += allPhases.filter { $0 != .closed }.map { Row($0, .close, .closed) }
        return rows
    }

    /// The table only uses representatives, has no duplicate pairs and no identity rows (otherwise a typo could
    /// silently weaken the totality check).
    @Test func tableIsWellFormed() {
        let phases = Self.allPhases
        let events = Self.allEvents
        var seen: [String] = []
        for row in Self.table {
            #expect(phases.contains(row.phase), "not a representative phase: \(row)")
            #expect(events.contains(row.event), "not a representative event: \(row)")
            #expect(row.expected != row.phase, "identity row: \(row)")
            let key = "\(row.phase) | \(row.event)"
            #expect(!seen.contains(key), "duplicate pair: \(row)")
            seen.append(key)
        }
    }

    @Test func everyListedTransitionHappens() {
        for row in Self.table {
            #expect(reduce(row.phase, row.event) == row.expected, "\(row)")
        }
    }

    /// Totality: every representative (phase, event) pair NOT in the table leaves the phase unchanged.
    @Test func everyOtherPairIsUnchanged() {
        let listed = Self.table
        for phase in Self.allPhases {
            for event in Self.allEvents where !listed.contains(where: { $0.phase == phase && $0.event == event }) {
                #expect(reduce(phase, event) == phase, "\(event) from \(phase) must be ignored")
            }
        }
    }

    // MARK: Initial phase and settings

    @Test func startsByCheckingPermission() {
        #expect(RecordingPhase.initial == .checkingPermission)
    }

    @Test func countdownOptionsAreThreeFiveTenWithFiveAsDefault() {
        #expect(CountdownLength.allCases.map(\.seconds) == [3, 5, 10])
        #expect(CountdownLength.standard == .five)
        #expect(RecordingSettings.standard.countdown == .five)
        #expect(RecordingSettings.standard.limits == .standard)
    }

    // MARK: Permission

    @Test func deniedAndRestrictedAreTerminalApartFromClose() {
        for phase: RecordingPhase in [.permissionDenied, .permissionRestricted] {
            for event in Self.allEvents where event != .close {
                #expect(reduce(phase, event) == phase, "\(event) from \(phase)")
            }
            #expect(reduce(phase, .close) == .closed, "close from \(phase)")
        }
    }

    // MARK: Countdown

    @Test(arguments: CountdownLength.allCases)
    func startTappedBeginsTheCountdownAtTheConfiguredLength(length: CountdownLength) {
        #expect(reduce(.previewing, .startTapped, settings: RecordingSettings(countdown: length))
            == .countdown(remaining: length.seconds))
    }

    @Test func startTappedUsesFiveSecondsByDefault() {
        #expect(RecordingReducer.reduce(.previewing, event: .startTapped) == .countdown(remaining: 5))
    }

    @Test(arguments: CountdownLength.allCases)
    func eachTickDecrementsDownToZeroThenTicksAreIgnored(length: CountdownLength) {
        let settings = RecordingSettings(countdown: length)
        var phase = reduce(.previewing, .startTapped, settings: settings)
        var seen: [Int] = []
        for _ in 0..<(length.seconds + 3) {
            if case .countdown(let remaining) = phase { seen.append(remaining) }
            phase = reduce(phase, .countdownTick, settings: settings)
        }
        #expect(seen == Array((0...length.seconds).reversed()) + [0, 0], "ticks: \(seen)")
        #expect(phase == .countdown(remaining: 0))
    }

    @Test func recordingStartsOnlyAtZeroAndTakesTheWritersDestination() {
        #expect(reduce(.countdown(remaining: 0), .recordingStarted(destination: mine)) == .recording(elapsed: 0, destination: mine))
        for n in [1, 3, 5, 10] {
            #expect(reduce(.countdown(remaining: n), .recordingStarted(destination: mine)) == .countdown(remaining: n), "from \(n)")
        }
    }

    /// Decision 3: Stop during the countdown backs out to the preview at every n, including 0.
    @Test(arguments: [0, 1, 2, 3, 5, 10])
    func stopTappedDuringTheCountdownReturnsToPreview(remaining: Int) {
        #expect(reduce(.countdown(remaining: remaining), .stopTapped) == .previewing)
    }

    /// Decision 3: the limit is not acted on before recording; the model re-checks after `recordingStarted`.
    @Test(arguments: [0, 1, 3, 5, 10])
    func limitReachedDuringTheCountdownIsIgnored(remaining: Int) {
        #expect(reduce(.countdown(remaining: remaining), .limitReached) == .countdown(remaining: remaining))
    }

    @Test func cancellingTheCountdownAtZeroIsIgnoredButStopStillBacksOut() {
        #expect(reduce(.countdown(remaining: 0), .countdownCancelled) == .countdown(remaining: 0))
        #expect(reduce(.countdown(remaining: 0), .stopTapped) == .previewing)
    }

    // MARK: Recording

    @Test func elapsedUpdatesAndNeverDecreases() {
        #expect(reduce(.recording(elapsed: 0, destination: mine), .elapsed(1.5)) == .recording(elapsed: 1.5, destination: mine))
        #expect(reduce(.recording(elapsed: 4, destination: mine), .elapsed(3)) == .recording(elapsed: 4, destination: mine))
    }

    @Test(arguments: [Double.nan, -1, -.infinity, .infinity])
    func nonsenseElapsedIsIgnored(value: Double) {
        #expect(reduce(.recording(elapsed: 2, destination: mine), .elapsed(value)) == .recording(elapsed: 2, destination: mine))
    }

    @Test func elapsedSequenceIsMonotonic() {
        var phase = RecordingPhase.recording(elapsed: 0, destination: mine)
        var last = 0.0
        for value in [0.5, 0.4, 1, .nan, 2, -3, 2.5, 1] {
            phase = reduce(phase, .elapsed(value))
            guard case .recording(let elapsed, let destination) = phase else { Issue.record("left recording: \(phase)"); return }
            #expect(destination == mine)
            #expect(elapsed >= last)
            last = elapsed
        }
        #expect(last == 2.5)
    }

    /// Decision 1: losing the camera mid-recording keeps what was written (offered as an interrupted clip).
    @Test func cameraLossWhileRecordingFinishesAsInterrupted() {
        var phase = reduce(.recording(elapsed: 40, destination: mine), .failed(.cameraUnavailable))
        #expect(phase == .finishing(interrupted: true, destination: mine))
        phase = reduce(phase, .writerFinished(mine, duration: 40))
        #expect(phase == .interrupted(clip: mine))
    }

    @Test(arguments: RecordingFailure.allCases.filter { $0 != .cameraUnavailable })
    func otherFailuresWhileRecordingFail(failure: RecordingFailure) {
        #expect(reduce(.recording(elapsed: 3, destination: mine), .failed(failure)) == .failed(failure))
    }

    // MARK: Finishing: the writer decides (decision 1)

    @Test func failuresWhileFinishingAreIgnored() {
        for interrupted in [false, true] {
            let phase = RecordingPhase.finishing(interrupted: interrupted, destination: mine)
            for failure in RecordingFailure.allCases {
                #expect(reduce(phase, .failed(failure)) == phase, "\(failure) while finishing(interrupted: \(interrupted))")
            }
        }
    }

    @Test func onlyTheWriterOrCloseLeavesFinishing() {
        for interrupted in [false, true] {
            let phase = RecordingPhase.finishing(interrupted: interrupted, destination: mine)
            let leaving = Self.allEvents.filter { reduce(phase, $0) != phase }
            #expect(leaving == [.writerFinished(mine, duration: 30), .writerFinished(mine, duration: 1.5), .writerFailed(mine), .close],
                "finishing(interrupted: \(interrupted)) left on \(leaving)")
        }
    }

    /// The boundary is `RecordingLimits.isTooShort`: exactly the minimum is kept; NaN/infinite never is.
    @Test(arguments: [
        (2.0, false), (1.999, true), (0, true), (2.001, false), (Double.nan, true), (Double.infinity, true), (-1, true),
    ])
    func tooShortFollowsRecordingLimits(duration: Double, tooShort: Bool) {
        #expect(RecordingLimits.standard.isTooShort(duration: duration) == tooShort, "precondition on C6")
        let normal = reduce(.finishing(interrupted: false, destination: mine), .writerFinished(mine, duration: duration))
        #expect(normal == (tooShort ? .failed(.tooShort) : .finished(mine)), "duration \(duration)")
        let interrupted = reduce(.finishing(interrupted: true, destination: mine), .writerFinished(mine, duration: duration))
        #expect(interrupted == .interrupted(clip: tooShort ? nil : mine), "duration \(duration)")
    }

    @Test func tooShortUsesTheSettingsLimits() {
        let strict = RecordingSettings(limits: RecordingLimits(minClipDuration: 10))
        #expect(reduce(.finishing(interrupted: false, destination: mine), .writerFinished(mine, duration: 5), settings: strict)
            == .failed(.tooShort))
        let lax = RecordingSettings(limits: RecordingLimits(minClipDuration: 0.5))
        #expect(reduce(.finishing(interrupted: false, destination: mine), .writerFinished(mine, duration: 1), settings: lax)
            == .finished(mine))
    }

    // MARK: Writer identity (decision 2)

    @Test func writerEventsForAnotherDestinationAreIgnored() {
        let recording = RecordingPhase.recording(elapsed: 9, destination: mine)
        #expect(reduce(recording, .writerStopped(stale)) == recording)
        #expect(reduce(recording, .writerFailed(stale)) == recording)
        #expect(reduce(recording, .writerFinished(stale, duration: 30)) == recording)
        for interrupted in [false, true] {
            let finishing = RecordingPhase.finishing(interrupted: interrupted, destination: mine)
            #expect(reduce(finishing, .writerFinished(stale, duration: 30)) == finishing)
            #expect(reduce(finishing, .writerFinished(stale, duration: 1)) == finishing)
            #expect(reduce(finishing, .writerFailed(stale)) == finishing)
            #expect(reduce(finishing, .writerStopped(stale)) == finishing)
        }
    }

    /// While finishing, the writer reporting `.stopped` is expected; the outcome comes from writerFinished/Failed.
    @Test func ownWriterStoppedWhileFinishingIsIgnored() {
        for interrupted in [false, true] {
            let finishing = RecordingPhase.finishing(interrupted: interrupted, destination: mine)
            #expect(reduce(finishing, .writerStopped(mine)) == finishing)
        }
    }

    /// Regression for the review: writer failure -> retry -> new recording; the dead writer's late events must not
    /// end the new recording or its finish.
    @Test func staleEventsFromAnOldWriterAreIgnoredAfterRetry() {
        let first = URL(fileURLWithPath: "/fake/imports/rec-1/recording.mov")
        let second = URL(fileURLWithPath: "/fake/imports/rec-2/recording.mov")
        var phase = RecordingPhase.recording(elapsed: 30, destination: first)
        phase = reduce(phase, .writerStopped(first))
        #expect(phase == .failed(.writerFailed))
        for event: RecordingEvent in [.retry, .configured, .startTapped] { phase = reduce(phase, event) }
        for _ in 0..<5 { phase = reduce(phase, .countdownTick) }
        phase = reduce(phase, .recordingStarted(destination: second))
        #expect(phase == .recording(elapsed: 0, destination: second))

        // Late events from the first writer while the second records.
        for event: RecordingEvent in [.writerStopped(first), .writerFailed(first), .writerFinished(first, duration: 30)] {
            #expect(reduce(phase, event) == phase, "stale \(event) while recording")
        }
        phase = reduce(phase, .elapsed(6))
        phase = reduce(phase, .stopTapped)
        #expect(phase == .finishing(interrupted: false, destination: second))
        // ...and while the second finishes.
        for event: RecordingEvent in [.writerFailed(first), .writerFinished(first, duration: 30), .writerFinished(first, duration: 1)] {
            #expect(reduce(phase, event) == phase, "stale \(event) while finishing")
        }
        phase = reduce(phase, .writerFinished(second, duration: 6))
        #expect(phase == .finished(second))
    }

    // MARK: Interruptions (decision 4 and preview/countdown)

    @Test func interruptionWhileConfiguringPausesThePreview() {
        #expect(reduce(.configuring, .interruptionBegan) == .previewInterrupted)
        #expect(reduce(.configuring, .backgrounded) == .previewInterrupted)
    }

    @Test func configuredArrivingWhileInterruptedIsAbsorbed() {
        #expect(reduce(.previewInterrupted, .configured) == .previewInterrupted)
    }

    @Test func interruptedConfigurationResumesToPreviewWhenTheInterruptionEnds() {
        var phase = reduce(.configuring, .interruptionBegan)
        phase = reduce(phase, .configured)
        #expect(phase == .previewInterrupted)
        phase = reduce(phase, .interruptionEnded)
        #expect(phase == .previewing)
    }

    @Test func interruptionDuringPreviewOrCountdownPausesThePreview() {
        for phase: RecordingPhase in [.previewing, .countdown(remaining: 5), .countdown(remaining: 1), .countdown(remaining: 0)] {
            #expect(reduce(phase, .interruptionBegan) == .previewInterrupted, "interruption from \(phase)")
            #expect(reduce(phase, .backgrounded) == .previewInterrupted, "backgrounded from \(phase)")
        }
    }

    @Test func interruptionEndedResumesThePreviewNotTheCountdown() {
        var phase = reduce(.countdown(remaining: 3), .interruptionBegan)
        phase = reduce(phase, .interruptionEnded)
        #expect(phase == .previewing, "the countdown is cancelled; the user taps Start again")
    }

    @Test func interruptionOrBackgroundingWhileRecordingFinishesAsInterrupted() {
        #expect(reduce(.recording(elapsed: 10, destination: mine), .interruptionBegan) == .finishing(interrupted: true, destination: mine))
        #expect(reduce(.recording(elapsed: 10, destination: mine), .backgrounded) == .finishing(interrupted: true, destination: mine))
    }

    @Test func aUserStopThatIsAlreadyFinishingStaysANormalFinish() {
        let phase = RecordingPhase.finishing(interrupted: false, destination: mine)
        for event: RecordingEvent in [.interruptionBegan, .backgrounded, .failed(.cameraUnavailable)] {
            #expect(reduce(phase, event) == phase, "\(event)")
        }
    }

    @Test func analyzeWithNoUsableClipIsIgnored() {
        #expect(reduce(.interrupted(clip: nil), .analyzeInterrupted) == .interrupted(clip: nil))
    }

    // MARK: Paths

    @Test func happyPathThroughTheReducer() {
        let settings = RecordingSettings(countdown: .three)
        var phase = RecordingPhase.initial
        let events: [RecordingEvent] = [
            .permissionGranted, .configured, .startTapped, .countdownTick, .countdownTick, .countdownTick,
            .recordingStarted(destination: mine), .elapsed(1), .elapsed(12), .stopTapped, .writerFinished(mine, duration: 12.1),
        ]
        for event in events { phase = reduce(phase, event, settings: settings) }
        #expect(phase == .finished(mine))
    }

    @Test func interruptedPathThroughTheReducer() {
        var phase = RecordingPhase.recording(elapsed: 8, destination: mine)
        for event: RecordingEvent in [.backgrounded, .interruptionEnded, .writerFinished(mine, duration: 8), .analyzeInterrupted] {
            phase = reduce(phase, event)
        }
        #expect(phase == .finished(mine))
    }

    @Test func tooShortThenRetryThenRecordAgain() {
        var phase = RecordingPhase.recording(elapsed: 1, destination: mine)
        for event: RecordingEvent in [.stopTapped, .writerFinished(mine, duration: 1), .retry, .configured, .startTapped] {
            phase = reduce(phase, event)
        }
        #expect(phase == .countdown(remaining: 5))
    }

    // MARK: isBusy

    @Test func busyFromConfiguringThroughFinishing() {
        for phase in Self.allPhases {
            let busy: Bool
            switch phase {
            case .configuring, .previewing, .previewInterrupted, .countdown, .recording, .finishing: busy = true
            case .checkingPermission, .permissionDenied, .permissionRestricted, .interrupted, .failed, .finished, .closed: busy = false
            }
            #expect(phase.isBusy == busy, "\(phase)")
        }
    }
}

/// M5 C8: failures carry plain-language messages from `Copy`.
@Suite("RecordingFailure (C8)")
struct RecordingFailureTests {
    @Test func coversThePlannedCases() {
        let all = Set(RecordingFailure.allCases.map { "\($0)" })
        for name in ["tooShort", "writerFailed", "cameraUnavailable", "lowStorage", "configurationFailed"] {
            #expect(all.contains(name), "\(name) missing")
        }
    }

    @Test func everyCaseHasANonEmptyDistinctSentence() {
        let messages = RecordingFailure.allCases.map(\.userMessage)
        let analysis = Set(AnalysisFailure.allCases.map(\.userMessage))
        #expect(Set(messages).count == messages.count, "\(messages)")
        for (failure, message) in zip(RecordingFailure.allCases, messages) {
            #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(failure)")
            #expect(message.hasSuffix("."), "\(failure): \(message)")
            #expect(!analysis.contains(message), "\(failure) reuses an analysis message")
        }
    }

    @Test func pinnedTexts() {
        #expect(RecordingFailure.writerFailed.userMessage == "The recording couldn't be saved. Please try again.")
        #expect(RecordingFailure.cameraUnavailable.userMessage
            == "The camera isn't available right now. Close any other app using it, then try again.")
        #expect(RecordingFailure.configurationFailed.userMessage == "The camera couldn't be set up. Please try again.")
    }

    /// The too-short text names the real minimum, so changing the limit without the wording fails here.
    @Test func tooShortTextNamesTheMinimumDuration() {
        let seconds = Int(RecordingLimits.defaultMinClipDuration)
        #expect(RecordingFailure.tooShort.userMessage.contains("\(seconds) seconds"), "\(RecordingFailure.tooShort.userMessage)")
    }

    /// The wording lives in `Copy`: the model file itself contains no prose literals.
    @Test func recordingPhaseFileHasNoHardCodedUserFacingText() throws {
        let file = CopyLintTests.sources.appendingPathComponent("Model/RecordingPhase.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        var offences: [String] = []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            for literal in CopyLintTests.proseLiterals(in: line) { offences.append("\(index + 1): \"\(literal)\"") }
        }
        #expect(offences.isEmpty, "Move to Copy.swift: \(offences)")
    }
}
