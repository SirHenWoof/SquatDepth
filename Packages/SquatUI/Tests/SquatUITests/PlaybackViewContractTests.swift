import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Milestone 4 (T11 -> T12): non-pixel contracts of the playback views (what each view shows and with which
// strings). VoiceOver behaviour, Dynamic Type layout and Reduce Motion are device checks (T15).

// MARK: - RepTimelineStrip

@MainActor
@Suite("Rep timeline strip")
struct RepTimelineStripTests {
    func strip(_ p: OverlayPresentation, duration: TimeInterval) -> RepTimelineStrip {
        RepTimelineStrip(markers: p.markers, duration: duration)
    }

    @Test func oneItemPerMarkerCopiedVerbatimFromTheFormatter() throws {
        let p = PlaybackScenarios.presentation(markerCount: 3)
        let items = strip(p, duration: 10).items
        try #require(items.count == 3, "one separate button per marker; got \(items.count)")
        for (item, m) in zip(items, p.markers) {
            #expect(item.repNumber == m.repNumber)
            #expect(item.symbol == m.symbol)
            #expect(item.label == m.label)
            #expect(item.accessibilityLabel == m.accessibilityLabel)
        }
        #expect(Set(items.map(\.symbol)).count == 3, "pass/fail/uncertain markers have distinct shapes")
    }

    @Test func itemsArePositionedByBottomTimeOverTheDuration() throws {
        let p = PlaybackScenarios.presentation(markerCount: 3)  // bottoms 1.5, 4.0, 6.5
        let items = strip(p, duration: 10).items
        try #require(items.count == 3)
        #expect(items.map(\.fraction) == [0.15, 0.4, 0.65])
    }

    @Test func fractionClampsAndHandlesBadDurations() {
        #expect(RepTimelineStrip.fraction(forPlayerTime: 5, duration: 10) == 0.5)
        #expect(RepTimelineStrip.fraction(forPlayerTime: 2.5, duration: 10) == 0.25)
        #expect(RepTimelineStrip.fraction(forPlayerTime: 12, duration: 10) == 1, "past the end clamps to 1")
        #expect(RepTimelineStrip.fraction(forPlayerTime: -1, duration: 10) == 0, "before the start clamps to 0")
        for d in [0, -5, Double.nan, .infinity] {
            #expect(RepTimelineStrip.fraction(forPlayerTime: 5, duration: d) == 0, "duration \(d)")
        }
        #expect(RepTimelineStrip.fraction(forPlayerTime: .nan, duration: 10) == 0)
        #expect(RepTimelineStrip.fraction(forPlayerTime: .infinity, duration: 10) == 0)
    }

    @Test func thirtyMarkersAreAllListedInOrderWithinTheStrip() throws {
        let p = PlaybackScenarios.presentation(markerCount: 30)  // bottoms 1.5 ... 74
        let items = strip(p, duration: 80).items
        try #require(items.count == 30)
        #expect(items.map(\.repNumber) == Array(1...30))
        #expect(items.allSatisfy { (0...1).contains($0.fraction) })
        #expect(zip(items, items.dropFirst()).allSatisfy { $0.fraction < $1.fraction }, "strictly increasing positions")
        #expect(abs(items[29].fraction - 74.0 / 80) < 1e-12)
    }

    @Test func aVeryLongClipKeepsPositionsExact() throws {
        let t = OverlayTimeline(frames: [OverlayFrame(time: 0)], markers: [
            RepMarker(repNumber: 1, bottomTime: 3725.3, startTime: nil, endTime: nil, kind: .depthMet),
        ])
        let p = OverlayFormatter.present(t, topOfKneeOffset: 0)
        let items = strip(p, duration: 3800).items
        try #require(items.count == 1)
        #expect(abs(items[0].fraction - 3725.3 / 3800) < 1e-12)
    }

    @Test func badDurationsStillListEveryMarkerForVoiceOver() {
        let p = PlaybackScenarios.presentation(markerCount: 3)
        for d in [0, -1, Double.nan] {
            let items = strip(p, duration: d).items
            #expect(items.count == 3, "duration \(d)")
            #expect(items.allSatisfy { $0.fraction == 0 })
        }
    }

    @Test func noMarkersNoItems() {
        #expect(strip(PlaybackScenarios.presentation(markerCount: 0), duration: 10).items.isEmpty)
    }
}

// MARK: - PlaybackControls

@MainActor
@Suite("Playback controls")
struct PlaybackControlsTests {
    func controls(playing: Bool = false, step: Bool = true, overlay: Bool = true, enabled: Bool = true) -> PlaybackControls {
        PlaybackControls(isPlaying: playing, currentTime: 1, duration: 10, canStepFrames: step, isOverlayAvailable: overlay, isOverlayEnabled: enabled)
    }

    @Test func withATimelineEveryControlIsShown() {
        #expect(controls().visibleControls == [.playPause, .scrubber, .previousFrame, .nextFrame, .overlayToggle])
    }

    @Test func frameStepControlsAreHiddenWhenFramesCannotBeStepped() {
        let c = controls(step: false, overlay: false, enabled: false)
        #expect(c.visibleControls == [.playPause, .scrubber, .overlayToggle])
        #expect(!c.visibleControls.contains(.previousFrame) && !c.visibleControls.contains(.nextFrame))
    }

    @Test func overlayToggleIsEnabledExactlyWhenAnOverlayExists() {
        #expect(controls(overlay: true, enabled: true).isOverlayToggleEnabled)
        #expect(controls(overlay: true, enabled: false).isOverlayToggleEnabled, "hidden overlay can be turned back on")
        #expect(!controls(step: false, overlay: false, enabled: false).isOverlayToggleEnabled, "plain video: disabled")
        #expect(controls(step: false, overlay: false, enabled: false).visibleControls.contains(.overlayToggle),
                "disabled, not hidden")
    }

    @Test func everyLabelComesFromCopy() {
        let paused = controls(playing: false), playing = controls(playing: true)
        let labels = [
            ("play", paused.playPauseLabel), ("pause", playing.playPauseLabel), ("previous frame", paused.previousFrameLabel),
            ("next frame", paused.nextFrameLabel), ("scrubber", paused.scrubberLabel), ("overlay toggle", paused.overlayToggleLabel),
        ]
        for (name, label) in labels {
            #expect(CopySource.containsLiteral(label), "\(name) label '\(label)' must be a non-empty Copy string")
        }
        #expect(paused.playPauseLabel != playing.playPauseLabel, "play and pause read differently")
        #expect(paused.previousFrameLabel != paused.nextFrameLabel)
        #expect(paused.overlayToggleLabel == controls(enabled: false).overlayToggleLabel, "one fixed toggle label")
    }

    @Test func labelsNeverCarryVerdictWording() {
        let c = controls()
        for label in [c.playPauseLabel, c.previousFrameLabel, c.nextFrameLabel, c.scrubberLabel, c.overlayToggleLabel] {
            for v in AccessibilityContractTests.verdictTexts { #expect(!label.contains(v)) }
        }
    }
}

// MARK: - RepRowView "Show in video"

@MainActor
@Suite("Rep row: show in video")
struct RepRowShowInVideoTests {
    var row: ResultsPresentation.RepRow {
        ResultsFormatter.present(
            analysis: AnalysisResult(reps: [Fixtures.rep()], warnings: [], sideUsed: .left),
            selection: Fixtures.selection(.chosen)).rows[0]
    }

    @Test func theExistingInitHasNoButton() {
        #expect(!RepRowView(row: row).showsShowInVideoButton)
    }

    @Test func aClosureShowsTheButtonWithCopyText() {
        let view = RepRowView(row: row, onShowInVideo: {})
        #expect(view.showsShowInVideoButton)
        #expect(CopySource.containsLiteral(view.showInVideoLabel), "'\(view.showInVideoLabel)' must be a Copy string")
    }

    @Test func nilClosureHidesTheButton() {
        #expect(!RepRowView(row: row, onShowInVideo: nil).showsShowInVideoButton)
    }
}

// MARK: - PlaybackSection

@MainActor
@Suite("Playback section", .timeLimit(.minutes(1)))
struct PlaybackSectionTests {
    func section(_ model: PlaybackModel, offset: Double = 0) -> PlaybackSection {
        PlaybackSection(playback: model, topOfKneeOffset: offset, contentAspect: 16.0 / 9.0)
    }

    @Test func idleAndLoadingShowLoading() async throws {
        let probe = BuildProbe(.ready(PlaybackScenarios.timeline()))
        probe.gate(call: 0)
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: probe.closure)
        #expect(section(model).content == .loading)
        let file = try makeVideoFile()
        defer { removeVideoFile(file) }
        model.load(session: Fixtures.session(url: file))
        #expect(section(model).content == .loading)
        #expect(section(model).overlayPresentation == nil)
        #expect(section(model).legend == nil)
        probe.open(call: 0)
        await model.waitForPendingBuild()
    }

    @Test func unavailableShowsTheVideoUnavailableCopy() async throws {
        let model = try await PlaybackRig.model(.unavailable)
        let content = section(model).content
        guard case .unavailable(let message) = content else {
            Issue.record("expected .unavailable, got \(content)"); return
        }
        #expect(CopySource.containsLiteral(message), "'\(message)' must come from Copy")
        #expect(message.localizedCaseInsensitiveContains("unavailable"), "the plan's wording: Video unavailable")
        #expect(section(model).overlayPresentation == nil)
    }

    @Test func plainVideoShowsTheVideoWithoutOverlay() async throws {
        for kind in [PlaybackRig.Kind.mismatch, .ambiguous] {
            let (model, file) = try await PlaybackRig.ready(kind)
            defer { removeVideoFile(file) }
            #expect(section(model).content == .video(showsOverlay: false), "\(kind)")
            #expect(section(model).overlayPresentation == nil, "\(kind)")
            #expect(section(model).legend == nil, "\(kind)")
        }
    }

    @Test func aTimelineShowsTheOverlayItsPresentationAndTheLegend() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let t = try #require(model.state.timeline)
        #expect(section(model).content == .video(showsOverlay: true))
        #expect(section(model).overlayPresentation == OverlayFormatter.present(t, topOfKneeOffset: 0))
        #expect(section(model).legend == Copy.overlayLegend)
        #expect(section(model, offset: 0.1).overlayPresentation?.kneeLineLabel == Copy.kneeLineGenericLabel)
        #expect(section(model, offset: 0.1).legend == nil, "the legend wording is only true for the joint centre")

        model.toggleOverlay()
        #expect(section(model).content == .video(showsOverlay: false), "overlay hidden by the user")
        #expect(section(model).legend == nil, "no legend while the overlay is hidden")
    }

    @Test func frontViewShowsTheLinesRealMarkersTheLegendAndTheCaveat() async throws {
        let (model, file) = try await PlaybackRig.ready(.frontView)
        defer { removeVideoFile(file) }
        let caveat = "Less reliable from this angle."
        #expect(section(model).content == .video(showsOverlay: true))
        let p = try #require(section(model).overlayPresentation)
        #expect(p.kneeLineLabel == Copy.kneeLineJointLabel && p.hipLineLabel == Copy.hipLineLabel, "lines shown")
        #expect(p.markers.map(\.kind) == [.depthMet, .aboveParallel, .couldntTell])
        #expect(p.markers.allSatisfy { $0.accessibilityLabel.hasSuffix(", " + caveat) })
        #expect(section(model).legend == Copy.overlayLegend, "offset 0: legend shown as on a side view")
        #expect(section(model).viewCaveat == caveat, "the caveat is shown with the legend")
        #expect(section(model, offset: 0.1).legend == nil, "the legend wording is only true for the joint centre")
        #expect(section(model, offset: 0.1).viewCaveat == caveat, "the caveat does not depend on the offset")

        model.toggleOverlay()
        #expect(section(model).content == .video(showsOverlay: false))
        #expect(section(model).legend == nil && section(model).viewCaveat == nil, "nothing under the player while the overlay is hidden")
    }

    @Test func sideViewHasNoCaveatUnderThePlayer() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        #expect(section(model).viewCaveat == nil)
        #expect(section(model).overlayPresentation?.viewCaveat == nil)
    }
}

