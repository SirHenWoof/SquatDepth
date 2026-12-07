import Foundation

/// Failures of `CandidateSetCodec.decode`.
public enum CandidateSetCodecError: Error, Equatable, Sendable {
    /// The data does not start with `SQDC`.
    case badMagic
    /// The data ends before the header or payload is complete.
    case truncated
    /// A newer (or unknown) format version than this build reads.
    case unsupportedVersion(Int)
    /// Right header, but the payload does not decompress or parse.
    case corrupt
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
public enum CandidateSetCodec {
    public static let magic = "SQDC"
    public static let currentVersion = 1

    /// TODO(engineer): implement.
    public static func encode(_ set: CandidateSet) throws -> Data {
        Data()
    }

    /// TODO(engineer): implement.
    public static func decode(_ data: Data) throws -> CandidateSet {
        throw CandidateSetCodecError.corrupt
    }
}
