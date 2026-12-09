import Foundation
import Testing
import SquatCore
@testable import SquatPipeline

@Suite("CandidateSetCodec")
struct CandidateSetCodecTests {
    // MARK: helpers

    private func person(_ joints: [(SquatCore.Joint, Double, Double, Double)]) -> PersonDetection {
        var d: [SquatCore.Joint: Keypoint] = [:]
        for (j, x, y, c) in joints { d[j] = Keypoint(x: x, y: y, confidence: c) }
        return PersonDetection(joints: d)
    }

    /// Equality on bit patterns (so -0.0 vs 0.0 and NaN payloads count).
    private func assertBitExact(_ a: CandidateSet, _ b: CandidateSet, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(a.imageAspectRatio.bitPattern == b.imageAspectRatio.bitPattern, sourceLocation: sourceLocation)
        #expect(a.originalStartTime.bitPattern == b.originalStartTime.bitPattern, sourceLocation: sourceLocation)
        #expect(a.times.map(\.bitPattern) == b.times.map(\.bitPattern), sourceLocation: sourceLocation)
        #expect(a.candidates.count == b.candidates.count, sourceLocation: sourceLocation)
        for (fa, fb) in zip(a.candidates, b.candidates) {
            #expect(fa.count == fb.count, sourceLocation: sourceLocation)
            for (pa, pb) in zip(fa, fb) {
                #expect(Set(pa.joints.keys) == Set(pb.joints.keys), sourceLocation: sourceLocation)
                for (j, ka) in pa.joints {
                    guard let kb = pb.joints[j] else { continue }
                    #expect(ka.x.bitPattern == kb.x.bitPattern, sourceLocation: sourceLocation)
                    #expect(ka.y.bitPattern == kb.y.bitPattern, sourceLocation: sourceLocation)
                    #expect(ka.confidence.bitPattern == kb.confidence.bitPattern, sourceLocation: sourceLocation)
                }
            }
        }
    }

    private var sample: CandidateSet {
        CandidateSet(
            times: [0, 0.1, 0.2, 0.3, 0.4],
            candidates: [
                [person([(.leftHip, 0.3, 0.5, 0.9), (.leftKnee, 0.31, 0.3, 0.8), (.nose, 0.3, 0.9, 1)]),
                 person([(.rightAnkle, 0.7, 0.05, 0.4)])],
                [],  // empty frame
                [person([])],  // a person with no joints
                [person(SquatCore.Joint.allCases.map { ($0, 0.5, 0.5, 0.5) })],
                [],
            ],
            imageAspectRatio: 9.0 / 16.0, originalStartTime: 1.0 / 3.0)
    }

    /// The set the committed golden file encodes (see the format doc on `CandidateSetCodec`).
    private var goldenSet: CandidateSet {
        CandidateSet(
            times: [0, 0.5, 0.75],
            candidates: [
                [person([(.leftHip, 0.25, 0.5, 0.875), (.rightHip, 0.3125, 0.4375, 0.5)]),
                 person([(.nose, 0.75, 0.125, 1), (.rightAnkle, 0.625, 0.0625, 0.25)])],
                [],
                [person([(.leftKnee, 0.5, 0.5, 0.25)])],
            ],
            imageAspectRatio: 0.5625, originalStartTime: 12.25)
    }

    // MARK: round trip

