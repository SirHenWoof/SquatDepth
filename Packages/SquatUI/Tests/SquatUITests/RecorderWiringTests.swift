import Foundation
import SquatCore
import SquatPipeline
import SwiftUI
import Testing
@testable import SquatUI

// Milestone 5, task C13: wiring the recorder into the app.
//
// CONTRACT
//  * `RecorderPresenter(factory:onRecorded:)` owns the cover (see Model/RecorderPresenter.swift):
//    - nil factory -> `isAvailable == false`, `open()` does nothing.
//    - `open()` builds ONE setup (no second build while presented); does not prepare the model.
//    - `dismiss()` / `isPresented = false` -> `model.close()` (a take in progress is cancelled and discarded) and
//      the setup is dropped. A later `open()` builds a fresh model.
//    - A handed-over clip: the cover is dismissed FIRST, then `onRecorded(url)` once; the clip is never discarded
//      by the recorder.
//    - `isBusy == setup?.model.isBusy ?? false`. `scenePhaseChanged` forwards to the open model.
//  * RootView: `init(..., makeRecorder:)`; `recorder` is built from it and its `onRecorded` runs
//    `handlePick(url, isStaged: true)`. `handlePick` imports; a staged copy is discarded by `phaseDidChange` once the
//    phase leaves `.importing` (exactly once), never for a non-staged pick.
//    `busy(phase:isLoadingPhoto:recorderBusy:)` ORs the three. `recordingStorageDirectory` is an existing directory
//    (FileManager.temporaryDirectory), never the imports folder. Production (iOS) builds RecordingModel with
//    LiveCamera, SystemCameraAuthorizer, the importer, VolumeStorageChecker(url: recordingStorageDirectory),
//    BackgroundTaskLedger.uiKit(), SystemRecordingClock(); scenePhase changes go to `recorder.scenePhaseChanged`.
//  * ImportView(store:onPick:onLoadingChange:recorder:): `showsRecordButton == recorder?.isAvailable == true`,
//    `recordSetLabel == Copy.recordSet`, `recordSetHint == Copy.recordSetHint`, `openRecorder()` -> `recorder.open()`;
//    the cover is a fullScreenCover showing RecorderView.
//  * project.yml: portrait-only iPhone (D2) and UIRequiresFullScreen; the generated project carries both.
// FAILING FIRST: the presenter, RootView/ImportView seams and the project keys are stubs/missing.

@MainActor
@Suite("Recorder presenter (C13)", .timeLimit(.minutes(1)))
struct RecorderPresenterTests {
    final class Log {
        var urls: [URL] = []
        var presentedWhenRecorded: [Bool] = []
    }

    func rig(status: CameraAuthorizationStatus = .authorized) -> (RecorderPresenter, FakeRecorderFactory, Log) {
        let factory = FakeRecorderFactory(store: FakeImporter(), status: status)
        let log = Log()
        // The presenter owns this closure, so it must not capture the presenter strongly (retain cycle).
        final class WeakBox { weak var presenter: RecorderPresenter? }
        let box = WeakBox()
        let presenter = RecorderPresenter(factory: factory.factory, onRecorded: { [box] url in
            log.urls.append(url)
            log.presentedWhenRecorded.append(box.presenter?.isPresented ?? true)
        })
        box.presenter = presenter
        return (presenter, factory, log)
    }

    @Test func noFactoryMeansNoRecorder() {
        let presenter = RecorderPresenter(factory: nil, onRecorded: { _ in })
        #expect(!presenter.isAvailable)
        presenter.open()
        #expect(!presenter.isPresented)
        #expect(presenter.setup == nil)
        #expect(!presenter.isBusy)
    }

    @Test func openBuildsOneRecorderAndPresentsIt() {
        let (presenter, factory, _) = rig()
        #expect(presenter.isAvailable)
        #expect(!presenter.isPresented)
        presenter.open()
        #expect(presenter.isPresented)
        #expect(factory.makeCount == 1)
        #expect(presenter.setup?.model === factory.last?.model)
        #expect(factory.last?.model.phase == .checkingPermission, "the view prepares the model, not open()")
        presenter.open()
        #expect(factory.makeCount == 1, "no second recorder while one is open")
    }

    @Test func dismissClosesTheModel() async throws {
        let (presenter, factory, _) = rig()
        presenter.open()
        let built = try #require(factory.last)
        try await built.previewing()
        presenter.dismiss()
        #expect(built.model.phase == .closed, "close() runs on dismiss")
        #expect(built.camera.count(.stopPreview) == 1)
        #expect(!presenter.isPresented)
        #expect(presenter.setup == nil)
    }

