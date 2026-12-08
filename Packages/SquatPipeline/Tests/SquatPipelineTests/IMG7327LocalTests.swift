import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T4 (trim to squats): the real clip that motivated trimming. LOCAL ONLY: runs when `$SQUAT_IMG7327` names
/// an existing file, or `~/Downloads/IMG_7327.MOV` exists; skipped otherwise (never in CI, never committed).
///
/// Track 0 (manual choice, as `squat-cli --track 0`) squats once at about 1:29 in a ~2:20 clip where the
/// person is absent or idle most of the time. Asserted: exactly one rep, no insufficientData, bottom in
/// 88.5-90.5 s, exactly one analysis window and it contains the bottom. NOT asserted: the verdict (the user
/// is unsure of the truth) and the duration (long because of a hip-detection gap during the descent).
private let img7327: URL? = {
    let fm = FileManager.default
    if let env = ProcessInfo.processInfo.environment["SQUAT_IMG7327"], !env.isEmpty {
        return fm.fileExists(atPath: env) ? URL(fileURLWithPath: env) : nil
    }
    let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/IMG_7327.MOV")
    return fm.fileExists(atPath: home.path) ? home : nil
}()

@Suite("IMG_7327 (local only)", .avExclusive, .timeLimit(.minutes(20)))
struct IMG7327LocalTests {
    @Test(.enabled(if: img7327 != nil, "IMG_7327.MOV not found (set SQUAT_IMG7327 or put it in ~/Downloads)"))
    func trackZeroHasOneRepInOneWindow() async throws {
        let url = try #require(img7327)
        let set = try await PosePipeline.detectCandidates(videoAt: url)
        let selection = SubjectSelection.select(from: set)
        let debug = PosePipeline.debugReport(
            from: set, selection: selection, choice: .track(0), analyzer: SquatAnalyzer())
        let analysis = debug.report.analysis

        #expect(!analysis.warnings.contains(.insufficientData), "warnings: \(analysis.warnings)")
        try #require(analysis.reps.count == 1, "reps: \(analysis.reps.map(\.bottomTime))")
        let bottom = analysis.reps[0].bottomTime
        #expect((88.5...90.5).contains(bottom), "bottom \(bottom)")
        let windows = debug.trace.analysisWindows
        #expect(windows.count == 1, "windows: \(windows)")
        #expect(windows.first?.contains(bottom) == true, "window \(windows) must contain the bottom \(bottom)")

        // Same analysis on the non-debug path.
        let plain = PosePipeline.report(from: set, selection: selection, choice: .track(0), analyzer: SquatAnalyzer())
        #expect(plain.analysis == analysis)
    }
}