    @Test func roundTripIsBitExactIncludingEmptyFrames() throws {
        let set = sample
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(set))
        assertBitExact(set, back)
        #expect(back == set)
    }

    @Test func roundTripOfEmptySet() throws {
        let set = CandidateSet(times: [], candidates: [], imageAspectRatio: 1, originalStartTime: 0)
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(set))
        assertBitExact(set, back)
    }

    @Test func roundTripPreservesAwkwardDoubles() throws {
        let odd: [Double] = [-0.0, .leastNonzeroMagnitude, .greatestFiniteMagnitude, .infinity, .nan, 1e-300]
        let joints = zip(SquatCore.Joint.allCases, odd).map { ($0, $1, -$1, $1) }
        let set = CandidateSet(
            times: [-0.0, 1e-9], candidates: [[person(joints)], []],
            imageAspectRatio: .leastNormalMagnitude, originalStartTime: -5)
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(set))
        assertBitExact(set, back)
    }

    @Test func encodingStartsWithMagicAndVersion() throws {
        let data = try CandidateSetCodec.encode(sample)
        #expect(Array(data.prefix(4)) == Array("SQDC".utf8))
        try #require(data.count > 6, "encode must produce data")
        // u16 little-endian: a plain set may stay v1 or be written as v2 (without a companion); never above 2.
        #expect((data[4] == 1 || data[4] == 2) && data[5] == 0)
    }

    // MARK: size and speed

    @Test func nineThousandFramesTwoPeopleFitSizeAndTimeBudget() throws {
        var times: [Double] = []
        var frames: [[PersonDetection]] = []
        for i in 0..<9000 {
            let t = Double(i) / 30
            times.append(t)
            frames.append((0..<2).map { p in
                person(SquatCore.Joint.allCases.enumerated().map { k, j in
                    (j, 0.3 + 0.4 * Double(p) + 0.05 * sin(t + Double(k)), 0.5 + 0.3 * cos(t * 0.7 + Double(k)),
                     [0.4, 0.8, 0.95][(i + k) % 3])
                })
            })
        }
        let set = CandidateSet(times: times, candidates: frames, imageAspectRatio: 9.0 / 16.0, originalStartTime: 0)
        let clock = ContinuousClock()
        var data = Data()
        var back = set
        let elapsed = try clock.measure {
            data = try CandidateSetCodec.encode(set)
            back = try CandidateSetCodec.decode(data)
        }
        #expect(data.count < 4_000_000, "encoded \(data.count) bytes")
        #expect(elapsed < .seconds(1), "encode+decode took \(elapsed)")
        #expect(back == set)
    }

    // MARK: bad input

    @Test func wrongMagicThrowsBadMagic() throws {
        var data = try CandidateSetCodec.encode(sample)
        try #require(data.count > 6, "encode must produce data")
        data[0] = UInt8(ascii: "X")
        #expect(throws: CandidateSetCodecError.badMagic) { try CandidateSetCodec.decode(data) }
    }

    @Test func emptyAndShortDataThrowWithoutCrashing() {
        for n in 0..<4 {
            #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(Data(repeating: 0x53, count: n)) }
        }
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(Data("SQDC".utf8)) }
    }

    @Test func everyTruncationThrowsWithoutCrashing() throws {
        let data = try CandidateSetCodec.encode(sample)
        try #require(data.count > 10, "encode must produce data")
        for cut in 0..<data.count {
            #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(data.prefix(cut)) }
        }
    }

    @Test func corruptPayloadNeverCrashes() throws {
        let data = try CandidateSetCodec.encode(sample)
        try #require(data.count > 10, "encode must produce data")
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var bad = data
            for _ in 0..<3 { bad[Int.random(in: 10..<bad.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            _ = try? CandidateSetCodec.decode(bad)  // may decode to something else or throw; must not trap
        }
        var garbage = Data("SQDC".utf8) + Data([1, 0]) + Data(repeating: 0xFF, count: 64)
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(garbage) }
        garbage.append(contentsOf: [0, 1, 2])
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(garbage) }
    }

    @Test func futureVersionThrowsUnsupportedVersion() throws {
        var data = try CandidateSetCodec.encode(sample)
        try #require(data.count > 6, "encode must produce data")
        data[4] = 3  // v2 is current since the mirror pass
        data[5] = 0
        #expect(throws: CandidateSetCodecError.unsupportedVersion(3)) { try CandidateSetCodec.decode(data) }
        data[4] = 0xFF
        data[5] = 0xFF
        #expect(throws: CandidateSetCodecError.unsupportedVersion(65535)) { try CandidateSetCodec.decode(data) }
    }

    // MARK: golden

    @Test func committedGoldenV1FileDecodes() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/golden_v1.sqdc")
        let data = try Data(contentsOf: url)
        let set = try CandidateSetCodec.decode(data)
        assertBitExact(set, goldenSet)
        #expect(set.pass == .plain, "v1 data decodes as the plain pass")
        #expect(set.plainCandidates == nil)
    }

    // MARK: PipelineVersion

    @Test func pipelineVersionIsPositive() {
        #expect(PipelineVersion.current >= 1)
    }
}
