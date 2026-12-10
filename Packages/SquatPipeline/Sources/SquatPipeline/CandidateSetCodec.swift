import Compression
import Foundation
import SquatCore

/// Failures of `CandidateSetCodec.decode` (and `.unencodable` from `encode`).
public enum CandidateSetCodecError: Error, Equatable, Sendable {
    /// The data does not start with `SQDC`.
    case badMagic
    /// The data ends before the header or payload is complete.
    case truncated
    /// A newer (or unknown) format version than this build reads.
    case unsupportedVersion(Int)
    /// Right header, but the payload does not decompress or parse.
    case corrupt
    /// `encode` only: the set cannot be represented (times/candidates count mismatch, or a count overflows
    /// its field width).
    case unencodable
}

/// Binary (de)serialisation of a `CandidateSet` (history storage and diagnostics).
///
/// Format v1, all integers/floats little-endian:
///   header (uncompressed): "SQDC" (4 bytes ASCII), u16 version (= 1), u32 payloadLength (byte count of the
///   payload after decompression); then the payload compressed with LZFSE (Compression framework).
///   payload: u16 jointNameCount, then per name u8 byteCount + UTF-8 bytes (the string table, in bit order:
///   bit i of a person's mask is table entry i; v1 table is nose, neck, leftShoulder, rightShoulder, leftHip,
///   rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle, spelled as the Joint case names);
///   Float64 imageAspectRatio; Float64 originalStartTime; u32 frameCount; frameCount x Float64 times;
///   then per frame: u16 personCount, per person: u16 jointMask, then for each set bit in ascending order
///   Float64 x, Float64 y, Float64 confidence.
/// Doubles round-trip bit-exactly (incl. -0.0, subnormals, NaN payloads). Decoding never traps on bad input.
///
/// Format v2 (mirror pass) = the v1 header with version 2, and the v1 payload followed by an OPTIONAL trailing
/// section (inside the compressed payload): u8 pass (0 = plain, 1 = mirrored), u8 hasCompanion (0/1), then, when
/// 1, the plain companion (`CandidateSet.plainCandidates`): exactly frameCount frames in the per-frame layout
/// above (same string table). A v2 payload that ends right after the candidates is a plain set with no companion;
/// a plain pass with a companion, or any other flag value, is `.corrupt`.
/// Writing: a `.plain` set is written as v1, byte-identical to builds before the mirror pass (so they still read
/// it); a `.mirrored` set is written as v2. `currentVersion` (2) is the newest version this build reads; v1
/// always decodes as `.plain` without a companion.
///
/// The string table exists because `Joint` has no raw value: the decoder maps names, not case order, so a
/// reordered or extended `Joint` still reads old files. Names the decoder does not know are skipped (their
/// values are consumed and dropped) rather than rejected.
public enum CandidateSetCodec {
    public static let magic = "SQDC"
    public static let currentVersion = 2
    /// The version a `.plain` set is written as (no trailing section).
    static let plainVersion = 1

    static let headerSize = 10
    /// Upper bound on the declared decompressed size, so a corrupt header cannot trigger a huge allocation.
    /// A 10-minute 30 fps clip with 6 fully detected people is ~26 MB.
    static let maxPayloadLength = 256 * 1024 * 1024

    /// Stable on-disk name of each joint. Exhaustive switch: adding a `Joint` case fails to compile here.
    static func name(of joint: SquatCore.Joint) -> String {
        switch joint {
        case .nose: "nose"
        case .neck: "neck"
        case .leftShoulder: "leftShoulder"
        case .rightShoulder: "rightShoulder"
        case .leftHip: "leftHip"
        case .rightHip: "rightHip"
        case .leftKnee: "leftKnee"
        case .rightKnee: "rightKnee"
        case .leftAnkle: "leftAnkle"
        case .rightAnkle: "rightAnkle"
        }
    }

    /// v1 table order (bit i = entry i).
    static let v1Table: [SquatCore.Joint] = [
        .nose, .neck, .leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle,
        .rightAnkle,
    ]

    // MARK: encode

