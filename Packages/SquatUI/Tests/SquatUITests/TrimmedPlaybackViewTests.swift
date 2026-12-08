import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// T5 (docs/trimmed-playback-plan.md): the views of trimmed playback, pinned through pure seams.
//
// CONTRACT (the engineer implements; update the header comments of the views)
//  * Copy (all new, all in Copy.swift): `showFullVideo` "Show full video", `showFullVideoHint` "Plays the whole
//    recording", `showAnalysedPart` "Show analyzed part", `showAnalysedPartHint` (its own text),
//    `scopeValueTrimmed` / `scopeValueFull` (name the current scope), `scopeAnnouncementTrimmed` /
//    `scopeAnnouncementFull` (posted after the change), `notAnalysedChip` "Not analyzed",
//    `historyVideoTrimmedNote` "Only the analyzed part of this video was saved." All non-empty and distinct.
//  * `OverlayPresentation.notAnalysedText` (set by `OverlayFormatter.present` to `Copy.notAnalysedChip`).
//  * `PlaybackSection.overlayPresentation` is built from `playback.displayMarkers` (display time; a marker with
//    nil start/end time is fine); `PlaybackSection.stripDuration == playback.duration ?? 0`.
//  * `PlaybackSection.controls(for:allowsScopeSwitch:)` is the `PlaybackControls` the section renders
//    (`ControlsHost` calls it): scope, `canShowFullVideo` (false when `!allowsScopeSwitch`), `canSeek`.
//  * `PlaybackControls`: `.scopeToggle` in `visibleControls` iff `showsScopeButton` (= canShowFullVideo), after the
//    overlay toggle in `rowOrder`; enabled iff `canSeek`; label / hint / value by scope; `scopeAnnouncement(
//    switchingTo:)`; `minimumTargetSize` (>= 44, used as `minHeight: Self.minimumTargetSize`);
//    `usesVerticalLayout(_:)` (== isAccessibilitySize, used by `body`).
//  * `ResultsView.showInVideoAvailability(forRep:)`: hidden without a jumpable player, disabled when the rep's
//    marker was dropped (`!playback.canJump(toRep:)`), else enabled; `RepRowView.isShowInVideoEnabled`.
//  * `ResultsView.showsScopeButton` = `allowsScopeSwitch && playback.canShowFullVideo`.

@MainActor
@Suite("Trimmed playback views: strip", .timeLimit(.minutes(1)))
struct TrimmedStripTests {
    func section(_ model: PlaybackModel) -> PlaybackSection {
        PlaybackSection(playback: model, topOfKneeOffset: 0, contentAspect: 16.0 / 9.0)
    }

    @Test func markersAreOnTheDisplayTimeline() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let source = try #require(model.state.timeline).markers
        let shown = model.displayMarkers
        try #require(source.count == 2 && shown.count == 2, "setup")
        let p = try #require(section(model).overlayPresentation)
        #expect(p.markers.count == 2)
        for (marker, display) in zip(p.markers, shown) {
            #expect(abs(marker.bottomTime - display.bottomTime) < 1e-9, "rep \(marker.repNumber): \(marker.bottomTime) vs display \(display.bottomTime)")
            #expect(marker.accessibilityLabel.contains(Copy.bottomTime(ResultsFormatter.formatTime(display.bottomTime))),
                    "VoiceOver reads display times: \(marker.accessibilityLabel)")
        }
        #expect(p.markers[1].bottomTime < source[1].bottomTime - 1, "rep 2 moved left by the trimmed gap and lead-in")
    }

    @Test func theStripSpansTheDisplayDuration() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let duration = try #require(model.duration)
        #expect(section(model).stripDuration == duration)
        #expect(abs(duration - scene.map.displayDuration) < 1e-9)
        let items = RepTimelineStrip(markers: try #require(section(model).overlayPresentation).markers, duration: section(model).stripDuration).items
        #expect(items.count == 2)
        #expect(items.allSatisfy { (0...1).contains($0.fraction) })
        #expect(items[1].fraction > items[0].fraction)
        #expect(items[1].fraction < 1, "rep 2 is inside the display timeline, not clamped to the end")
    }

    @Test func aMarkerWithNoEndOrStartTimeIsTolerated() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        var t = scene.timeline
        t.markers = t.markers.map { RepMarker(repNumber: $0.repNumber, bottomTime: $0.bottomTime, startTime: nil, endTime: nil, kind: $0.kind) }
        let (model, _, _) = scene.makeModel(timeline: t)
        try await scene.loadReady(model)
        #expect(model.displayMarkers.count == 2)
        #expect(model.displayMarkers.allSatisfy { $0.startTime == nil && $0.endTime == nil })
        let p = try #require(section(model).overlayPresentation)
        #expect(p.markers.count == 2)
        #expect(RepTimelineStrip(markers: p.markers, duration: section(model).stripDuration).items.count == 2)
    }

    @Test func aDroppedMarkerIsNotOnTheStrip() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        // A saved video that holds only window 1: rep 2 is outside it.
        try await scene.loadReady(model, savedSegments: [scene.map.segments[0].sourceRange])
        #expect(model.displayMarkers.map(\.repNumber) == [1])
        let p = try #require(section(model).overlayPresentation)
        #expect(p.markers.map(\.repNumber) == [1], "the strip lists only the markers that exist on the display timeline")
    }

    @Test func anUntrimmedClipKeepsTodaysStrip() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let t = try #require(model.state.timeline)
        #expect(section(model).overlayPresentation == OverlayFormatter.present(t, topOfKneeOffset: 0))
        #expect(section(model).stripDuration == (model.duration ?? 0))
    }
}