    @Test func theCoverBindingDismisses() async throws {
        let (presenter, factory, _) = rig()
        presenter.open()
        let built = try #require(factory.last)
        try await built.previewing()
        presenter.isPresented = false
        #expect(built.model.phase == .closed)
        #expect(presenter.setup == nil)
    }

    @Test func dismissWhileRecordingCancelsAndDiscardsTheTake() async throws {
        let (presenter, factory, log) = rig()
        presenter.open()
        let built = try #require(factory.last)
        let url = try await built.recording()
        presenter.dismiss()
        #expect(built.camera.cancelledURLs.contains(url))
        #expect(factory.store.discarded.contains(url))
        #expect(log.urls.isEmpty)
    }

    @Test func reopeningBuildsAFreshRecorder() async throws {
        let (presenter, factory, _) = rig()
        presenter.open()
        let first = try #require(factory.last)
        presenter.dismiss()
        presenter.open()
        #expect(factory.makeCount == 2)
        #expect(presenter.setup?.model !== first.model)
        #expect(presenter.setup?.model.phase == .checkingPermission)
    }

    @Test func isBusyFollowsTheOpenModel() async throws {
        let (presenter, factory, _) = rig()
        #expect(!presenter.isBusy, "closed")
        presenter.open()
        #expect(!presenter.isBusy, "checking permission")
        let built = try #require(factory.last)
        try await built.previewing()
        #expect(presenter.isBusy, "previewing keeps the screen awake")
        _ = try await built.recording()
        #expect(presenter.isBusy, "recording")
        presenter.dismiss()
        #expect(!presenter.isBusy, "closed again")
    }

    @Test func scenePhaseIsForwardedToTheOpenModel() async throws {
        let (presenter, factory, _) = rig()
        presenter.scenePhaseChanged(.background)  // nothing open: ignored
        presenter.scenePhaseChanged(.active)
        presenter.open()
        let built = try #require(factory.last)
        let url = try await built.recording()
        presenter.scenePhaseChanged(.background)
        #expect(built.model.phase == .finishing(interrupted: true, destination: url))
        #expect(built.camera.stopRecordingCount == 1)
        #expect(built.background.outstanding.count == 1, "finishing inside a background task")
    }

    @Test func aRecordedClipClosesTheCoverThenIsHandedOverOnce() async throws {
        let (presenter, factory, log) = rig()
        presenter.open()
        let built = try #require(factory.last)
        let url = try await built.finishedClip()
        #expect(log.urls == [url])
        #expect(log.presentedWhenRecorded == [false], "the cover is dismissed before the hand-over")
        #expect(!presenter.isPresented)
        #expect(built.model.phase == .closed)
        #expect(!factory.store.discarded.contains(url), "the recorder never discards a clip it handed over")
    }

    @Test func analyzingAnInterruptedClipHandsItOver() async throws {
        let (presenter, factory, log) = rig()
        presenter.open()
        let built = try #require(factory.last)
        let url = try await built.recording()
        built.model.handle(.interruptionBegan)
        built.model.handle(.writerFinished(url, duration: 30))
        RecorderView(model: built.model).analyzeRecorded()
        #expect(log.urls == [url])
        #expect(!presenter.isPresented)
    }
}

// MARK: - RootView

@MainActor
@Suite("RootView recorder wiring (C13)", .timeLimit(.minutes(1)))
struct RootViewRecorderTests {
    struct Rig {
        let model: AnalysisViewModel
        let importer: FakeImporter
        let analyzer: FakeAnalyzer
        let factory: FakeRecorderFactory
        let root: RootView
    }

    func rig() -> Rig {
        let importer = FakeImporter()
        let analyzer = FakeAnalyzer()
        let model = AnalysisViewModel(analyzer: analyzer, importer: importer,
                                      playback: PlaybackModel(player: FakePlayer(), buildTimeline: { _ in .mismatch }))
        let factory = FakeRecorderFactory(store: importer)
        let root = RootView(viewModel: model, store: importer, frameImages: FakeFrameImageProvider(),
                            makeRecorder: factory.factory)
        return Rig(model: model, importer: importer, analyzer: analyzer, factory: factory, root: root)
    }

    @Test func theRecorderIsAvailableOnlyWithAFactory() {
        #expect(rig().root.recorder.isAvailable)
        let importer = FakeImporter()
        let plain = RootView(viewModel: AnalysisViewModel(analyzer: FakeAnalyzer(), importer: importer), store: importer)
        #expect(!plain.recorder.isAvailable)
    }