    /// Throws `.unencodable` when times and candidates (or the companion) differ in length, when a plain set
    /// carries a companion, or when a count overflows its field width.
    public static func encode(_ set: CandidateSet) throws -> Data {
        guard set.times.count == set.candidates.count, set.times.count <= Int(UInt32.max) else {
            throw CandidateSetCodecError.unencodable
        }
        if let companion = set.plainCandidates {
            guard set.pass == .mirrored, companion.count == set.times.count else { throw CandidateSetCodecError.unencodable }
        }
        let version = set.pass == .plain ? plainVersion : currentVersion
        var w = ByteWriter()
        let totalPeople = set.candidates.reduce(0) { $0 + $1.count }
            + (set.plainCandidates?.reduce(0) { $0 + $1.count } ?? 0)
        let frameBytes = set.times.count * (set.plainCandidates == nil ? 10 : 12)
        w.bytes.reserveCapacity(64 + frameBytes + totalPeople * (2 + v1Table.count * 24))

        w.u16(UInt16(v1Table.count))
        for joint in v1Table {
            let utf8 = Array(name(of: joint).utf8)
            w.u8(UInt8(utf8.count))
            w.bytes.append(contentsOf: utf8)
        }
        w.f64(set.imageAspectRatio)
        w.f64(set.originalStartTime)
        w.u32(UInt32(set.times.count))
        for t in set.times { w.f64(t) }
        try writeFrames(set.candidates, into: &w)
        if version >= 2 {
            w.u8(set.pass == .mirrored ? 1 : 0)
            w.u8(set.plainCandidates == nil ? 0 : 1)
            if let companion = set.plainCandidates { try writeFrames(companion, into: &w) }
        }
        let payload = w.bytes
        guard payload.count <= maxPayloadLength else { throw CandidateSetCodecError.unencodable }

        var out = Data(capacity: headerSize + payload.count / 2)
        out.append(contentsOf: Array(magic.utf8))
        var header = ByteWriter()
        header.u16(UInt16(version))
        header.u32(UInt32(payload.count))
        out.append(contentsOf: header.bytes)
        out.append(try compress(payload))
        return out
    }

    /// Per frame: u16 personCount, per person u16 jointMask + the set joints' x, y, confidence.
    private static func writeFrames(_ frames: [[PersonDetection]], into w: inout ByteWriter) throws {
        for frame in frames {
            guard frame.count <= Int(UInt16.max) else { throw CandidateSetCodecError.unencodable }
            w.u16(UInt16(frame.count))
            for person in frame {
                var mask: UInt16 = 0
                for (bit, joint) in v1Table.enumerated() where person.joints[joint] != nil {
                    mask |= 1 << UInt16(bit)
                }
                w.u16(mask)
                for joint in v1Table {
                    guard let k = person.joints[joint] else { continue }
                    w.f64(k.x)
                    w.f64(k.y)
                    w.f64(k.confidence)
                }
            }
        }
    }

    // MARK: decode

    public static func decode(_ data: Data) throws -> CandidateSet {
        let magicBytes = Array(magic.utf8)
        // Check whatever magic prefix is present first, so short garbage reports badMagic, short SQDC truncated.
        let prefix = Array(data.prefix(4))
        guard prefix == Array(magicBytes.prefix(prefix.count)) else { throw CandidateSetCodecError.badMagic }
        guard data.count >= headerSize else { throw CandidateSetCodecError.truncated }

        let header = Array(data.prefix(headerSize))
        let version = Int(header[4]) | Int(header[5]) << 8
        guard version == plainVersion || version == currentVersion else {
            throw CandidateSetCodecError.unsupportedVersion(version)
        }
        let payloadLength = Int(header[6]) | Int(header[7]) << 8 | Int(header[8]) << 16 | Int(header[9]) << 24
        guard payloadLength <= maxPayloadLength else { throw CandidateSetCodecError.corrupt }

        let compressed = data.dropFirst(headerSize)
        guard !compressed.isEmpty else { throw CandidateSetCodecError.truncated }
        let payload = try decompress(compressed, expectedLength: payloadLength)
        return try payload.withUnsafeBytes { raw in
            var r = ByteReader(buffer: raw)
            return try parsePayload(&r, version: version)
        }
    }

    private static func parsePayload(_ r: inout ByteReader, version: Int) throws -> CandidateSet {
        let nameCount = Int(try r.u16())
        guard nameCount <= 16 else { throw CandidateSetCodecError.corrupt }  // u16 mask holds 16 bits
        let known = Dictionary(uniqueKeysWithValues: SquatCore.Joint.allCases.map { (name(of: $0), $0) })
        var table: [SquatCore.Joint?] = []
        var seen = Set<SquatCore.Joint>()
        for _ in 0..<nameCount {
            let len = Int(try r.u8())
            guard let s = String(validating: try r.bytes(len), as: UTF8.self) else {
                throw CandidateSetCodecError.corrupt
            }
            let joint = known[s]
            if let joint {
                guard seen.insert(joint).inserted else { throw CandidateSetCodecError.corrupt }
            }
            table.append(joint)
        }
        let validMask: UInt16 = nameCount == 16 ? .max : (1 << UInt16(nameCount)) - 1

        let aspect = try r.f64()
        let start = try r.f64()
        let frameCount = Int(try r.u32())
        // Each frame needs >= 8 (time) + 2 (person count) bytes: reject impossible counts before allocating.
        guard frameCount <= r.remaining / 10 else { throw CandidateSetCodecError.corrupt }
        var times: [TimeInterval] = []
        times.reserveCapacity(frameCount)
        for _ in 0..<frameCount { times.append(try r.f64()) }

        let candidates = try readFrames(frameCount, table: table, validMask: validMask, from: &r)
        var pass = DetectionPass.plain
        var companion: [[PersonDetection]]?
        if version >= 2, r.remaining > 0 {
            switch try r.u8() {
            case 0: pass = .plain
            case 1: pass = .mirrored
            default: throw CandidateSetCodecError.corrupt
            }
            switch try r.u8() {
            case 0: break
            case 1:
                guard pass == .mirrored else { throw CandidateSetCodecError.corrupt }  // plain carries no companion
                companion = try readFrames(frameCount, table: table, validMask: validMask, from: &r)
            default: throw CandidateSetCodecError.corrupt
            }
        }
        guard r.remaining == 0 else { throw CandidateSetCodecError.corrupt }
        return CandidateSet(
            times: times, candidates: candidates, imageAspectRatio: aspect, originalStartTime: start,
            pass: pass, plainCandidates: companion)
    }