@MainActor
@Suite("Trimmed playback views: rep rows", .timeLimit(.minutes(1)))
struct TrimmedRepRowTests {
    func results(_ scene: TrimPlaybackScene, _ model: PlaybackModel?) -> ResultsView {
        ResultsView(presentation: ResultsFormatter.present(scene.session), playback: model, onChooseAnother: {})
    }

    @Test func showInVideoFollowsCanJump() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        #expect(results(scene, model).showInVideoAvailability(forRep: 1) == .hidden, "idle: no timeline, no buttons (as today)")
        #expect(results(scene, nil).showInVideoAvailability(forRep: 1) == .hidden, "no player")
        try await scene.loadReady(model)
        #expect(results(scene, model).showInVideoAvailability(forRep: 1) == .enabled)
        #expect(results(scene, model).showInVideoAvailability(forRep: 2) == .enabled)
    }

    @Test func aRepOutsideTheSavedVideoHasADisabledButton() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model, savedSegments: [scene.map.segments[0].sourceRange])
        try #require(model.canJump(toRep: 1) && !model.canJump(toRep: 2), "setup")
        #expect(results(scene, model).showInVideoAvailability(forRep: 1) == .enabled)
        #expect(results(scene, model).showInVideoAvailability(forRep: 2) == .disabled,
                "shown but disabled: canJump(toRep:) is false")
    }

    @Test func anUntrimmedClipStaysEnabledForEveryRep() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let view = ResultsView(presentation: ResultsFormatter.present(Fixtures.session(url: file)), playback: model, onChooseAnother: {})
        for rep in 1...3 { #expect(view.showInVideoAvailability(forRep: rep) == .enabled, "rep \(rep)") }
    }

    @Test func theRowButtonCanBeDisabled() {
        let row = ResultsFormatter.present(
            analysis: AnalysisResult(reps: [Fixtures.rep()], warnings: [], sideUsed: .left),
            selection: Fixtures.selection(.chosen)).rows[0]
        #expect(RepRowView(row: row, onShowInVideo: {}).isShowInVideoButtonEnabled, "enabled by default")
        let off = RepRowView(row: row, onShowInVideo: {}, isShowInVideoEnabled: false)
        #expect(off.showsShowInVideoButton, "still shown")
        #expect(!off.isShowInVideoButtonEnabled)
    }
}

@MainActor
@Suite("Trimmed playback views: scope button", .timeLimit(.minutes(1)))
struct ScopeButtonTests {
    func controls(
        scope: PlaybackModel.Scope = .trimmed, canShowFullVideo: Bool = true, canSeek: Bool = true, step: Bool = true
    ) -> PlaybackControls {
        PlaybackControls(
            isPlaying: false, currentTime: 1, duration: 10, canStepFrames: step, isOverlayAvailable: step,
            isOverlayEnabled: true, canSeek: canSeek, scope: scope, canShowFullVideo: canShowFullVideo)
    }

