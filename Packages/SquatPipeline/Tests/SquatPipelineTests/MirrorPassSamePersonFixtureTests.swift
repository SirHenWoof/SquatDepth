import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// T6: same-person pass scoring on the real clips. LOCAL ONLY. Videos come from `$SQUAT_FIXTURE_VIDEOS` (a
/// directory), else `<repo>/Fixtures/videos`; IMG_7327 from `$SQUAT_IMG7327`, else `~/Downloads/IMG_7327.MOV`.
/// Every test is skipped when its clip is absent (never in CI).
private enum SamePersonClips {
    static func fixture(_ name: String) -> URL? {
        var dir = FixturePaths.videos
        if let env = ProcessInfo.processInfo.environment["SQUAT_FIXTURE_VIDEOS"], !env.isEmpty {
            dir = URL(fileURLWithPath: env, isDirectory: true)
        }
        let url = dir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var img7327: URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["SQUAT_IMG7327"], !env.isEmpty {
            return fm.fileExists(atPath: env) ? URL(fileURLWithPath: env) : nil
        }
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/IMG_7327.MOV")
        return fm.fileExists(atPath: home.path) ? home : nil
    }

    struct Run {
        var set: CandidateSet
        var selection: SubjectSelection
        var decision: PassDecision?
        func analysis(_ choice: SubjectChoice = .automatic) -> AnalysisResult {
            PosePipeline.report(from: set, selection: selection, choice: choice, analyzer: SquatAnalyzer()).analysis
        }
    }

    static func run(_ url: URL) async throws -> Run {
        let decision = Recorder<PassDecision>()
        let set = try await PosePipeline.detectCandidates(videoAt: url, passDecision: { decision.append($0) })
        return Run(set: set, selection: SubjectSelection.select(from: set), decision: decision.all.first)
    }
}

private func describe(_ r: SamePersonClips.Run) -> String {
    let reps = r.analysis().reps.map { "\($0.verdict) @\($0.bottomTime)" }.joined(separator: "; ")
    return "pass \(r.set.pass), reps [\(reps)], decision \(String(describing: r.decision))"
}

@Suite("Same-person pass choice on fixtures (local only)", .avExclusive, .serialized, .timeLimit(.minutes(30)))
struct MirrorPassSamePersonFixtureTests {
    @Test(.enabled(if: SamePersonClips.img7327 != nil, "IMG_7327.MOV not found (set SQUAT_IMG7327 or put it in ~/Downloads)"))
    func img7327ChoosesMirroredAndTheLifterIsSeenThroughTheRepAt89Seconds() async throws {
        let r = try await SamePersonClips.run(try #require(SamePersonClips.img7327))
        #expect(r.set.pass == .mirrored, "\(describe(r))")
        let lifter = try #require(r.decision?.mirrored.lifter, "no mirrored lifter: \(describe(r))")
        #expect((r.decision?.mirrored.coverage ?? 0) > 0.85, "mirrored coverage \(String(describing: r.decision?.mirrored.coverage))")

        let analysis = r.analysis(.track(lifter))
        let rep = try #require(analysis.reps.first { abs($0.bottomTime - 89.4) <= 0.3 },
                               "no rep near 89.4 s: \(describe(r))")
        #expect(rep.verdict != .fail, "\(describe(r))")

        let track = try #require(r.selection.tracks.first { $0.id == lifter })
        let window = r.set.times.indices.filter { (84.4...89.6).contains(r.set.times[$0]) }
        try #require(!window.isEmpty)
        let withHip = window.filter {
            guard let d = track.detections[$0] else { return false }
            return d.joints[.leftHip] != nil || d.joints[.rightHip] != nil
        }.count
        #expect(Double(withHip) / Double(window.count) >= 0.9, "hip on \(withHip) of \(window.count) frames")
    }

    // One test per clip so each is skipped on its own when its video is absent (`.enabled(if:)` is evaluated
    // once per test, so a parameterized test could not skip a single argument).
    @Test(.enabled(if: SamePersonClips.fixture("IMG_5296.mov") != nil, "IMG_5296.mov not found (set SQUAT_FIXTURE_VIDEOS)"))
    func img5296KeepsPlainAndPasses() async throws { try await checkPassAndVerdict("IMG_5296.mov", .plain) }

    @Test(.enabled(if: SamePersonClips.fixture("IMG_5569.mov") != nil, "IMG_5569.mov not found (set SQUAT_FIXTURE_VIDEOS)"))
    func img5569KeepsPlainAndPasses() async throws { try await checkPassAndVerdict("IMG_5569.mov", .plain) }

    @Test(.enabled(if: SamePersonClips.fixture("IMG_5643.mov") != nil, "IMG_5643.mov not found (set SQUAT_FIXTURE_VIDEOS)"))
    func img5643KeepsPlainAndIsUncertain() async throws { try await checkPassAndVerdict("IMG_5643.mov", .plain) }

    @Test(.enabled(if: SamePersonClips.fixture("IMG_7330.mov") != nil, "IMG_7330.mov not found (set SQUAT_FIXTURE_VIDEOS)"))
    func img7330KeepsMirroredAndIsUncertain() async throws { try await checkPassAndVerdict("IMG_7330.mov", .mirrored) }

    @Test(.enabled(if: SamePersonClips.fixture("IMG_7510.mov") != nil, "IMG_7510.mov not found (set SQUAT_FIXTURE_VIDEOS)"))
    func img7510KeepsMirroredAndNeverPasses() async throws { try await checkPassAndVerdict("IMG_7510.mov", .mirrored) }

    private func checkPassAndVerdict(_ name: String, _ pass: DetectionPass) async throws {
        let r = try await SamePersonClips.run(try #require(SamePersonClips.fixture(name)))
        #expect(r.set.pass == pass, "\(name): \(describe(r))")
        let reps = r.analysis().reps
        try #require(!reps.isEmpty, "\(name): no reps")
        switch name {
        case "IMG_5296.mov", "IMG_5569.mov": #expect(reps.map(\.verdict) == [.pass], "\(describe(r))")
        case "IMG_5643.mov", "IMG_7330.mov": #expect(reps.map(\.verdict) == [.uncertain], "\(describe(r))")
        default: #expect(reps.allSatisfy { $0.verdict != .pass }, "\(describe(r))")
        }
    }
}