    @Test func aRecordedClipIsImportedAsAStagedCopyAndDeletedAfterImport() async throws {
        let r = rig()
        r.root.recorder.open()
        let built = try #require(r.factory.last)
        let url = try await built.finishedClip()
        await r.importer.waitForImportStart()  // importVideo starts its import in a Task
        #expect(r.importer.sources == [url], "the recording reaches the view model's import")
        #expect(r.model.phase != .idle)
        #expect(!r.root.recorder.isPresented)
        r.root.phaseDidChange(.importing)
        #expect(!r.importer.discarded.contains(url), "not deleted while it is still being copied")
        await r.analyzer.waitForCalls(1)
        try #require(r.model.phase != .importing, "setup: the copy finished")
        r.root.phaseDidChange(r.model.phase)
        #expect(r.importer.discarded.filter { $0 == url }.count == 1, "deleted once after import")
        r.root.phaseDidChange(r.model.phase)
        #expect(r.importer.discarded.filter { $0 == url }.count == 1, "only once")
        #expect(!r.importer.discarded.contains(r.importer.copyURL(1)), "the working copy stays")
        r.model.cancel()
        await r.model.waitForInFlightWork()
    }

    @Test func handlePickKeepsThePhotosStagedPath() async throws {
        let r = rig()
        let staged = URL(fileURLWithPath: "/fake/imports/staged/photo.mov")
        r.root.handlePick(staged, isStaged: true)
        await r.importer.waitForImportStart()  // importVideo starts its import in a Task
        #expect(r.importer.sources == [staged])
        r.root.phaseDidChange(.importing)
        #expect(r.importer.discarded.isEmpty)
        await r.analyzer.waitForCalls(1)
        r.root.phaseDidChange(r.model.phase)
        #expect(r.importer.discarded == [staged])
        r.model.cancel()
        await r.model.waitForInFlightWork()
    }

    @Test func aFilesPickIsNeverDiscarded() async throws {
        let r = rig()
        let picked = URL(fileURLWithPath: "/Users/someone/Movies/set.mov")
        r.root.handlePick(picked, isStaged: false)
        await r.importer.waitForImportStart()  // importVideo starts its import in a Task
        #expect(r.importer.sources == [picked])
        await r.analyzer.waitForCalls(1)
        r.root.phaseDidChange(r.model.phase)
        #expect(!r.importer.discarded.contains(picked))
        r.model.cancel()
        await r.model.waitForInFlightWork()
    }

    @Test func busyIncludesTheOpenRecorder() {
        #expect(!RootView.busy(phase: .idle, isLoadingPhoto: false, recorderBusy: false))
        #expect(RootView.busy(phase: .idle, isLoadingPhoto: false, recorderBusy: true), "the recorder keeps it awake")
        #expect(RootView.busy(phase: .idle, isLoadingPhoto: true, recorderBusy: false))
        #expect(RootView.busy(phase: .importing, isLoadingPhoto: false, recorderBusy: false))
        #expect(RootView.busy(phase: .processing(progress: 0.5), isLoadingPhoto: false, recorderBusy: false))
        #expect(!RootView.busy(phase: .cancelled, isLoadingPhoto: false, recorderBusy: false))
    }

    @Test func theBusyBindingSourceIsTrueWhileTheRecorderIsOpenAndBusy() async throws {
        let r = rig()
        r.root.recorder.open()
        let built = try #require(r.factory.last)
        try await built.previewing()
        #expect(r.root.recorder.isBusy)
        #expect(RootView.busy(phase: r.model.phase, isLoadingPhoto: false, recorderBusy: r.root.recorder.isBusy))
        r.root.recorder.dismiss()
        #expect(!RootView.busy(phase: r.model.phase, isLoadingPhoto: false, recorderBusy: r.root.recorder.isBusy))
    }