    // MARK: Visibility and order

    @Test func shownOnlyWhenTheClipWasTrimmed() {
        #expect(controls(canShowFullVideo: true).showsScopeButton)
        #expect(controls(canShowFullVideo: true).visibleControls.contains(.scopeToggle))
        #expect(controls(canShowFullVideo: true, step: false).visibleControls == [.playPause, .scrubber, .overlayToggle, .scopeToggle])
        #expect(controls(canShowFullVideo: true).visibleControls == [.playPause, .scrubber, .previousFrame, .nextFrame, .overlayToggle, .scopeToggle])
    }

    @Test func anUntrimmedClipShowsExactlyTodaysControls() {
        let c = controls(canShowFullVideo: false)
        #expect(!c.showsScopeButton)
        #expect(c.visibleControls == [.playPause, .scrubber, .previousFrame, .nextFrame, .overlayToggle])
        #expect(controls(canShowFullVideo: false, step: false).visibleControls == [.playPause, .scrubber, .overlayToggle])
        #expect(c.rowOrder == [.previousFrame, .playPause, .nextFrame, .overlayToggle])
        // The default init (every existing call site) has no scope button.
        let plain = PlaybackControls(isPlaying: false, currentTime: 0, duration: 10, canStepFrames: true, isOverlayAvailable: true, isOverlayEnabled: true)
        #expect(!plain.showsScopeButton)
        #expect(!plain.visibleControls.contains(.scopeToggle))
    }

    @Test func theButtonSitsAfterTheOverlayToggleInTheControlsRow() {
        #expect(controls().rowOrder == [.previousFrame, .playPause, .nextFrame, .overlayToggle, .scopeToggle])
        #expect(controls(step: false).rowOrder == [.playPause, .overlayToggle, .scopeToggle])
    }

    // MARK: Compact layout (review fix: the row plus the scope button overflowed a 288-361 pt wide phone)

    @Test func theScopeButtonHasItsOwnLineBelowTheTransportRow() {
        #expect(controls().compactButtonLines == [[.previousFrame, .playPause, .nextFrame, .overlayToggle], [.scopeToggle]])
        #expect(controls(step: false).compactButtonLines == [[.playPause, .overlayToggle], [.scopeToggle]])
        #expect(controls(scope: .full).compactButtonLines.last == [.scopeToggle], "the way back too")
        #expect(controls(canSeek: false).compactButtonLines.last == [.scopeToggle], "disabled, still on its own line")
    }

    @Test func anUntrimmedClipKeepsTodaysSingleRow() {
        #expect(controls(canShowFullVideo: false).compactButtonLines == [[.previousFrame, .playPause, .nextFrame, .overlayToggle]])
        #expect(controls(canShowFullVideo: false, step: false).compactButtonLines == [[.playPause, .overlayToggle]])
        let plain = PlaybackControls(isPlaying: false, currentTime: 0, duration: 10, canStepFrames: true, isOverlayAvailable: true, isOverlayEnabled: true)
        #expect(plain.compactButtonLines.count == 1)
    }

    @Test func everyCompactLineHoldsOnlyVisibleControlsAndEachButtonOnce() {
        for c in [controls(), controls(step: false), controls(canShowFullVideo: false), controls(scope: .full)] {
            let all = c.compactButtonLines.flatMap { $0 }
            #expect(all == c.rowOrder, "lines are the reading order split, nothing added or lost")
            #expect(Set(all).isSubset(of: c.visibleControls))
            #expect(c.compactButtonLines.filter { $0.contains(.scopeToggle) }.allSatisfy { $0 == [.scopeToggle] })
        }
    }

    @Test func theBodyRendersTheScopeButtonOnItsOwnLine() throws {
        let text = try String(contentsOf: CopyLintTests.sources.appendingPathComponent("Views/PlaybackControls.swift"), encoding: .utf8)
        #expect(!text.contains("scopeButton.fixedSize()"), "the scope button is not squeezed into the transport row")
        #expect(text.contains("compactButtonLines"), "body follows the pinned line model")
    }

    // MARK: Enabled

