import AVFoundation
import CoreMedia
import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Compare, task E6: the hardening list (H1-H7). H8 is "the existing tests still pass". Uses `ScreenRig` from
// CompareScreenTests.

// MARK: H1 races

/// Where the two sides are when the user does something.
enum RaceStage: String, CaseIterable, Sendable {
    case importing, analyzingAndWaiting, firstReady, choosingPerson, rechoosing, bothReady, playing, failed, cancelled
}

enum RaceAction: String, CaseIterable, Sendable {
    case replaceA, replaceB, replaceTwice, swap, swapTwice, closeTwice, cancelBoth, pickAgain
}

@MainActor
private func reach(_ stage: RaceStage, _ rig: ScreenRig) async throws {
    switch stage {
    case .importing:
        rig.model.pick(.a, url: try rig.stagedFile(), isStaged: true)
        rig.model.pick(.b, url: try rig.stagedFile(), isStaged: true)
    case .analyzingAndWaiting:
        try await rig.startBoth(stagedA: try rig.stagedFile(), stagedB: try rig.stagedFile())
    case .firstReady:
        try await rig.startBoth()
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
    case .choosingPerson:
        try await rig.startBoth()
        rig.complete(call: 0, ScreenRig.ambiguous)
        try await rig.waitFor(.a, .choosingPerson)
    case .rechoosing:
        try await reach(.choosingPerson, rig)
        let picker = try #require(rig.view.picker(.a))
        picker.onChoose(try #require(picker.selection.pickableTracks().first))
    case .bothReady:
        try await rig.finishBoth()
        rig.appear()
    case .playing:
        try await reach(.bothReady, rig)
        rig.model.playback.play()
    case .failed:
        try await rig.startBoth()
        rig.analyzer.fail(ScreenBoom(), call: 0)
        try await rig.wait("A failed") { if case .failed = rig.model.slotState(.a) { true } else { false } }
    case .cancelled:
        try await rig.startBoth()
        rig.vm(.b).cancel()
        rig.vm(.a).cancel()
    }
}

@MainActor
private func perform(_ action: RaceAction, _ rig: ScreenRig) throws {
    let view = rig.view
    switch action {
    case .replaceA: view.replace(.a)
    case .replaceB: view.replace(.b)
    case .replaceTwice: view.replace(.a); view.replace(.a)
    case .swap: view.swap()
    case .swapTwice: view.swap(); view.swap()
    case .closeTwice: rig.model.close(); rig.model.close()
    case .cancelBoth: for side in CompareSide.allCases { rig.vm(side).cancel(); rig.vm(side).cancel() }
    case .pickAgain:
        rig.model.pick(.a, url: try rig.userFile("again.mov"), isStaged: false)
        rig.model.pick(.a, url: try rig.userFile("again2.mov"), isStaged: false)
    }
}

@MainActor
@Suite("Compare hardening H1 races", .timeLimit(.minutes(1)))
struct CompareRaceTests {
    @Test(arguments: RaceStage.allCases, RaceAction.allCases)
    func anyActionAtAnyStageThenCloseLeavesNothingBehind(stage: RaceStage, action: RaceAction) async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await reach(stage, rig)
        try perform(action, rig)
        for side in CompareSide.allCases { rig.view.phaseDidChange(side) }
        rig.model.close()
        await rig.drain()
        for side in CompareSide.allCases {
            #expect(rig.model.slotState(side) == .empty, "\(side) after \(stage) + \(action)")
        }
        #expect(!rig.model.isBusy)
        #expect(!rig.model.playback.isActive)
        #expect(!rig.model.playback.isPlaying)
        #expect(rig.workspaceFiles == [], "\(stage) + \(action)")
    }

    /// The analyzer ignores cancellation and delivers after the user has moved on.
    @Test(arguments: [RaceAction.replaceA, .closeTwice, .cancelBoth])
    func aLateResultIsDropped(action: RaceAction) async throws {
        let rig = try ScreenRig(honorsCancellation: false)
        defer { rig.clean() }
        rig.model.pick(.a, url: try rig.userFile("a.mov"), isStaged: false)
        try await rig.waitForCalls(1)
        let url = rig.analyzer.urls[0]
        try perform(action, rig)
        let state = rig.model.slotState(.a)
        rig.analyzer.complete(Fixtures.session(url: url), call: 0)
        await rig.drain()
        #expect(rig.model.slotState(.a) == state)
        #expect(rig.history.saves.isEmpty)
        rig.model.close()
        await rig.drain()
        #expect(rig.workspaceFiles == [])
    }

    /// A Photos export or the Files sheet can deliver after the cover was closed.
    @Test func aPickArrivingAfterCloseIsDiscardedNotAnalyzed() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        let slot = try #require(rig.view.slotView(.a))
        rig.model.close()
        let staged = try rig.stagedFile()
        slot.onPick(staged, true)
        #expect(rig.model.slotState(.a) == .empty)
        #expect(!rig.model.isBusy)
        for side in CompareSide.allCases { rig.vm(side).cancel() }
        await rig.drain()
        #expect(rig.analyzer.callCount == 0)
        #expect(rig.workspaceFiles == [])
    }

    @Test func theModelItselfRefusesAPickAfterClose() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        rig.model.close()
        let staged = try rig.stagedFile()
        let mine = try rig.userFile("mine.mov")
        rig.model.pick(.a, url: staged, isStaged: true)
        rig.model.pick(.b, url: mine, isStaged: false)
        #expect(!rig.model.isBusy)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(FileManager.default.fileExists(atPath: mine.path))
        // Stops a run that should not have started, so a failure here cannot hang the drain.
        for side in CompareSide.allCases { rig.vm(side).cancel() }
        await rig.drain()
        #expect(rig.analyzer.callCount == 0)
    }

    @Test func doubleTapsDoNothingExtra() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth(a: ScreenRig.ambiguousChosen, b: nil)
        rig.appear()
        rig.view.changePerson(.a)
        rig.view.changePerson(.a)
        #expect(rig.model.slotState(.a) == .choosingPerson)
        let picker = try #require(rig.view.picker(.a))
        let people = picker.selection.pickableTracks()
        picker.onChoose(try #require(people.first))
        picker.onChoose(try #require(people.last))
        try await rig.waitFor(.a, .ready)
        await rig.drain()
        guard case .results(let session) = rig.vm(.a).phase else { return }
        #expect(session.choice == .track(try #require(people.last)), "the last pick wins")

        let presenter = ComparePresenter(factory: { rig.model })
        presenter.open()
        presenter.open()
        presenter.dismiss()
        presenter.dismiss()
        #expect(!presenter.isPresented)
        await rig.drain()
        #expect(rig.workspaceFiles == [])
    }
}