    /// `frameCount` frames in the `writeFrames` layout. Counts are checked against the bytes left before any
    /// allocation, so corrupt counts throw instead of allocating or trapping.
    private static func readFrames(
        _ frameCount: Int, table: [SquatCore.Joint?], validMask: UInt16, from r: inout ByteReader
    ) throws -> [[PersonDetection]] {
        // Each frame needs >= 2 bytes (its person count).
        guard frameCount <= r.remaining / 2 else { throw CandidateSetCodecError.corrupt }
        var frames: [[PersonDetection]] = []
        frames.reserveCapacity(frameCount)
        for _ in 0..<frameCount {
            let people = Int(try r.u16())
            guard people <= r.remaining / 2 else { throw CandidateSetCodecError.corrupt }
            var frame: [PersonDetection] = []
            frame.reserveCapacity(people)
            for _ in 0..<people {
                let mask = try r.u16()
                guard mask & ~validMask == 0 else { throw CandidateSetCodecError.corrupt }
                var joints: [SquatCore.Joint: Keypoint] = [:]
                joints.reserveCapacity(mask.nonzeroBitCount)
                for bit in 0..<table.count where mask & (1 << UInt16(bit)) != 0 {
                    let k = Keypoint(x: try r.f64(), y: try r.f64(), confidence: try r.f64())
                    if let joint = table[bit] { joints[joint] = k }
                }
                frame.append(PersonDetection(joints: joints))
            }
            frames.append(frame)
        }
        return frames
    }

    // MARK: compression

    private static func compress(_ payload: [UInt8]) throws -> Data {
        // LZFSE falls back to stored blocks on incompressible input, so a little headroom always suffices;
        // retry once with more just in case.
        for headroom in [4096, payload.count + 65536] {
            let capacity = payload.count + headroom
            var dst = [UInt8](repeating: 0, count: capacity)
            let n = payload.withUnsafeBufferPointer { src in
                dst.withUnsafeMutableBufferPointer { d in
                    compression_encode_buffer(d.baseAddress!, capacity, src.baseAddress!, src.count, nil,
                                              COMPRESSION_LZFSE)
                }
            }
            if n > 0 { return Data(dst.prefix(n)) }
        }
        throw CandidateSetCodecError.unencodable
    }

    private static func decompress(_ compressed: Data, expectedLength: Int) throws -> [UInt8] {
        // One extra byte of room detects a stream that decodes to more than the header claims.
        let capacity = expectedLength + 1
        var dst = [UInt8](repeating: 0, count: capacity)
        let n = compressed.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            dst.withUnsafeMutableBufferPointer { d in
                compression_decode_buffer(d.baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil,
                                          COMPRESSION_LZFSE)
            }
        }
        // compression_decode_buffer returns what it could decode from a cut-off stream, so short = truncated.
        if n < expectedLength { throw CandidateSetCodecError.truncated }
        if n != expectedLength { throw CandidateSetCodecError.corrupt }
        dst.removeLast()
        return dst
    }
}

// MARK: - little-endian byte helpers

private struct ByteWriter {
    var bytes: [UInt8] = []

    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func f64(_ v: Double) {
        withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
    }
}

private struct ByteReader {
    let buffer: UnsafeRawBufferPointer
    var offset = 0

    var remaining: Int { buffer.count - offset }

    private mutating func take(_ n: Int) throws -> Int {
        guard n >= 0, n <= remaining else { throw CandidateSetCodecError.corrupt }
        defer { offset += n }
        return offset
    }

    mutating func u8() throws -> UInt8 { buffer[try take(1)] }
    mutating func u16() throws -> UInt16 {
        UInt16(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(2), as: UInt16.self))
    }
    mutating func u32() throws -> UInt32 {
        UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(4), as: UInt32.self))
    }
    mutating func f64() throws -> Double {
        Double(bitPattern: UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: try take(8), as: UInt64.self)))
    }
    mutating func bytes(_ n: Int) throws -> UnsafeRawBufferPointer {
        let start = try take(n)
        return UnsafeRawBufferPointer(rebasing: buffer[start..<(start + n)])
    }
}