    @Test func disabledUnlessThePlayerIsReady() {
        #expect(controls(canSeek: true).isScopeButtonEnabled)
        #expect(!controls(canSeek: false).isScopeButtonEnabled, "loading / rebuilding / unavailable: visible but disabled")
        #expect(controls(canSeek: false).showsScopeButton)
    }

    // MARK: Label, hint, value

    @Test func theLabelNamesWhereTheTapGoes() {
        #expect(controls(scope: .trimmed).scopeButtonLabel == "Show full video")
        #expect(controls(scope: .full).scopeButtonLabel == "Show analyzed part")
    }

    @Test func theHintDescribesTheTapAndDiffersPerScope() {
        #expect(controls(scope: .trimmed).scopeButtonHint == "Plays the whole recording")
        let back = controls(scope: .full).scopeButtonHint
        #expect(!back.isEmpty && back != controls(scope: .trimmed).scopeButtonHint, "got '\(back)'")
        #expect(CopySource.containsLiteral(back))
    }

    @Test func theValueNamesTheCurrentScope() {
        let trimmed = controls(scope: .trimmed), full = controls(scope: .full)
        #expect(!trimmed.scopeButtonValue.isEmpty && !full.scopeButtonValue.isEmpty)
        #expect(trimmed.scopeButtonValue != full.scopeButtonValue)
        for c in [trimmed, full] {
            #expect(CopySource.containsLiteral(c.scopeButtonValue))
            #expect(c.scopeButtonValue != c.scopeButtonLabel, "the value is the state, not the action")
        }
    }

    @Test func theAnnouncementNamesTheNewScopeAndComesFromCopy() {
        let toFull = PlaybackControls.scopeAnnouncement(switchingTo: .full)
        let toTrimmed = PlaybackControls.scopeAnnouncement(switchingTo: .trimmed)
        #expect(!toFull.isEmpty && !toTrimmed.isEmpty && toFull != toTrimmed)
        #expect(CopySource.containsLiteral(toFull) && CopySource.containsLiteral(toTrimmed))
    }

    @Test func noScopeTextCarriesVerdictWording() {
        let texts = [Copy.showFullVideo, Copy.showFullVideoHint, Copy.showAnalysedPart, Copy.showAnalysedPartHint,
                     Copy.scopeValueTrimmed, Copy.scopeValueFull, Copy.scopeAnnouncementTrimmed, Copy.scopeAnnouncementFull,
                     Copy.notAnalysedChip]
        for text in texts {
            for v in AccessibilityContractTests.verdictTexts { #expect(!text.contains(v), "'\(text)'") }
        }
    }

    // MARK: Size and layout

    @Test func theHitTargetIsAtLeast44Points() throws {
        #expect(PlaybackControls.minimumTargetSize >= 44, "got \(PlaybackControls.minimumTargetSize)")
        let text = try String(contentsOf: CopyLintTests.sources.appendingPathComponent("Views/PlaybackControls.swift"), encoding: .utf8)
        #expect(text.contains("minHeight: Self.minimumTargetSize") || text.contains("minHeight: PlaybackControls.minimumTargetSize"),
                "the scope button must use .frame(minHeight: Self.minimumTargetSize)")
    }

    @Test func theLayoutStacksVerticallyAtAccessibilitySizes() {
        for size in DynamicTypeSize.allCases {
            #expect(PlaybackControls.usesVerticalLayout(size) == size.isAccessibilitySize, "\(size)")
        }
        #expect(PlaybackControls.usesVerticalLayout(.accessibility5))
        #expect(!PlaybackControls.usesVerticalLayout(.large))
    }

    // MARK: Wiring through the section