// MARK: H2 lifetime

@MainActor
private final class Weak {
    weak var object: AnyObject?
    let name: String
    init(_ name: String, _ object: AnyObject) {
        self.name = name
        self.object = object
    }
}

@MainActor
@Suite("Compare hardening H2 lifetime", .serialized, .timeLimit(.minutes(1)))
struct CompareLifetimeTests {
    /// Runs a comparison, builds every view from it, closes, and returns weak references to what it owned.
    private func runAndClose(_ rig: ScreenRig) async throws -> [Weak] {
        let presenter = ComparePresenter(factory: { [unowned rig] in rig.model })
        presenter.open()
        try await rig.finishBoth()
        rig.appear()
        let view = rig.view
        _ = view.pane(.a)
        _ = view.transport
        _ = view.alignmentControl
        _ = view.table(stacked: false)
        _ = try renderedSize(view.content(containerSize: CGSize(width: 390, height: 844), isAccessibilitySize: false), width: 390)
        rig.model.playback.play()
        var refs = [Weak("model", rig.model), Weak("compare playback", rig.model.playback)]
        for side in CompareSide.allCases {
            refs.append(Weak("view model \(side)", rig.vm(side)))
            refs.append(Weak("playback \(side)", rig.vm(side).playback))
            refs.append(Weak("player \(side)", rig.vm(side).playback.player))
        }
        presenter.dismiss()
        await rig.drain()
        rig.forget()
        return refs
    }

