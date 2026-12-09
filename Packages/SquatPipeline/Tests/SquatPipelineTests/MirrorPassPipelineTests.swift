import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: stage 1 with scripted `candidateSource` + `mirroredSource` on a generated clip.
/// The mirrored source returns detections ALREADY unmirrored (as `VisionPoseProvider.detectCandidatePair` does).
/// FAILING FIRST: the stub ignores `mirroredSource`.
@Suite("Mirror pass: detectCandidates and report", .avExclusive, .serialized, .timeLimit(.minutes(2)))
struct MirrorPassPipelineTests {
    private func lifter(_ depth: Double, dropouts: [ClosedRange<Int>] = [], cx: Double = 0.6) -> SyntheticCrowd.Person {
        MirrorScene.lifter(depth: depth, cx: cx, dropouts: dropouts)
    }

    private func detect(plain: [SyntheticCrowd.Person], mirrored: [SyntheticCrowd.Person]?) async throws -> CandidateSet {
        let url = try await MirrorScene.clip()
        defer { try? FileManager.default.removeItem(at: url) }
        return try await PosePipeline.detectCandidates(
            videoAt: url, candidateSource: MirrorScene.source(plain),
            mirroredSource: mirrored.map { MirrorScene.source($0) })
    }

    // MARK: pass choice end to end

    @Test func plainAt19PercentAgainstMirroredAt100PicksMirroredAndKeepsThePlainCompanion() async throws {
        let plain = [lifter(MirrorScene.passDepth, dropouts: [62...329])]
        let set = try await detect(plain: plain, mirrored: [lifter(MirrorScene.passDepth)])
        #expect(set.pass == .mirrored)
        #expect(set.candidates == MirrorScene.set([lifter(MirrorScene.passDepth)]).candidates)
        #expect(set.plainCandidates == MirrorScene.set(plain).candidates)
        #expect(set.times.count == MirrorScene.frames)
    }

    @Test func equalCoverageGoesToPlain() async throws {
        let both = [lifter(MirrorScene.passDepth)]
        let set = try await detect(plain: both, mirrored: both)
        #expect(set.pass == .plain)
        #expect(set.plainCandidates == nil)
        #expect(set.candidates == MirrorScene.set(both).candidates)
    }

    @Test func aLeadBelowTheMarginGoesToPlain() async throws {
        let set = try await detect(
            plain: [lifter(MirrorScene.passDepth, dropouts: [306...329])], mirrored: [lifter(MirrorScene.passDepth)])
        #expect(set.pass == .plain)
        #expect(set.plainCandidates == nil)
    }

    @Test func plainChosenAgainstMirroredAmbiguousGoesToPlain() async throws {
        let set = try await detect(
            plain: [lifter(MirrorScene.passDepth, dropouts: [165...329])],
            mirrored: [lifter(MirrorScene.passDepth), lifter(MirrorScene.passDepth, cx: 0.2)])
        #expect(set.pass == .plain)
        #expect(set.plainCandidates == nil)
    }

    // MARK: no mirror source = today

    @Test func withoutAMirroredSourceTheResultIsExactlyTodays() async throws {
        let people = [lifter(MirrorScene.passDepth)]
        let set = try await detect(plain: people, mirrored: nil)
        #expect(set.pass == .plain)
        #expect(set.plainCandidates == nil)
        #expect(set.candidates == MirrorScene.set(people).candidates)

        var expected = set
        expected.pass = .plain
        expected.plainCandidates = nil
        #expect(set == expected)
        let decoded = try CandidateSetCodec.decode(try CandidateSetCodec.encode(set))
        #expect(decoded == set)
        #expect(decoded.plainCandidates == nil, "a plain set carries no companion on disk")

        let url = try await MirrorScene.clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(videoAt: url, candidateSource: MirrorScene.source(people))
        let direct = PosePipeline.report(from: set, analyzer: SquatAnalyzer())
        #expect(report.analysis == direct.analysis)
        #expect(MirrorScene.verdicts(report.analysis) == [.pass, .pass, .pass])
    }

    // MARK: reports

    @Test func aMirroredOnlyFailBecomesUncertainHipMayBeHidden() async throws {
        let url = try await MirrorScene.clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(
            videoAt: url,
            candidateSource: MirrorScene.source([lifter(MirrorScene.failDepth, dropouts: [62...329])]),
            mirroredSource: MirrorScene.source([lifter(MirrorScene.failDepth)]))
        #expect(report.analysis.reps.count == 3)
        #expect(report.analysis.reps.allSatisfy { $0.verdict == .uncertain && $0.uncertaintyReason == .hipMayBeHidden })

        // The debug path goes through the same function and agrees.
        let debug = try await PosePipeline.debugReport(
            videoAt: url,
            candidateSource: MirrorScene.source([lifter(MirrorScene.failDepth, dropouts: [62...329])]),
            mirroredSource: MirrorScene.source([lifter(MirrorScene.failDepth)]))
        #expect(debug.report.analysis == report.analysis)
    }

    @Test func aMirroredPassStaysAPass() async throws {
        let url = try await MirrorScene.clip()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await PosePipeline.report(
            videoAt: url,
            candidateSource: MirrorScene.source([lifter(MirrorScene.passDepth, dropouts: [62...329])]),
            mirroredSource: MirrorScene.source([lifter(MirrorScene.passDepth)]))
        #expect(MirrorScene.verdicts(report.analysis) == [.pass, .pass, .pass])
    }

    @Test func aMirroredFailIsConfirmedPerRepByWhatThePlainPassSaw() async throws {
        // Plain sees the failing lifter in 50% of frames (reps 1-2 only); mirrored in all. Mirrored wins, and the
        // plain companion confirms the reps it saw; the third rep has no plain evidence.
        let report = try await {
            let url = try await MirrorScene.clip()
            defer { try? FileManager.default.removeItem(at: url) }
            return try await PosePipeline.report(
                videoAt: url,
                candidateSource: MirrorScene.source([lifter(MirrorScene.failDepth, dropouts: [200...329])]),
                mirroredSource: MirrorScene.source([lifter(MirrorScene.failDepth)]))
        }()
        let verdicts = MirrorScene.verdicts(report.analysis)
        #expect(verdicts.count == 3)
        #expect(verdicts.first == .fail, "rep 1 is fully seen by plain: confirmed")
        #expect(verdicts.last == .uncertain, "rep 3 is not seen by plain: unconfirmed")
        #expect(report.analysis.reps.last?.uncertaintyReason == .hipMayBeHidden)
    }
}