// MARK: - Rig: a PlaybackModel driven to each state with a FakePlayer

@MainActor
enum PlaybackRig {
    enum Kind: CaseIterable {
        case normal, frontView, hole, noDetection, mismatch, ambiguous, thirtyMarkers, veryLongClip
    }

    static func build(_ kind: Kind) -> OverlayBuildResult {
        switch kind {
        case .normal: .ready(PlaybackScenarios.timeline())
        case .frontView: .ready(PlaybackScenarios.timeline(frontView: true))
        case .hole:
            .ready(PlaybackScenarios.timeline { t in
                // Every other frame is a hole; frame 0 has a detection so the overlay is enabled.
                Int((t * 30).rounded()) % 2 == 1 ? PlaybackScenarios.holeFrame(time: t) : PlaybackScenarios.normalFrame(time: t)
            })
        case .noDetection:
            .ready(PlaybackScenarios.timeline { t in
                t < 0.5 ? PlaybackScenarios.noDetectionFrame(time: t) : PlaybackScenarios.normalFrame(time: t)
            })
        case .mismatch: .mismatch
        case .ambiguous: .ready(PlaybackScenarios.timeline(markerCount: 0) { OverlayFrame(time: $0) })  // no detection anywhere
        case .thirtyMarkers: .ready(PlaybackScenarios.timeline(duration: 80, markerCount: 30))
        case .veryLongClip:
            // ~62 minutes at 30 fps (111,750 frames); light frames keep the fixture cheap.
            .ready(PlaybackScenarios.timeline(duration: 3725, markerCount: 30, markerSpacing: 120) { OverlayFrame(time: $0, hasDetection: true) })
        }
    }

    /// A model in `.ready` for `kind`; the caller removes the file.
    static func ready(_ kind: Kind) async throws -> (PlaybackModel, URL) {
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: { [b = build(kind)] _ in b })
        let file = try makeVideoFile()
        model.load(session: Fixtures.session(url: file))
        let ok = await waitForPlayback(model, "ready (\(kind))") { $0.isReady }
        if !ok { removeVideoFile(file) }
        try #require(ok)
        return (model, file)
    }

    enum Simple { case idle, unavailable }

    static func model(_ s: Simple) async throws -> PlaybackModel {
        let model = PlaybackModel(player: FakePlayer(), buildTimeline: { _ in .mismatch })
        if s == .unavailable {
            let gone = try Fixtures.tempDirectory().appendingPathComponent("gone.mov")
            defer { removeVideoFile(gone) }
            model.load(session: Fixtures.session(url: gone))
            await waitForPlayback(model, "unavailable") { $0 == .unavailable }
        }
        return model
    }
}