    private func expectReleased(_ refs: [Weak]) async throws {
        for _ in 0..<300 where refs.contains(where: { $0.object != nil }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        for ref in refs { #expect(ref.object == nil, "\(ref.name) is still alive after close") }
    }

    @Test func closingReleasesBothSidesWithFakePlayers() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await expectReleased(try await runAndClose(rig))
    }

    @Test func closingReleasesBothRealPlayers() async throws {
        let rig = try ScreenRig(players: { AVPlayerAdapter() })
        defer { rig.clean() }
        try await expectReleased(try await runAndClose(rig))
    }
}

// MARK: H3, H4 accessibility and layout

@MainActor
@Suite("Compare hardening H3 H4 accessibility and layout", .timeLimit(.minutes(1)))
struct CompareAccessibilityHardeningTests {
    /// Side by side is never told apart by colour: every pane, marker and cell carries the name, and verdicts
    /// differ by symbol and words.
    @Test func sidesAndVerdictsNeverDependOnColour() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        let view = rig.view
        for (side, name) in [(CompareSide.a, Copy.compareVideoA), (.b, Copy.compareVideoB)] {
            #expect(view.pane(side)?.name == name)
            #expect(view.pane(side)?.accessibilityLabel.contains(name) == true)
            let items = try #require(view.transport?.items(for: side))
            #expect(!items.isEmpty)
            #expect(items.allSatisfy { $0.accessibilityLabel.contains(name) && !$0.verdictText.isEmpty })
        }
        let items = try #require(view.transport?.items(for: .b))
        #expect(Set(items.map(\.symbol)).count == 3, "one shape per verdict")
        let table = try #require(view.table(stacked: false))
        for row in table.rows {
            #expect(row.accessibilityLabel.contains(Copy.compareVideoA))
            #expect(row.accessibilityLabel.contains(Copy.compareVideoB))
        }
    }

    /// Reduce Motion cannot be set from a test, so the rule is: the compare screen adds no animation of its own
    /// (or gates it on `accessibilityReduceMotion`).
    @Test func noUngatedAnimationInCompare() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SquatUI/Compare")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent == "CompareView.swift" })
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let animates = text.contains("withAnimation") || text.contains(".animation(") || text.contains(".transition(")
            #expect(!animates || text.contains("accessibilityReduceMotion"), "\(file.lastPathComponent)")
        }
    }

    /// Whole screens. macOS does not scale text, so here a type size only switches the layout; real text sizes are
    /// on the device checklist.
    private static let screens: [(CGSize, DynamicTypeSize)] = [
        (CGSize(width: 320, height: 568), .large),
        (CGSize(width: 320, height: 568), .xxxLarge),
        (CGSize(width: 320, height: 568), .accessibility5),
        (CGSize(width: 430, height: 932), .accessibility5),
    ]

    /// Natural widths, measured where no fixed frame can hide a part that is too wide: each column on its own (the
    /// screen holds it to `columnWidth`), then the whole content.
    private func expectFits(_ rig: ScreenRig, _ what: String) throws {
        for (screen, type) in Self.screens {
            let size = CompareView.contentSize(screen: screen)
            let layout = rig.view.layout(containerSize: size, isAccessibilitySize: type.isAccessibilitySize)
            for side in CompareSide.allCases {
                let column = try renderedSize(
                    rig.view.column(side, paneHeight: layout.paneHeight), width: layout.columnWidth, type: type)
                #expect(
                    column.width <= Int(layout.columnWidth),
                    "\(what), \(side) at \(type) is \(column.width) wide in a \(layout.columnWidth) column")
            }
            let content = rig.view.content(containerSize: size, isAccessibilitySize: type.isAccessibilitySize)
            let image = try renderedSize(content, width: size.width, type: type)
            #expect(
                image.width <= Int(size.width), "\(what) at \(type) is \(image.width) wide in \(size.width)")
            #expect(image.height > 100, "\(what) at \(type) shows nothing")
        }
    }

    /// Proves `expectFits` can fail: in a space narrower than three 44 pt buttons the content reports its overflow,
    /// not the space it was given.
    @Test func theContentsWidthReportsWhatDoesNotFit() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.appear()
        let narrow = CGSize(width: 100, height: 568)
        #expect(try renderedSize(rig.view.content(containerSize: narrow, isAccessibilitySize: false), width: 100).width > 100)
    }

    @Test func emptySlotsFitNarrowPhonesAtTheLargestText() throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try expectFits(rig, "empty")
    }

    @Test func aLongFailureBesideAReadyVideoFits() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.startBoth()
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        try await rig.settle(.a)
        rig.analyzer.fail(AnalysisFailure.notEnoughSpace, call: 1)
        try await rig.wait("B failed") { if case .failed = rig.model.slotState(.b) { true } else { false } }
        try expectFits(rig, "one ready, one failed")
    }

    @Test func aPortraitNextToALandscapeFitsWithResults() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        func shaped(_ aspect: Double) -> (URL) -> AnalysisSession {
            { url in
                Fixtures.session(
                    url: url,
                    analysis: AnalysisResult(
                        reps: [Fixtures.rep(.uncertain, angle: nil, reason: .hipMayBeHidden), Fixtures.rep(.fail, bottom: 4)],
                        warnings: [.frontViewSuspected, .lowOverallConfidence], sideUsed: .left),
                    candidates: Fixtures.candidates(aspect: aspect))
            }
        }
        try await rig.finishBoth(a: shaped(9.0 / 16.0), b: shaped(16.0 / 9.0))
        rig.appear()
        try expectFits(rig, "both ready")
    }
}