    @Test func theSectionBuildsTheControlsFromTheModel() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)
        let c = PlaybackSection.controls(for: model)
        #expect(c.showsScopeButton && c.isScopeButtonEnabled)
        #expect(c.scope == .trimmed)
        #expect(c.scopeButtonLabel == "Show full video")
        #expect(c.duration == model.duration)

        model.setScope(.full)
        let full = PlaybackSection.controls(for: model)
        #expect(full.scope == .full)
        #expect(full.showsScopeButton, "the way back stays available")
        #expect(full.scopeButtonLabel == "Show analyzed part")
        #expect(full.scopeButtonValue != c.scopeButtonValue)
    }

    @Test func theButtonIsVisibleButDisabledWhileLoading() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, probe) = scene.makeModel()
        probe.gate(call: 0)
        model.load(session: scene.session)
        let c = PlaybackSection.controls(for: model)
        #expect(c.showsScopeButton)
        #expect(!c.isScopeButtonEnabled)
        probe.open(call: 0)
        await model.waitForPendingBuild()
    }

    @Test func anUntrimmedModelHasNoScopeButton() async throws {
        let (model, file) = try await PlaybackRig.ready(.normal)
        defer { removeVideoFile(file) }
        let c = PlaybackSection.controls(for: model)
        #expect(!c.showsScopeButton)
        #expect(c.visibleControls == [.playPause, .scrubber, .previousFrame, .nextFrame, .overlayToggle])
    }

    @Test func historyNeverOffersTheButton() async throws {
        let scene = try makeTrimScene()
        defer { removeVideoFile(scene.url) }
        let (model, _, _) = scene.makeModel()
        try await scene.loadReady(model)  // trimmed clip, so canShowFullVideo is true
        try #require(model.canShowFullVideo, "setup")
        #expect(PlaybackSection.controls(for: model, allowsScopeSwitch: true).showsScopeButton)
        #expect(!PlaybackSection.controls(for: model, allowsScopeSwitch: false).showsScopeButton)
        let results = ResultsView(presentation: ResultsFormatter.present(scene.session), playback: model, onChooseAnother: {})
        #expect(results.showsScopeButton)
        let history = ResultsView(presentation: ResultsFormatter.present(scene.session), playback: model, onChooseAnother: {},
                                  allowsScopeSwitch: false)
        #expect(!history.showsScopeButton)
        #expect(!ResultsView(presentation: ResultsFormatter.present(scene.session), onChooseAnother: {}).showsScopeButton, "no player")
    }
}

@MainActor
@Suite("Trimmed playback views: copy")
struct TrimmedCopyTests {
    @Test func theSpecifiedStrings() {
        #expect(Copy.showFullVideo == "Show full video")
        #expect(Copy.showFullVideoHint == "Plays the whole recording")
        #expect(Copy.showAnalysedPart == "Show analyzed part")
        #expect(Copy.notAnalysedChip == "Not analyzed")
        #expect(Copy.historyVideoTrimmedNote == "Only the analyzed part of this video was saved.")
    }

    @Test func everyNewStringIsNonEmptyAndDistinct() {
        let all = [Copy.showFullVideo, Copy.showFullVideoHint, Copy.showAnalysedPart, Copy.showAnalysedPartHint,
                   Copy.scopeValueTrimmed, Copy.scopeValueFull, Copy.scopeAnnouncementTrimmed, Copy.scopeAnnouncementFull,
                   Copy.notAnalysedChip, Copy.historyVideoTrimmedNote]
        #expect(all.allSatisfy { !$0.isEmpty }, "\(all)")
        #expect(Set(all).count == all.count, "no two new strings are the same")
        for s in all { #expect(CopySource.containsLiteral(s), "'\(s)' must be a whole literal in Copy.swift") }
    }

    @Test func theFormatterCarriesTheChipText() {
        #expect(PlaybackScenarios.presentation().notAnalysedText == Copy.notAnalysedChip)
        #expect(PlaybackScenarios.presentation(frontView: true).notAnalysedText == Copy.notAnalysedChip)
        #expect(PlaybackScenarios.presentation().noMeasurementText == Copy.noMeasurementChip, "unchanged")
    }

    @Test func theViewsStillHaveNoProseOutsideCopy() throws {
        // The scope button, the chip and the note are all new view code: the existing scan must cover them.
        var found: [String] = []
        for file in CopyLintStrengthTests.viewFiles {
            for literal in CopyLintStrengthTests.offences(in: try String(contentsOf: file, encoding: .utf8)) {
                found.append("\(file.lastPathComponent): \(literal)")
            }
        }
        #expect(found.isEmpty, "\(found)")
        let names = Set(CopyLintTests.filesToScan().map(\.lastPathComponent))
        for name in ["PlaybackControls.swift", "PlaybackSection.swift", "OverlayCanvas.swift", "HistoryDetailView.swift", "ResultsView.swift"] {
            #expect(names.contains(name), "\(name) is linted")
        }
    }
}
