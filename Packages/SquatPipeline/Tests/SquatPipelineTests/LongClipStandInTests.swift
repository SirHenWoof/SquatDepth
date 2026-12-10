import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Long-clip performance work (docs/long-clip-perf-plan.md, P0): characterization of the three local stand-in
/// clips built by `tools/longclip/MakeStandIns.swift` from IMG_7327. LOCAL ONLY (the videos are gitignored):
/// each test is skipped when its clip is absent.
///
/// Clips are looked up in `$SQUAT_FIXTURE_VIDEOS/long/` (the directory that holds `long-*.mov`, or the
/// `Fixtures/videos` folder that contains `long/`), else in `Fixtures/videos/long/` of this checkout or, for a
/// git worktree named `<repo>-wt/<branch>`, of the main checkout `<repo>`.
///
/// The pins are today's behaviour (HEAD 9d40cab, full-rate, both passes, Mac), measured with `squat-cli --json
/// --track 0`. Later speedups (P1 overlap, P2 scout-and-focus) may change numbers but must keep: the same reps
/// (bottom within `bottomTolerance`), verdicts, chosen person (track 0, side) and pass. The automatic choice
/// finds no subject on these clips (several people, none dominant), which is pinned too.
struct StandInPin: Sendable {
    struct Rep: Sendable { var bottom: TimeInterval; var verdict: DepthVerdict }
    var file: String
    var frames: Int
    var pass: DetectionPass
    var side: Side
    var reps: [Rep]
}

enum StandInPins {
    static let bottomTolerance = 0.15
    /// IMG_7327's squat is at ~89.4 s (the plain pass sees it 0.1 s later: 89.48).
    static let all: [StandInPin] = [
        StandInPin(file: "long-2m22.mov", frames: 4275, pass: .mirrored, side: .right,
                   reps: [.init(bottom: 89.38, verdict: .uncertain)]),
        StandInPin(file: "long-3m30.mov", frames: 6311, pass: .plain, side: .right,
                   reps: [.init(bottom: 89.48, verdict: .uncertain)]),
        StandInPin(file: "long-4m45.mov", frames: 8550, pass: .mirrored, side: .right,
                   reps: [.init(bottom: 89.38, verdict: .uncertain), .init(bottom: 232.16, verdict: .uncertain)]),
    ]
}

private func standInURL(_ name: String) -> URL? {
    let fm = FileManager.default
    var roots: [URL] = []
    if let env = ProcessInfo.processInfo.environment["SQUAT_FIXTURE_VIDEOS"], !env.isEmpty {
        let base = URL(fileURLWithPath: env, isDirectory: true)
        roots += [base.appendingPathComponent("long"), base]
    }
    // #filePath = <checkout>/Packages/SquatPipeline/Tests/SquatPipelineTests/<this file>
    var checkout = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { checkout.deleteLastPathComponent() }
    roots.append(checkout.appendingPathComponent("Fixtures/videos/long"))
    let parent = checkout.deletingLastPathComponent()
    if parent.lastPathComponent.hasSuffix("-wt") {
        let main = parent.deletingLastPathComponent()
            .appendingPathComponent(String(parent.lastPathComponent.dropLast(3)))
        roots.append(main.appendingPathComponent("Fixtures/videos/long"))
    }
    return roots.map { $0.appendingPathComponent(name) }.first { fm.fileExists(atPath: $0.path) }
}

@Suite("Long-clip stand-ins (local only)", .avExclusive, .timeLimit(.minutes(30)))
struct LongClipStandInTests {
    @Test("2m22 stand-in matches today's baseline",
          .enabled(if: standInURL("long-2m22.mov") != nil, "long-2m22.mov not found"))
    func standIn2m22() async throws { try await check(StandInPins.all[0]) }

    @Test("3m30 stand-in matches today's baseline",
          .enabled(if: standInURL("long-3m30.mov") != nil, "long-3m30.mov not found"))
    func standIn3m30() async throws { try await check(StandInPins.all[1]) }

    @Test("4m45 stand-in matches today's baseline",
          .enabled(if: standInURL("long-4m45.mov") != nil, "long-4m45.mov not found"))
    func standIn4m45() async throws { try await check(StandInPins.all[2]) }

    private func check(_ pin: StandInPin) async throws {
        let url = try #require(standInURL(pin.file))
        let outcome = Recorder<ScoutPlan.Outcome>()
        let set = try await PosePipeline.detectCandidates(videoAt: url, scoutOutcome: { outcome.append($0) })
        // `pin.frames` is the full-rate decode's frame count. Since P2b these clips are scouted: the merged set is
        // scout-rate outside the focus, so it holds fewer frames, and still spans the whole clip.
        #expect(outcome.all.count == 1 && outcome.all.first != .noScout, "outcome \(outcome.all)")
        #expect(set.times.count <= pin.frames, "frames \(set.times.count) vs \(pin.frames) at full rate")
        #expect(set.times.first.map { $0 < 0.1 } == true, "first time \(String(describing: set.times.first))")
        if let duration = await VideoProcessor.videoTrackDuration(of: url) {
            #expect(set.times.last.map { $0 > duration - 0.2 } == true, "last \(String(describing: set.times.last)) of \(duration)")
        }
        #expect(set.pass == pin.pass, "pass \(set.pass)")

        // Automatic choice: nothing is guessed (no subject, insufficientData, no reps).
        let auto = PosePipeline.reportWithSelection(from: set, choice: .automatic, analyzer: SquatAnalyzer())
        #expect(auto.selection.status != .chosen, "status \(auto.selection.status)")
        #expect(auto.selection.autoChoice == nil)
        #expect(auto.report.analysis.reps.isEmpty)
        #expect(auto.report.analysis.warnings.contains(.insufficientData))

        // Manual choice, as `squat-cli --track 0`.
        let analysis = PosePipeline.report(
            from: set, selection: auto.selection, choice: .track(0), analyzer: SquatAnalyzer()).analysis
        #expect(!analysis.warnings.contains(.insufficientData), "warnings: \(analysis.warnings)")
        #expect(analysis.sideUsed == pin.side, "side \(String(describing: analysis.sideUsed))")
        try #require(analysis.reps.count == pin.reps.count, "reps: \(analysis.reps.map(\.bottomTime))")
        for (rep, expected) in zip(analysis.reps, pin.reps) {
            #expect(abs(rep.bottomTime - expected.bottom) <= StandInPins.bottomTolerance,
                    "bottom \(rep.bottomTime) vs \(expected.bottom)")
            #expect(rep.verdict == expected.verdict, "verdict \(rep.verdict) at \(rep.bottomTime)")
        }
    }
}
