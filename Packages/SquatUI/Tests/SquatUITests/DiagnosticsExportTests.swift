import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// T4.2: Share diagnostics (D9).
//
// CONTRACT
//  * `DiagnosticsExport.export(session)` writes `<workspace>/<uuid>/Diagnostics.squatdiag` (T4.1 container); it decodes
//    to the session's candidates, choice, configuration, selection summary, app version and `PipelineVersion.current`.
//  * The bytes hold no video, no file path (video, workspace, home), no user name and none of the video's file name.
//  * It lives in the import workspace, so `VideoImporter.sweepStaleImports()` removes it.
//  * `remove(_:)` deletes it; `AnalysisViewModel.prepareDiagnostics()` exports the results on screen (nil elsewhere);
//    `finishSharing()` and `reset()` delete the file.
//  * `Copy` states: keypoints only, no video, no paths. `ResultsView` shows "Share diagnostics" only when given an action.

private let privateName = "janes-squat-day"
private let privateVideo = URL(fileURLWithPath: "/Users/janedoe/Movies/\(privateName).mov")

private func sampleSession(url: URL = privateVideo) -> AnalysisSession {
    var config = SquatAnalyzer.Configuration()
    config.minDepthHoldFrames = 5
    config.depthBand = 0.031
    return SyntheticScene.session(PersonScenes.chosenCandidates, choice: .track(1), configuration: config)
        .withVideo(url)
}

private extension AnalysisSession {
    func withVideo(_ url: URL) -> AnalysisSession { var s = self; s.videoURL = url; return s }
}

private func contains(_ data: Data, _ needle: String) -> Bool {
    data.range(of: Data(needle.utf8)) != nil
}

@Suite("DiagnosticsExport", .timeLimit(.minutes(1)))
struct DiagnosticsExportTests {
    func workspace() throws -> URL {
        let url = try Fixtures.tempDirectory().appendingPathComponent(VideoImporter.workspaceFolderName)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func exporter(_ ws: URL, version: String = "1.2 (34)") -> DiagnosticsExport {
        DiagnosticsExport(workspaceDirectory: ws, appVersion: version)
    }

    // MARK: file

    @Test func writesASquatdiagInAFreshWorkspaceDirectory() throws {
        let ws = try workspace()
        let url = try exporter(ws).export(sampleSession())
        #expect(url.lastPathComponent == "Diagnostics.squatdiag")
        #expect(url.pathExtension == DiagnosticsFile.fileExtension)
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == ws.standardizedFileURL)
        #expect(UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let again = try exporter(ws).export(sampleSession())
        #expect(again.deletingLastPathComponent() != url.deletingLastPathComponent())
    }

    @Test func theFileDecodesToTheSessionsKeypointsChoiceAndConfiguration() throws {
        let s = sampleSession()
        let url = try exporter(try workspace(), version: "1.2 (34)").export(s)
        let file = try DiagnosticsFileCodec.decode(Data(contentsOf: url))
        #expect(file.candidates == s.candidates)
        #expect(file.choice == .track(1))
        #expect(file.analyzerConfiguration == s.analyzerConfiguration)
        #expect(file.analyzerConfiguration.minDepthHoldFrames == 5)
        #expect(file.appVersion == "1.2 (34)")
        #expect(file.pipelineVersion == PipelineVersion.current)
        #expect(file.selection == DiagnosticsSelectionSummary(s.selection))
    }

    @Test func theExportedFileReplaysToTheSameReport() throws {
        let s = sampleSession()
        let file = try DiagnosticsFileCodec.decode(Data(contentsOf: try exporter(try workspace()).export(s)))
        let replay = file.debugReport()
        let expected = PosePipeline.report(
            from: s.candidates, selection: file.replaySelection(), choice: s.choice,
            analyzer: SquatAnalyzer(configuration: s.analyzerConfiguration))
        #expect(replay.report.analysis == expected.analysis)
    }