    @Test func storageIsMeasuredOnAnExistingDirectory() {
        let dir = RootView.recordingStorageDirectory
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory) && isDirectory.boolValue,
                "VolumeStorageChecker needs a directory that exists before the first import")
        #expect(dir.standardizedFileURL.path == FileManager.default.temporaryDirectory.standardizedFileURL.path)
        #expect(!dir.path.contains("SquatDepthImports"), "not the not-yet-created imports folder")
        #expect(VolumeStorageChecker(url: dir).freeBytes() > 0, "an unreadable volume would report 0 and block recording")
    }

    // MARK: Source checks (runtime wiring of .onChange/.fullScreenCover is device-only)

    static func view(_ name: String) throws -> String {
        try String(contentsOf: CopyLintTests.sources.appendingPathComponent("Views/\(name)"), encoding: .utf8)
    }

    @Test func rootViewSourceWiresTheLiveRecorder() throws {
        let text = try Self.view("RootView.swift")
        for needle in ["LiveCamera(", "SystemCameraAuthorizer()", "VolumeStorageChecker(url: Self.recordingStorageDirectory",
                       "BackgroundTaskLedger.uiKit()", "SystemRecordingClock()", "previewSource", "scenePhase",
                       "recorder.scenePhaseChanged", "recorder.isBusy", "phaseDidChange(", "handlePick("] {
            #expect(text.contains(needle), "RootView.swift should contain \(needle)")
        }
        #expect(text.contains("#if os(iOS)"), "the live camera is iOS-only")
    }

    @Test func theCoverIsAFullScreenCoverShowingRecorderView() throws {
        let text = try Self.view("ImportView.swift") + Self.view("RootView.swift")
        #expect(text.contains("fullScreenCover"))
        #expect(text.contains("RecorderView("))
        #expect(text.contains("recorder.dismiss") || text.contains("dismiss()"), "closing the cover closes the model")
    }
}

// MARK: - ImportView

@MainActor
@Suite("ImportView record button (C13)")
struct ImportViewRecordTests {
    @Test func recordButtonShowsWithAnAvailableRecorder() {
        let factory = FakeRecorderFactory(store: FakeImporter())
        let presenter = RecorderPresenter(factory: factory.factory, onRecorded: { _ in })
        let v = ImportView(store: FakeImporter(), onPick: { _, _ in }, recorder: presenter)
        #expect(v.showsRecordButton)
        #expect(v.recordSetLabel == Copy.recordSet)
        #expect(v.recordSetHint == Copy.recordSetHint)
        v.openRecorder()
        #expect(presenter.isPresented)
        #expect(factory.makeCount == 1)
    }

    @Test func noRecordButtonWithoutARecorder() {
        #expect(!ImportView(store: FakeImporter(), onPick: { _, _ in }).showsRecordButton)
        let unavailable = RecorderPresenter(factory: nil, onRecorded: { _ in })
        #expect(!ImportView(store: FakeImporter(), onPick: { _, _ in }, recorder: unavailable).showsRecordButton)
    }
}

extension ViewSmokeTests {
    @Test func importViewRendersWithTheRecordButton() {
        let presenter = RecorderPresenter(factory: FakeRecorderFactory(store: FakeImporter()).factory, onRecorded: { _ in })
        smoke(ImportView(store: FakeImporter(), onPick: { _, _ in }, recorder: presenter), "record available")
        presenter.open()
        smoke(ImportView(store: FakeImporter(), onPick: { _, _ in }, recorder: presenter), "recorder open")
        presenter.dismiss()
    }

    @Test func rootViewRendersWithARecorderFactory() {
        let importer = FakeImporter()
        let model = AnalysisViewModel(analyzer: FakeAnalyzer(), importer: importer)
        let root = RootView(viewModel: model, store: importer, makeRecorder: FakeRecorderFactory(store: importer).factory)
        smoke(root, "idle with recorder")
        root.recorder.open()
        smoke(root, "recorder open")
        root.recorder.dismiss()
    }
}

// MARK: - project.yml (D2)

@Suite("Project configuration (C13)")
struct ProjectConfigurationTests {
    static let root = CopyLintTests.sources  // .../Packages/SquatUI/Sources/SquatUI
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func projectYmlIsPortraitOnlyAndFullScreen() throws {
        let yml = try Self.read("project.yml")
        #expect(yml.contains("name: SquatDepth"), "setup: found the project's project.yml")
        #expect(yml.contains("INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone: UIInterfaceOrientationPortrait"))
        #expect(yml.contains("INFOPLIST_KEY_UIRequiresFullScreen: YES"))
        // D2 is app-wide: iPad must be portrait-only too (the target builds for iPhone and iPad).
        #expect(yml.contains("INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad: UIInterfaceOrientationPortrait"))
    }

    /// The engineer regenerates with XcodeGen; the generated project must carry both keys.
    @Test func generatedProjectCarriesTheKeys() throws {
        let pbx = try Self.read("SquatDepth.xcodeproj/project.pbxproj")
        let lines = pbx.components(separatedBy: "\n")
        #expect(lines.contains { $0.contains("INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone")
            && $0.contains("UIInterfaceOrientationPortrait") && !$0.contains("Landscape") })
        #expect(lines.contains { $0.contains("INFOPLIST_KEY_UIRequiresFullScreen") && $0.contains("YES") })
        #expect(lines.contains { $0.contains("INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad")
            && $0.contains("UIInterfaceOrientationPortrait") && !$0.contains("Landscape") })
    }
}