// MARK: H5 real clips (local only)

private enum CompareClips {
    static let names = ["IMG_5569.mov", "IMG_7330.mov"]

    /// `$SQUAT_FIXTURE_VIDEOS` (use it from a git worktree), else this checkout's Fixtures/videos; nil when a
    /// clip is missing.
    static let directory: URL? = {
        let environment = ProcessInfo.processInfo.environment["SQUAT_FIXTURE_VIDEOS"]
        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repo.deleteLastPathComponent() }
        let folder = environment.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? repo.appendingPathComponent("Fixtures/videos")
        let present = names.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return present ? folder : nil
    }()
}

@MainActor
@Suite(
    "Compare hardening H5 real clips", .serialized, .timeLimit(.minutes(5)),
    .enabled(if: CompareClips.directory != nil, "fixture videos not found (set SQUAT_FIXTURE_VIDEOS)"))
struct CompareRealClipTests {
    private func finished(_ vm: AnalysisViewModel) async throws -> AnalysisSession {
        await vm.waitForInFlightWork()
        guard case .results(let session) = vm.phase else {
            Issue.record("no results: \(vm.phase.brief)")
            throw ScreenBoom()
        }
        return session
    }

    private func single(_ clip: URL, _ importer: VideoImporter) async throws -> AnalysisSession {
        let vm = AnalysisViewModel(analyzer: LiveVideoAnalyzer(), importer: importer)
        vm.importVideo(from: clip)
        let session = try await finished(vm)
        vm.reset()
        return session
    }

    @Test(arguments: [(0, 1), (0, 0)])
    func eachSideEqualsASingleVideoRun(first: Int, second: Int) async throws {
        let folder = try #require(CompareClips.directory)
        let base = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let importer = VideoImporter(baseDirectory: base)
        let clips = [first, second].map { folder.appendingPathComponent(CompareClips.names[$0]) }

        let model = CompareModel(serial: SerialVideoAnalyzer(LiveVideoAnalyzer()), store: importer) { serial in
            AnalysisViewModel(analyzer: serial, importer: importer)
        }
        model.pick(.a, url: clips[0], isStaged: false)
        model.pick(.b, url: clips[1], isStaged: false)
        for (side, clip) in zip(CompareSide.allCases, clips) {
            let compared = try await finished(model.viewModel(side))
            let alone = try await single(clip, importer)
            #expect(compared.candidates == alone.candidates, "\(side) candidates")
            #expect(compared.selection == alone.selection, "\(side) selection")
            #expect(compared.choice == alone.choice)
            #expect(compared.report.analysis == alone.report.analysis, "\(side) analysis")
            #expect(compared.analyzerConfiguration == alone.analyzerConfiguration)
            #expect(FileManager.default.fileExists(atPath: clip.path), "the user's file is untouched")
        }
        model.close()
    }
}