    // MARK: privacy

    @Test func theBytesCarryNoPathsUserNameVideoNameOrVideoContainer() throws {
        let ws = try workspace()
        // A real, recognisable "video" so its bytes could leak if copied.
        let clipDir = ws.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: clipDir, withIntermediateDirectories: true)
        let clip = clipDir.appendingPathComponent("\(privateName).mov")
        try Data("ftypqt  MARKER-VIDEO-BYTES-9f3a".utf8).write(to: clip)
        let url = try exporter(ws).export(sampleSession(url: clip))
        let data = try Data(contentsOf: url)
        let forbidden = [
            privateName, "janedoe", "/Users", NSHomeDirectory(), NSUserName(), clip.path, clip.deletingLastPathComponent().path,
            ws.path, FileManager.default.temporaryDirectory.path, "SquatDepthImports", ".mov", "ftyp", "moov", "mdat",
            "MARKER-VIDEO-BYTES",
        ]
        for needle in forbidden where !needle.isEmpty {
            #expect(!contains(data, needle), "export leaks \(needle)")
        }
        #expect(data.count < 200_000, "keypoints only: no video-sized payload")
    }

    @Test func exportingDoesNotTouchOrCopyTheVideo() throws {
        let ws = try workspace()
        let clipDir = ws.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: clipDir, withIntermediateDirectories: true)
        let clip = clipDir.appendingPathComponent("clip.mov")
        try Data(repeating: 7, count: 4096).write(to: clip)
        let url = try exporter(ws).export(sampleSession(url: clip))
        #expect(try Data(contentsOf: clip) == Data(repeating: 7, count: 4096))
        let produced = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(produced == ["Diagnostics.squatdiag"])
    }

    // MARK: cleanup

    @Test func theLaunchSweepRemovesTheExport() throws {
        let ws = try workspace()
        let url = try exporter(ws).export(sampleSession())
        let importer = VideoImporter(baseDirectory: ws.deletingLastPathComponent())
        importer.sweepStaleImports()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func removeDeletesTheFileAndItsDirectoryAndToleratesAMissingFile() throws {
        let e = exporter(try workspace())
        let url = try e.export(sampleSession())
        e.remove(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        e.remove(url)  // no crash
    }

    @Test func exportCreatesTheWorkspaceWhenItIsMissing() throws {
        let ws = try Fixtures.tempDirectory().appendingPathComponent("Nope", isDirectory: true)
        let url = try exporter(ws).export(sampleSession())
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: copy and view

    @Test func confirmationCopyStatesKeypointsOnlyNoVideoNoPaths() {
        let text = (Copy.diagnosticsConfirmTitle + " " + Copy.diagnosticsConfirmMessage).lowercased()
        #expect(text.contains("keypoint"))
        #expect(text.contains("no video"))
        #expect(text.contains("path"))
        for label in [Copy.diagnosticsShareButton, Copy.diagnosticsConfirmShare, Copy.diagnosticsCancel, Copy.diagnosticsFailed] {
            #expect(!label.isEmpty && !label.contains("TODO"))
        }
        #expect(Copy.diagnosticsShareButton == "Share diagnostics")
    }

    @Test func resultsViewShowsShareDiagnosticsOnlyWithAnAction() {
        let p = ResultsFormatter.present(sampleSession())
        let off = ResultsView(presentation: p, onChooseAnother: {})
        #expect(off.showsShareDiagnosticsButton == false)
        let on = ResultsView(presentation: p, onChooseAnother: {}, onShareDiagnostics: {})
        #expect(on.showsShareDiagnosticsButton == true)
        #expect(on.shareDiagnosticsLabel == "Share diagnostics")
    }

    @Test func historyDetailConfigurationHasNoShareDiagnosticsButton() {
        let p = ResultsFormatter.present(sampleSession())
        let v = ResultsView(presentation: p, onChooseAnother: {}, bottomActionTitle: Copy.historyDone)
        #expect(v.showsShareDiagnosticsButton == false)
    }
}

@MainActor
@Suite("AnalysisViewModel diagnostics", .timeLimit(.minutes(1)))
struct AnalysisViewModelDiagnosticsTests {
    let picked = URL(fileURLWithPath: "/fake/picked.mov")

    struct Rig {
        let vm: AnalysisViewModel
        let analyzer: FakeAnalyzer
        let workspace: URL
        let exporter: DiagnosticsExport
    }

    func make(withExporter: Bool = true) throws -> Rig {
        let ws = try Fixtures.tempDirectory().appendingPathComponent(VideoImporter.workspaceFolderName)
        let exporter = DiagnosticsExport(workspaceDirectory: ws, appVersion: "1.0 (1)")
        let analyzer = FakeAnalyzer()
        let playback = PlaybackModel(player: FakePlayer(recorder: OrderRecorder()), buildTimeline: BuildProbe(.mismatch).closure)
        let vm = AnalysisViewModel(
            analyzer: analyzer, importer: FakeImporter(), playback: playback, reanalyze: ReanalyzeProbe().closure,
            diagnostics: withExporter ? exporter : nil)
        return Rig(vm: vm, analyzer: analyzer, workspace: ws, exporter: exporter)
    }

    func toResults(_ rig: Rig) async throws -> AnalysisSession {
        let file = try makeVideoFile()
        let s = sampleSession(url: file)
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(1)
        rig.analyzer.complete(s)
        let ok = await waitForPhase(rig.vm, "results") { $0.resultsSession != nil }
        try #require(ok)
        return s
    }

    @Test func prepareWritesTheFileForTheResultsOnScreen() async throws {
        let rig = try make()
        let s = try await toResults(rig)
        let url = try #require(await rig.vm.prepareDiagnostics())
        #expect(rig.vm.diagnosticsFileURL == url)
        #expect(url.standardizedFileURL.path.hasPrefix(rig.workspace.standardizedFileURL.path))
        let file = try DiagnosticsFileCodec.decode(Data(contentsOf: url))
        #expect(file.candidates == s.candidates)
        #expect(file.choice == s.choice)
    }

    @Test func finishSharingDeletesTheFile() async throws {
        let rig = try make()
        _ = try await toResults(rig)
        let url = try #require(await rig.vm.prepareDiagnostics())
        rig.vm.finishSharing()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(rig.vm.diagnosticsFileURL == nil)
        rig.vm.finishSharing()  // safe twice
    }

    @Test func resetDeletesTheFile() async throws {
        let rig = try make()
        _ = try await toResults(rig)
        let url = try #require(await rig.vm.prepareDiagnostics())
        rig.vm.reset()
        await rig.vm.waitForInFlightWork()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(rig.vm.diagnosticsFileURL == nil)
    }

    @Test func aSecondPrepareReplacesTheFirstFile() async throws {
        let rig = try make()
        _ = try await toResults(rig)
        let first = try #require(await rig.vm.prepareDiagnostics())
        let second = try #require(await rig.vm.prepareDiagnostics())
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func prepareIsNilOutsideResultsAndWithoutAnExporter() async throws {
        let idle = try make()
        #expect(await idle.vm.prepareDiagnostics() == nil)
        #expect(idle.vm.diagnosticsFileURL == nil)
        let none = try make(withExporter: false)
        _ = try await toResults(none)
        #expect(await none.vm.prepareDiagnostics() == nil)
    }

    @Test func aNewImportDeletesThePreviousFile() async throws {
        let rig = try make()
        _ = try await toResults(rig)
        let url = try #require(await rig.vm.prepareDiagnostics())
        rig.vm.reset()
        rig.vm.importVideo(from: picked)
        await rig.analyzer.waitForCalls(2)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(rig.vm.diagnosticsFileURL == nil)
    }
}
