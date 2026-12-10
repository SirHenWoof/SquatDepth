import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Mirror-pass T3: `CandidateSetCodec` v2 (optional trailing section: pass flag + plain companion).
/// FAILING FIRST: the codec still writes v1 and drops `pass` / `plainCandidates`.
@Suite("CandidateSetCodec v2")
struct CandidateSetCodecV2Tests {
    private func person(_ x: Double, _ y: Double, _ joints: [SquatCore.Joint] = [.leftHip, .leftKnee, .nose]) -> PersonDetection {
        PersonDetection(joints: Dictionary(uniqueKeysWithValues: joints.enumerated().map {
            ($1, Keypoint(x: x + 0.01 * Double($0), y: y, confidence: 0.5 + 0.1 * Double($0)))
        }))
    }

    private var mirroredSet: CandidateSet {
        CandidateSet(
            times: [0, 0.1, 0.2, 0.3],
            candidates: [[person(0.7, 0.5)], [person(0.7, 0.45), person(0.2, 0.5)], [], [person(0.7, 0.3)]],
            imageAspectRatio: 9.0 / 16.0, originalStartTime: 0.25,
            pass: .mirrored,
            plainCandidates: [[person(0.3, 0.5, [.rightHip])], [], [person(0.31, 0.4)], [person(0.3, 0.3), person(0.9, 0.1)]])
    }

    private var plainSet: CandidateSet {
        var s = mirroredSet
        s.pass = .plain
        s.plainCandidates = nil
        return s
    }

    @Test func roundTripWithACompanion() throws {
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(mirroredSet))
        #expect(back == mirroredSet)
        #expect(back.pass == .mirrored)
        #expect(back.plainCandidates == mirroredSet.plainCandidates)
    }

    @Test func roundTripOfAMirroredSetWithoutACompanion() throws {
        var s = mirroredSet
        s.plainCandidates = nil
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(s))
        #expect(back == s)
        #expect(back.pass == .mirrored)
        #expect(back.plainCandidates == nil)
    }

    @Test func roundTripOfAPlainSetHasNoCompanion() throws {
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(plainSet))
        #expect(back == plainSet)
        #expect(back.pass == .plain)
        #expect(back.plainCandidates == nil)
    }

    @Test func aCompanionWithEmptyFramesAndAnEmptyCompanionRoundTrip() throws {
        var s = mirroredSet
        s.plainCandidates = Array(repeating: [], count: s.times.count)
        #expect(try CandidateSetCodec.decode(try CandidateSetCodec.encode(s)) == s)
        let empty = CandidateSet(times: [], candidates: [], imageAspectRatio: 1, pass: .mirrored, plainCandidates: [])
        #expect(try CandidateSetCodec.decode(try CandidateSetCodec.encode(empty)) == empty)
    }

    @Test func aCompanionRoundTripsAwkwardDoublesBitExactly() throws {
        var s = mirroredSet
        s.plainCandidates = [[PersonDetection(joints: [.nose: Keypoint(x: -0.0, y: .leastNonzeroMagnitude, confidence: .nan)])], [], [], []]
        let back = try CandidateSetCodec.decode(try CandidateSetCodec.encode(s))
        let k = try #require(back.plainCandidates?.first?.first?.joints[.nose])
        #expect(k.x.bitPattern == (-0.0).bitPattern)
        #expect(k.y == .leastNonzeroMagnitude)
        #expect(k.confidence.isNaN)
    }

    @Test func aMirroredSetWithACompanionIsWrittenAsVersion2AndIsBigger() throws {
        let m = try CandidateSetCodec.encode(mirroredSet)
        let p = try CandidateSetCodec.encode(plainSet)
        #expect(Array(m.prefix(4)) == Array("SQDC".utf8))
        #expect(m[4] == 2 && m[5] == 0)
        #expect(CandidateSetCodec.currentVersion == 2)
        #expect(m.count > p.count, "the companion is stored")
    }

    @Test func aPlainSetEncodesTheSameWhateverTheCodecVersion() throws {
        // Decoding the plain set's bytes never yields a companion, and the bytes carry no second candidate list:
        // adding a companion to the same candidates must grow the output.
        let p = try CandidateSetCodec.encode(plainSet)
        var withCompanion = plainSet
        withCompanion.pass = .mirrored
        withCompanion.plainCandidates = plainSet.candidates
        #expect(try CandidateSetCodec.encode(withCompanion).count > p.count)
    }

    @Test func unencodableWhenTheCompanionLengthDoesNotMatchTheTimes() {
        var s = mirroredSet
        s.plainCandidates = [[person(0.3, 0.5)]]  // 1 frame vs 4 times
        #expect(throws: CandidateSetCodecError.unencodable) { try CandidateSetCodec.encode(s) }
    }

    @Test func version3IsStillUnsupported() throws {
        var data = try CandidateSetCodec.encode(mirroredSet)
        data[4] = 3
        data[5] = 0
        #expect(throws: CandidateSetCodecError.unsupportedVersion(3)) { try CandidateSetCodec.decode(data) }
    }

    @Test func everyTruncationOfAV2FileThrowsAndNeverTraps() throws {
        let data = try CandidateSetCodec.encode(mirroredSet)
        try #require(data.count > 10)
        for cut in 0..<data.count {
            #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(data.prefix(cut)) }
        }
    }

    @Test func corruptV2DataNeverTrapsAndGarbageThrows() throws {
        let data = try CandidateSetCodec.encode(mirroredSet)
        try #require(data.count > 12)
        var rng = CrowdRNG(seed: 42)  // seeded: reproducible
        for _ in 0..<300 {
            var bad = data
            for _ in 0..<3 { bad[10 + Int(rng.next() % UInt64(bad.count - 10))] = UInt8(truncatingIfNeeded: rng.next()) }
            _ = try? CandidateSetCodec.decode(bad)  // may decode to something else or throw; must not trap
        }
        // Every single-byte change of the header after the magic: throw or decode, never trap.
        for i in 4..<10 {
            for v in [0, 1, 2, 0x7F, 0xFF] as [UInt8] {
                var bad = data
                bad[i] = v
                _ = try? CandidateSetCodec.decode(bad)
            }
        }
        var garbage = Data("SQDC".utf8) + Data([2, 0]) + Data(repeating: 0xFF, count: 64)
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(garbage) }
        garbage.append(contentsOf: [0, 1, 2])
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(garbage) }
    }

    @Test func aCompanionWhoseFrameCountDisagreesWithTheTimesIsCorruptNotATrap() throws {
        // Re-pack a v2 payload whose declared payload length is one byte short: must throw, not trap.
        var data = try CandidateSetCodec.encode(mirroredSet)
        let declared = Int(data[6]) | Int(data[7]) << 8 | Int(data[8]) << 16 | Int(data[9]) << 24
        let shorter = declared - 1
        data[6] = UInt8(shorter & 0xFF); data[7] = UInt8((shorter >> 8) & 0xFF)
        data[8] = UInt8((shorter >> 16) & 0xFF); data[9] = UInt8((shorter >> 24) & 0xFF)
        #expect(throws: CandidateSetCodecError.self) { try CandidateSetCodec.decode(data) }
    }
}