// MARK: H6 disk and history

private final class SettableStorage: StorageChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int64 = .max
    func set(_ bytes: Int64) { lock.withLock { free = bytes } }
    func freeBytes() -> Int64 { lock.withLock { free } }
}

@MainActor
@Suite("Compare hardening H6 disk and history", .serialized, .timeLimit(.minutes(1)))
struct CompareDiskTests {
    @Test(arguments: [false, true])
    func twoComparedVideosMakeTwoWholeHistoryEntriesAndLeaveNoCopies(keepVideos: Bool) async throws {
        let root = try Fixtures.tempDirectory().appendingPathComponent("History")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = HistoryStore(root: root)
        let rig = try ScreenRig(keepVideos: keepVideos, history: HistoryStoreRecorder(store: store))
        defer { rig.clean() }
        let clips = [
            try await ColorClipWriter.solid(colors: [.red, .green]),
            try await ColorClipWriter.solid(colors: [.blue, .white, .black]),
        ]
        defer { clips.forEach { try? FileManager.default.removeItem(at: $0) } }
        rig.model.pick(.a, url: clips[0], isStaged: false)
        try await rig.waitForCalls(1)
        rig.model.pick(.b, url: clips[1], isStaged: false)
        rig.complete(call: 0)
        try await rig.waitForCalls(2)
        rig.complete(call: 1)
        try await rig.waitFor(.b, .ready)
        rig.model.close()  // at once: the history writes may still be running
        await rig.drain()

        #expect(rig.workspaceFiles == [])
        let entries = try await store.list().compactMap { if case .entry(let e) = $0 { e } else { nil } }
        #expect(entries.count == 2)
        #expect(Set(entries.map(\.id)).count == 2)
        #expect(entries.allSatisfy { $0.hasVideo == keepVideos })
        if keepVideos {
            let saved = try entries.map {
                try Data(contentsOf: root.appendingPathComponent($0.id.uuidString).appendingPathComponent("video.mov"))
            }
            #expect(Set(saved) == Set(try clips.map { try Data(contentsOf: $0) }), "each entry holds its own video")
        }
        #expect(clips.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func replacingASideLeavesOnlyTheCurrentCopies() async throws {
        let rig = try ScreenRig()
        defer { rig.clean() }
        try await rig.finishBoth()
        rig.view.replace(.b)
        rig.model.pick(.b, url: try rig.userFile("c.mov"), isStaged: false)
        try await rig.waitForCalls(3)
        rig.complete(call: 2)
        try await rig.waitFor(.b, .ready)
        await rig.drain()
        #expect(rig.workspaceFiles == ["a.mov", "c.mov"])
        rig.model.close()
        await rig.drain()
        #expect(rig.workspaceFiles == [])
    }

    @Test func lowSpaceOnTheSecondImportFailsOnlyThatSide() async throws {
        let storage = SettableStorage()
        let rig = try ScreenRig(storage: storage)
        defer { rig.clean() }
        rig.model.pick(.a, url: try rig.userFile("a.mov"), isStaged: false)
        try await rig.waitForCalls(1)
        storage.set(0)
        let staged = try rig.stagedFile()
        rig.model.pick(.b, url: staged, isStaged: true)
        try await rig.waitFor(.b, .failed(.notEnoughSpace))
        rig.model.phaseDidChange(.b)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(rig.model.slotState(.a) == .analyzing(0))
        rig.complete(call: 0)
        try await rig.waitFor(.a, .ready)
        await rig.drain()
        #expect(rig.workspaceFiles == ["a.mov"])
        #expect(rig.history.saves.count == 1)
    }
}

// MARK: H7 two real players

/// Two `AVPlayerAdapter`s on generated clips under one `ComparePlaybackModel`. A is 4 s at 30 fps with its first
/// rep at 1.0 s; B is 5 s at 10 fps with its first rep at 1.5 s. Lined up, B is always 0.5 s further into its clip.
@MainActor
private final class PlayerRig {
    let a: PlaybackModel
    let b: PlaybackModel
    let playerA = AVPlayerAdapter()
    let playerB = AVPlayerAdapter()
    let playback: ComparePlaybackModel
    private let urls: [URL]

