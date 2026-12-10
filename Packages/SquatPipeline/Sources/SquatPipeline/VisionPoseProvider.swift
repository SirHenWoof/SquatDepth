import CoreGraphics
import CoreVideo
import Foundation
import SquatCore
import Vision

// NOTE: newer SDKs export a `Vision.Joint`, so SquatCore's type must be written `SquatCore.Joint` in files that import Vision.

/// A raw Vision recognized point (already bottom-left origin, y up).
public struct VisionPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var confidence: Double

    public init(x: Double, y: Double, confidence: Double) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}

/// One person's joints as Vision reports them. Pure data so mapping is testable without images.
public typealias VisionPerson = [VNHumanBodyPoseObservation.JointName: VisionPoint]

public enum VisionJointMapping {
    /// Joints with confidence strictly below this are omitted.
    public static let confidenceFloor: Double = 0.1

    private static let table: [(VNHumanBodyPoseObservation.JointName, SquatCore.Joint)] = [
        (.nose, .nose), (.neck, .neck),
        (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
        (.leftHip, .leftHip), (.rightHip, .rightHip),
        (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
        (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
    ]

    /// Maps Vision joints to SquatCore joints. Coordinates pass through UNCHANGED (no flip), confidence
    /// passes through unchanged, left/right are not swapped, joints below the floor and joints
    /// SquatCore does not model are omitted.
    public static func joints(from person: VisionPerson) -> [SquatCore.Joint: Keypoint] {
        var result: [SquatCore.Joint: Keypoint] = [:]
        for (name, joint) in table {
            guard let p = person[name], p.confidence >= confidenceFloor else { continue }  // floor itself kept
            result[joint] = Keypoint(x: p.x, y: p.y, confidence: p.confidence)
        }
        return result
    }
}

/// Chooses which person to analyze when Vision reports several. Stateful so the choice is stable.
///
/// Rule: with no tracked subject, pick the LARGEST by bounding-box area over the hip/knee/ankle
/// joints present. Otherwise pick the candidate whose hip is NEAREST to the previously chosen
/// subject's hip (continuity), regardless of size or order. No candidates => [:].
///
/// Conservative edge cases (all fall back to "largest box", which also resets tracking):
/// - no tracked hip yet, or the previous subject had no hip joints (nothing to measure continuity from);
/// - the nearest candidate is more than `maxHipJump` away (subject left; do not glue onto a bystander
///   who merely happens to be nearest);
/// - no candidate has a hip joint;
/// - no candidates at all for `maxMissedFrames` consecutive calls (~1 s at 30 fps), tracking is dropped.
/// A short gap (fewer empty frames) keeps the last hip so the subject is re-picked by continuity.
public struct SubjectSelector: Sendable {
    /// Max distance a hip may move between consecutive detections and still count as the same person.
    /// Units are Vision-normalized image coordinates (0...1 per axis), which are NOT isotropic: one unit
    /// is the image width in x but the image height in y, so 0.3 is a different pixel distance per axis.
    static let maxHipJump = 0.3
    static let maxMissedFrames = 30

    private var lastHip: (x: Double, y: Double)?
    private var missedFrames = 0

    public init() {}

    public mutating func select(from people: [[SquatCore.Joint: Keypoint]]) -> [SquatCore.Joint: Keypoint] {
        guard !people.isEmpty else {
            missedFrames += 1
            if missedFrames > Self.maxMissedFrames { lastHip = nil }
            return [:]
        }
        missedFrames = 0

        var chosen: [SquatCore.Joint: Keypoint]?
        if let last = lastHip {
            var best: (distance: Double, person: [SquatCore.Joint: Keypoint])?
            for person in people {
                guard let hip = Self.hip(of: person) else { continue }
                let d = ((hip.x - last.x) * (hip.x - last.x) + (hip.y - last.y) * (hip.y - last.y)).squareRoot()
                if let cur = best {
                    if d < cur.distance { best = (d, person) }
                } else {
                    best = (d, person)
                }
            }
            if let best, best.distance <= Self.maxHipJump { chosen = best.person }
        }
        let pick = chosen ?? Self.largest(people)
        // A hip-less pick keeps no continuity anchor: next call re-acquires by size.
        lastHip = Self.hip(of: pick)
        return pick
    }

    private static let lowerBody: [SquatCore.Joint] = [
        .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
    ]

    /// Mean of the available hip joints (a single visible hip is used as is).
    private static func hip(of person: [SquatCore.Joint: Keypoint]) -> (x: Double, y: Double)? {
        let hips = [person[.leftHip], person[.rightHip]].compactMap { $0 }
        guard !hips.isEmpty else { return nil }
        let n = Double(hips.count)
        return (hips.reduce(0) { $0 + $1.x } / n, hips.reduce(0) { $0 + $1.y } / n)
    }

    /// Bbox area over hip/knee/ankle only, so a raised nose/shoulder cannot inflate a small person.
    /// Ties (e.g. equal or degenerate boxes) break on more joints, then higher mean confidence, so the
    /// result rarely depends on input order; fully identical candidates keep the first listed.
    private static func largest(_ people: [[SquatCore.Joint: Keypoint]]) -> [SquatCore.Joint: Keypoint] {
        func score(_ person: [SquatCore.Joint: Keypoint]) -> (Double, Int, Double) {
            let pts = lowerBody.compactMap { person[$0] }
            guard let first = pts.first else { return (0, 0, 0) }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let conf = pts.reduce(0) { $0 + $1.confidence } / Double(pts.count)
            return ((maxX - minX) * (maxY - minY), pts.count, conf)
        }
        var best = people[0]
        var bestScore = score(best)
        for person in people.dropFirst() {
            let s = score(person)
            // Areas within 1e-9 are equal: identical bodies at different x differ by float rounding only,
            // and that noise must not decide the winner (first listed wins a genuine tie).
            let tied = abs(s.0 - bestScore.0) <= 1e-9
            if s.0 > bestScore.0 + 1e-9 || (tied && (s.1 > bestScore.1 || (s.1 == bestScore.1 && s.2 > bestScore.2))) {
                best = person
                bestScore = s
            }
        }
        return best
    }
}

/// Vision-backed pose provider (VNDetectHumanBodyPoseRequest). Frame = decoded video frame.
///
/// Handler choice: one `VNImageRequestHandler(cvPixelBuffer:orientation: .up)` and one request per
/// frame. Frames are already upright (VideoProcessor applied preferredTransform), so `.up` is
/// correct; passing the track orientation again would double-rotate. Handlers are bound to one image
/// and VNRequest is not thread-safe, so neither is reused (both are cheap next to inference).
/// `VNSequenceRequestHandler` is not used: it adds nothing for body pose (no temporal model).
///
/// Create one provider per video (or call `resetSubject()`): the subject-continuity state persists
/// across `detect` calls.
public final class VisionPoseProvider: PoseProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var selector = SubjectSelector()

    public init() {}

    /// Forgets the tracked subject (use when reusing a provider for another video).
    public func resetSubject() { lock.withLock { selector = SubjectSelector() } }

    /// Frame-by-frame subject choice (`SubjectSelector`). Superseded by `detectCandidates(in:)` plus
    /// track-level selection (`SubjectSelection`), which `PosePipeline` now uses; kept (not deleted) as
    /// the stateless-per-video fallback behind the unchanged `PoseProvider` protocol.
    public func detect(in frame: VideoFrame) async throws -> [SquatCore.Joint: Keypoint] {
        let people = try await candidates(in: frame)
        return lock.withLock { selector.select(from: people) }
    }

    /// Every candidate person in the frame (0.1 floor + mapping), order unspecified. Stateless: does not
    /// touch the `detect(in:)` subject-continuity state.
    public func detectCandidates(in frame: VideoFrame) async throws -> [[SquatCore.Joint: Keypoint]] {
        try await candidates(in: frame)
    }

    /// Both Vision passes on one frame: `plain` (`.up`) and `mirrored` (`.upMirrored` on the same pixel
    /// buffer, one request and handler each, never reused), with the mirrored people already mapped back to
    /// the original image via `MirrorMapping.unmirror` (so both arrays share one coordinate space, 0.1 floor
    /// applied). Order within each array is unspecified; the arrays are not index-aligned.
    ///
    /// `.upMirrored` costs no pixel copy: Vision applies the orientation itself and reports points in the
    /// ORIENTED (mirrored) image space, so the raw people are unmirrored before the floor/mapping. Checked
    /// against a CIImage pixel-flip control on every fixture clip (MirrorMappingFixtureTests).
    public func detectCandidatePair(
        in frame: VideoFrame
    ) async throws -> (plain: [[SquatCore.Joint: Keypoint]], mirrored: [[SquatCore.Joint: Keypoint]]) {
        try Task.checkCancellation()
        let concurrent = Self.pairRunsConcurrently
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    cont.resume(returning: try Self.recognizePair(frame.pixelBuffer, concurrent: concurrent))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// The mirrored half of `detectCandidatePair` alone (same request, orientation, unmirroring and floor), for a
    /// frame whose plain people are already known (P2b: the focus stage reuses the scout's plain detections).
    public func detectMirroredCandidates(in frame: VideoFrame) async throws -> [[SquatCore.Joint: Keypoint]] {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let people = try Self.people(in: frame.pixelBuffer, orientation: .upMirrored)
                    cont.resume(returning: people.map { VisionJointMapping.joints(from: MirrorMapping.unmirror($0)) })
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// The two passes of `detectCandidatePair` run on two threads at once. Measured on an M5 Pro Mac over
    /// 300 frames of IMG_5643 / IMG_5296: concurrent 6.6 / 7.0 ms per frame vs sequential 7.8 / 8.3 (plain
    /// alone 3.9 / 4.3). Frames reach the pipeline one at a time, so no other Vision request overlaps the
    /// two (since P1 only the next frames' decode and conversion run alongside, on VideoProcessor's decode
    /// thread). Not measured on an iPhone (shared Neural Engine/GPU may serialize them; re-check there).
    static let pairRunsConcurrently = true

    /// Runs both passes. Each pass has its own handler and request (VNRequest is not thread-safe), so the
    /// concurrent mode shares only the read-only pixel buffer.
    static func recognizePair(
        _ buffer: CVPixelBuffer, concurrent: Bool
    ) throws -> (plain: [[SquatCore.Joint: Keypoint]], mirrored: [[SquatCore.Joint: Keypoint]]) {
        let plainPeople: [VisionPerson]
        let mirroredPeople: [VisionPerson]
        if concurrent {
            // The mirrored pass runs on a second thread while this one runs plain; the group wait orders
            // the box write before the read. The buffer is only read by both handlers.
            final class Box: @unchecked Sendable {
                let buffer: CVPixelBuffer
                var result: Result<[VisionPerson], Error> = .success([])
                init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
            }
            let box = Box(buffer)
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                box.result = Result { try people(in: box.buffer, orientation: .upMirrored) }
            }
            let plain = Result { try people(in: buffer, orientation: .up) }
            group.wait()
            plainPeople = try plain.get()
            mirroredPeople = try box.result.get()
        } else {
            plainPeople = try people(in: buffer, orientation: .up)
            mirroredPeople = try people(in: buffer, orientation: .upMirrored)
        }
        return (
            plainPeople.map(VisionJointMapping.joints(from:)),
            mirroredPeople.map { VisionJointMapping.joints(from: MirrorMapping.unmirror($0)) }
        )
    }

    private func candidates(in frame: VideoFrame) async throws -> [[SquatCore.Joint: Keypoint]] {
        try Task.checkCancellation()
        // Vision's perform() is synchronous and slow; run it off the cooperative thread pool.
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try Self.recognize(frame.pixelBuffer)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    private static func recognize(_ buffer: CVPixelBuffer) throws -> [[SquatCore.Joint: Keypoint]] {
        try people(in: buffer, orientation: .up).map(VisionJointMapping.joints(from:))
    }

    /// Raw Vision people for one fresh handler + request. Points are in the space of the image AFTER
    /// `orientation` is applied (normalized, origin bottom-left, y up).
    private static func people(in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> [VisionPerson] {
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            // A failed load is skipped, not turned into an empty "person" that would count as a detection.
            guard let points = try? observation.recognizedPoints(.all) else { return nil }
            var person: VisionPerson = [:]
            for (name, p) in points {
                // VNRecognizedPoint.location is normalized, origin bottom-left, y up: no conversion.
                person[name] = VisionPoint(x: Double(p.location.x), y: Double(p.location.y), confidence: Double(p.confidence))
            }
            return person
        }
    }
}