    /// `windowsA` trims A's playback to those source ranges (a composition).
    init(windowsA: [ClosedRange<TimeInterval>] = []) async throws {
        let palette = TrimTestSupport.palette
        let urlA = try await ColorClipWriter.solid(colors: (0..<120).map { palette[$0 / 15 % 8] }, fps: 30)
        let urlB = try await ColorClipWriter.solid(colors: (0..<50).map { palette[$0 / 5 % 8] }, fps: 10)
        urls = [urlA, urlB]
        a = Self.model(playerA, bottom: windowsA.isEmpty ? 1.0 : 2.0)
        b = Self.model(playerB, bottom: 1.5)
        a.load(session: Self.session(urlA, frames: 120, fps: 30, windows: windowsA))
        b.load(session: Self.session(urlB, frames: 50, fps: 10))
        for model in [a, b] { try #require(await waitForPlayback(model, "ready") { $0.isReady }) }
        playback = ComparePlaybackModel(a: a, b: b)
        try await until("both item durations") {
            let lengthA = windowsA.isEmpty ? 4.0 : windowsA.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
            return abs((a.duration ?? 0) - lengthA) < 0.15 && abs((b.duration ?? 0) - 5) < 0.15
                && playerA.player.currentItem?.status == .readyToPlay
                && playerB.player.currentItem?.status == .readyToPlay
        }
        playback.activate()
        try await until("the start") { abs(timeB - timeA - offset) < 0.05 || timeA == 0 }
    }

    private static func model(_ player: AVPlayerAdapter, bottom: TimeInterval) -> PlaybackModel {
        let timeline = OverlayTimeline(
            frames: (0..<180).map { PlaybackScenarios.normalFrame(time: Double($0) / 30) },
            markers: [RepMarker(repNumber: 1, bottomTime: bottom, startTime: nil, endTime: nil, kind: .depthMet)],
            timeOffset: 0, viewCaveat: false)
        return PlaybackModel(player: player, buildTimeline: { _ in .ready(timeline) })
    }

    private static func session(
        _ url: URL, frames: Int, fps: Double, windows: [ClosedRange<TimeInterval>] = []
    ) -> AnalysisSession {
        let times = (0..<frames).map { Double($0) / fps }
        let candidates = CandidateSet(
            times: times, candidates: Array(repeating: [], count: frames), imageAspectRatio: 1.5,
            originalStartTime: 0)
        var session = Fixtures.session(url: url, candidates: candidates)
        session.report.diagnostics.originalStartTime = 0
        session.report.diagnostics.analysisWindows = windows
        return session
    }

    var timeA: TimeInterval { playerA.player.currentTime().seconds }
    var timeB: TimeInterval { playerB.player.currentTime().seconds }
    /// How much further into its clip B should be than A while both are moving.
    var offset: TimeInterval { playback.timeline.startTime(.a) - playback.timeline.startTime(.b) }

    func until(
        _ what: String, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation,
        _ predicate: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !predicate() {
            try #require(
                clock.now < deadline, "timed out waiting for \(what): A \(timeA), B \(timeB)",
                sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Median of B - A over a few samples, so one badly timed read cannot fail the test.
    func playingOffset() async throws -> TimeInterval {
        var samples: [TimeInterval] = []
        for _ in 0..<5 {
            samples.append(timeB - timeA)
            try await Task.sleep(for: .milliseconds(40))
        }
        return samples.sorted()[2]
    }

    func clean() {
        playback.deactivate()
        a.tearDown()
        b.tearDown()
        urls.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

@MainActor
@Suite("Compare hardening H7 two real players", .serialized, .timeLimit(.minutes(2)))
struct CompareSyncTests {
    private let frame = 1.0 / 30.0

    @Test func aSeekShowsBothSidesOnTheirFrame() async throws {
        let rig = try await PlayerRig()
        defer { rig.clean() }
        #expect(abs(rig.offset - 0.5) < 1e-6)
        rig.playback.seek(to: 2.5)
        try await rig.until("the seek") { abs(rig.timeA - 2.0) < frame && abs(rig.timeB - 2.5) < frame }
        for _ in 0..<3 { rig.playback.step(.next) }
        try await rig.until("three steps") {
            abs(rig.timeA - (2.0 + 3 * frame)) < frame && abs(rig.timeB - (2.5 + 3 * frame)) < frame
        }
    }

    @Test func playingKeepsTheOffsetAndPauseSettlesOnIt() async throws {
        let rig = try await PlayerRig()
        defer { rig.clean() }
        rig.playback.play()
        try await rig.until("both moving") { rig.timeA > 0.4 }
        let offset = try await rig.playingOffset()
        #expect(abs(offset - 0.5) < 0.15, "offset while playing: \(offset)")
        #expect(rig.playback.isPlaying)
        rig.playback.pause()
        try await rig.until("settled") {
            abs(rig.timeB - rig.timeA - 0.5) < 2 * frame && rig.playerA.player.rate == 0 && rig.playerB.player.rate == 0
        }
    }

    @Test func seekingWhilePlayingStartsBothAgainTogether() async throws {
        let rig = try await PlayerRig()
        defer { rig.clean() }
        rig.playback.play()
        try await rig.until("both moving") { rig.timeA > 0.2 }
        rig.playback.seek(to: 2.0)
        #expect(rig.playback.isPlaying)
        // The players' own "paused" reports of the restart arrive later: they are not a system pause.
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.playback.isPlaying, "a seek while playing must not stop playback")
        try await rig.until("moving again") { rig.timeA > 1.9 && rig.timeB > 2.4 }
        let offset = try await rig.playingOffset()
        #expect(abs(offset - 0.5) < 0.15, "offset after a seek: \(offset)")
    }

    /// An interruption pauses one player behind the app's back: neither side plays on alone.
    @Test func aPlayerPausedByTheSystemStopsBoth() async throws {
        let rig = try await PlayerRig()
        defer { rig.clean() }
        rig.playback.play()
        try await rig.until("both moving") { rig.timeA > 0.3 }
        rig.playerB.player.pause()
        try await rig.until("both stopped") { !rig.playback.isPlaying && rig.playerA.player.rate == 0 }
        try await rig.until("lined up again") { abs(rig.timeB - rig.timeA - 0.5) < 2 * frame }
        rig.playback.play()
        try await rig.until("moving again") { rig.playerA.player.rate == 1 && rig.playerB.player.rate == 1 }
    }

    @Test func theShorterSideHoldsItsLastFrameWhileTheOtherPlaysOn() async throws {
        let rig = try await PlayerRig()
        defer { rig.clean() }
        // A ends at shared 4.5, B at 5.
        rig.playback.seek(to: 4.0)
        rig.playback.play()
        try await rig.until("the end") { !rig.playback.isPlaying }
        #expect(abs(rig.playback.time - 5) < 0.2)
        try await rig.until("both on their last frame") {
            abs(rig.timeA - 4) < 0.15 && abs(rig.timeB - 5) < 0.15
                && rig.playerA.player.rate == 0 && rig.playerB.player.rate == 0
        }
        #expect(rig.playback.hold(.a) == .last)
    }

    @Test func aTrimmedCompositionStaysLinedUp() async throws {
        let rig = try await PlayerRig(windowsA: [1.0...3.0, 3.5...4.0])
        defer { rig.clean() }
        let markerA = try #require(rig.a.displayMarkers.first).bottomTime
        #expect(abs(markerA - 1.0) < 0.05, "A's bottom on the trimmed timeline: \(markerA)")
        #expect(abs(rig.offset - (1.5 - markerA)) < 1e-6)
        rig.playback.play()
        try await rig.until("both moving") { rig.timeA > 0.4 }
        let offset = try await rig.playingOffset()
        #expect(abs(offset - rig.offset) < 0.15, "offset on a composition: \(offset)")
        rig.playback.pause()
        rig.playback.seek(to: 2.0)
        try await rig.until("the seek") {
            abs(rig.timeB - 2.0) < frame && abs(rig.timeA - (2.0 - rig.offset)) < 2 * frame
        }
    }
}
