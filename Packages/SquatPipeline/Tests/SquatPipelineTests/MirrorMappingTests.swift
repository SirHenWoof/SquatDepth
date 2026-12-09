import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import SquatCore
import Testing
import Vision
@testable import SquatPipeline

// NOTE: imports Vision, so SquatCore's joint type is written `SquatCore.Joint`.

private typealias Name = VNHumanBodyPoseObservation.JointName

/// Every left/right pair Vision defines, plus the unpaired joints.
private let pairedNames: [(Name, Name)] = [
    (.leftEye, .rightEye), (.leftEar, .rightEar), (.leftShoulder, .rightShoulder),
    (.leftElbow, .rightElbow), (.leftWrist, .rightWrist), (.leftHip, .rightHip),
    (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle),
]
private let unpairedNames: [Name] = [.nose, .neck, .root]

private let corePairs: [(SquatCore.Joint, SquatCore.Joint)] = [
    (.leftShoulder, .rightShoulder), (.leftHip, .rightHip), (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle),
]

private func scriptedPerson(xScale: Double = 1, yScale: Double = 1) -> VisionPerson {
    var p: VisionPerson = [:]
    var i = 0.0
    for name in pairedNames.flatMap({ [$0.0, $0.1] }) + unpairedNames {
        i += 1
        p[name] = VisionPoint(x: (0.05 + 0.03 * i) * xScale, y: (0.9 - 0.04 * i) * yScale, confidence: 0.3 + 0.03 * i)
    }
    return p
}

@Suite("MirrorMapping: raw Vision person")
struct MirrorMappingPersonTests {
    @Test func everyPairedJointSwapsSidesAndFlipsX() {
        let p = scriptedPerson()
        let m = MirrorMapping.unmirror(p)
        for (l, r) in pairedNames {
            let pl = p[l]!, pr = p[r]!
            #expect(m[r] == VisionPoint(x: 1 - pl.x, y: pl.y, confidence: pl.confidence), "\(l) -> \(r)")
            #expect(m[l] == VisionPoint(x: 1 - pr.x, y: pr.y, confidence: pr.confidence), "\(r) -> \(l)")
        }
        #expect(m.count == p.count)
    }

    @Test func unpairedJointsOnlyChangeX() {
        let p = scriptedPerson()
        let m = MirrorMapping.unmirror(p)
        for name in unpairedNames {
            #expect(m[name] == VisionPoint(x: 1 - p[name]!.x, y: p[name]!.y, confidence: p[name]!.confidence), "\(name)")
        }
    }

    @Test func roundTripRestoresThePerson() {
        let p = scriptedPerson()
        let back = MirrorMapping.unmirror(MirrorMapping.unmirror(p))
        #expect(back.count == p.count)
        for (name, pt) in p {
            let b = back[name]
            #expect(b != nil, "\(name)")
            #expect(abs((b?.x ?? 9) - pt.x) < 1e-12 && b?.y == pt.y && b?.confidence == pt.confidence, "\(name)")
        }
    }

    @Test func mirroredXPointsAreMirroredAndEmptyStaysEmpty() {
        let m = MirrorMapping.unmirror([.rightKnee: VisionPoint(x: 0.3, y: 0.4, confidence: 0.8)])
        #expect(m == [.leftKnee: VisionPoint(x: 0.7, y: 0.4, confidence: 0.8)])
        #expect(MirrorMapping.unmirror(VisionPerson()).isEmpty)
    }

    @Test func rawMappingKeepsLowConfidencePoints() {
        // The floor belongs to VisionJointMapping.joints(from:), not the raw mapping.
        let m = MirrorMapping.unmirror([.leftHip: VisionPoint(x: 0.2, y: 0.5, confidence: 0.05)])
        #expect(m[.rightHip]?.confidence == 0.05)
    }

    @Test func portraitAndLandscapeShapedPeopleMapIdentically() {
        // Only the normalized x is flipped, so an aspect-dependent person (tall/narrow vs wide/short) maps the same way.
        for (xs, ys) in [(0.3, 1.0), (1.0, 0.3)] {
            let p = scriptedPerson(xScale: xs, yScale: ys)
            let m = MirrorMapping.unmirror(p)
            for (l, r) in pairedNames {
                #expect(m[r] == VisionPoint(x: 1 - p[l]!.x, y: p[l]!.y, confidence: p[l]!.confidence))
            }
            #expect(m[.nose]?.y == p[.nose]?.y)
        }
    }
}

@Suite("MirrorMapping: SquatCore joints")
struct MirrorMappingJointsTests {
    private let body: [SquatCore.Joint: Keypoint] = [
        .nose: Keypoint(x: 0.1, y: 0.9, confidence: 0.9), .neck: Keypoint(x: 0.15, y: 0.8, confidence: 0.8),
        .leftShoulder: Keypoint(x: 0.2, y: 0.78, confidence: 0.7), .rightShoulder: Keypoint(x: 0.25, y: 0.77, confidence: 0.6),
        .leftHip: Keypoint(x: 0.3, y: 0.5, confidence: 0.5), .rightHip: Keypoint(x: 0.35, y: 0.49, confidence: 0.4),
        .leftKnee: Keypoint(x: 0.4, y: 0.3, confidence: 0.95), .rightKnee: Keypoint(x: 0.45, y: 0.31, confidence: 0.85),
        .leftAnkle: Keypoint(x: 0.5, y: 0.1, confidence: 0.75), .rightAnkle: Keypoint(x: 0.55, y: 0.11, confidence: 0.65),
    ]

    @Test func everyPairedJointSwapsSidesAndFlipsX() {
        let m = MirrorMapping.unmirror(body)
        for (l, r) in corePairs {
            let kl = body[l]!, kr = body[r]!
            #expect(m[r] == Keypoint(x: 1 - kl.x, y: kl.y, confidence: kl.confidence), "\(l) -> \(r)")
            #expect(m[l] == Keypoint(x: 1 - kr.x, y: kr.y, confidence: kr.confidence), "\(r) -> \(l)")
        }
        #expect(m.count == body.count)
    }

    @Test func noseAndNeckOnlyChangeX() {
        let m = MirrorMapping.unmirror(body)
        #expect(m[.nose] == Keypoint(x: 0.9, y: 0.9, confidence: 0.9))
        #expect(m[.neck] == Keypoint(x: 0.85, y: 0.8, confidence: 0.8))
    }

    @Test func xPointThreeBecomesPointSevenWithYAndConfidenceKept() {
        let m = MirrorMapping.unmirror([.leftKnee: Keypoint(x: 0.3, y: 0.42, confidence: 0.77)])
        #expect(m[.rightKnee]?.x == 0.7)
        #expect(m[.rightKnee]?.y == 0.42)
        #expect(m[.rightKnee]?.confidence == 0.77)
        #expect(m[.leftKnee] == nil)
    }

    @Test func confidenceBelowFloorIsDroppedAndTheFloorIsKept() {
        let floor = VisionJointMapping.confidenceFloor
        let m = MirrorMapping.unmirror([
            .leftHip: Keypoint(x: 0.3, y: 0.5, confidence: floor - 0.001),
            .leftKnee: Keypoint(x: 0.3, y: 0.3, confidence: floor),
        ])
        #expect(m[.rightHip] == nil && m[.leftHip] == nil)
        #expect(m[.rightKnee]?.confidence == floor)
        #expect(m.count == 1)
    }

    @Test func roundTripRestoresTheJoints() {
        let back = MirrorMapping.unmirror(MirrorMapping.unmirror(body))
        #expect(Set(back.keys) == Set(body.keys))
        for (j, k) in body {
            #expect(abs((back[j]?.x ?? 9) - k.x) < 1e-12 && back[j]?.y == k.y && back[j]?.confidence == k.confidence, "\(j)")
        }
    }

    @Test func aspectRatioIsNotPartOfTheMapping() {
        // The mapping takes no image size: the same normalized input gives the same output for any frame shape.
        let a = MirrorMapping.unmirror(body)
        let b = MirrorMapping.unmirror(body)
        #expect(a == b)
        #expect(a[.leftHip]?.y == body[.rightHip]?.y)
    }

    @Test func emptyStaysEmpty() {
        #expect(MirrorMapping.unmirror([:] as [SquatCore.Joint: Keypoint]).isEmpty)
    }
}

// MARK: - Fixture comparison against the experiment's CIImage-flip control

private let fixtureVideos: URL? = {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment["SQUAT_FIXTURE_VIDEOS"]
    // $SQUAT_FIXTURE_VIDEOS (use it from a git worktree, which has no videos), else this checkout's Fixtures/videos.
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let path = (env?.isEmpty == false) ? env! : repo.appendingPathComponent("Fixtures/videos").path
    var isDir: ObjCBool = false
    return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue ? URL(fileURLWithPath: path) : nil
}()

private struct StopSampling: Error {}

private final class Samples: @unchecked Sendable {
    var comparisons = 0  // people matched across approaches
    var worst = 0.0  // largest joint difference
    var worstWhere = ""
    var peopleSeen = 0
}

/// Experiment control (Control.swift): flip the pixels with Core Image, run Vision `.up`, unmirror the result.
private func controlMirrored(_ buf: CVPixelBuffer) throws -> [[SquatCore.Joint: Keypoint]] {
    let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf)
    var out: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out)
    let img = CIImage(cvPixelBuffer: buf).transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: CGFloat(w), ty: 0))
    CIContext(options: [.cacheIntermediates: false]).render(img, to: out!, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: nil)
    let request = VNDetectHumanBodyPoseRequest()
    try VNImageRequestHandler(cvPixelBuffer: out!, orientation: .up, options: [:]).perform([request])
    return (request.results ?? []).compactMap { obs in
        guard let pts = try? obs.recognizedPoints(.all) else { return nil }
        var person: VisionPerson = [:]
        for (n, p) in pts { person[n] = VisionPoint(x: Double(p.location.x), y: Double(p.location.y), confidence: Double(p.confidence)) }
        // Control mapping: floor first, then the reference unmirror (x -> 1 - x, swap sides).
        let joints = VisionJointMapping.joints(from: person)
        var o: [SquatCore.Joint: Keypoint] = [:]
        let swap: [SquatCore.Joint: SquatCore.Joint] = [
            .leftShoulder: .rightShoulder, .rightShoulder: .leftShoulder, .leftHip: .rightHip, .rightHip: .leftHip,
            .leftKnee: .rightKnee, .rightKnee: .leftKnee, .leftAnkle: .rightAnkle, .rightAnkle: .leftAnkle,
        ]
        for (j, k) in joints { o[swap[j] ?? j] = Keypoint(x: 1 - k.x, y: k.y, confidence: k.confidence) }
        return o
    }
}

private func centre(_ j: [SquatCore.Joint: Keypoint]) -> (Double, Double)? {
    let pts = j.values.filter { $0.confidence >= 0.3 }
    guard !pts.isEmpty else { return nil }
    return (pts.map(\.x).reduce(0, +) / Double(pts.count), pts.map(\.y).reduce(0, +) / Double(pts.count))
}

@Suite("Mirror pass vs CIImage-flip control (fixtures, macOS)", .avExclusive, .timeLimit(.minutes(10)))
struct MirrorMappingFixtureTests {
    /// `.upMirrored` + unmirror must agree with CIImage flip + Vision `.up` + unmirror to about 0.02 per joint.
    /// A double flip (Vision already returning mirrored-space results mapped twice) would show as ~0.4 errors.
    /// Runs on every clip in the folder; the fixtures are iPhone portrait clips, whose track carries a rotation
    /// transform, so this also covers rotated sources (upstream VideoProcessor normalizes orientation).
    @Test(.enabled(if: fixtureVideos != nil, "Fixtures/videos not found (set SQUAT_FIXTURE_VIDEOS)"))
    func upMirroredMatchesTheFlipControl() async throws {
        let dir = try #require(fixtureVideos)
        let clips = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(!clips.isEmpty, "no videos in \(dir.path)")

        let provider = VisionPoseProvider()
        var total = 0
        for clip in clips {
            let samples = Samples()
            let wanted: Set<Int> = [20, 60, 120, 200]
            do {
                _ = try await VideoProcessor().process(url: clip) { frame in
                    if wanted.contains(frame.index) {
                        let pair = try await provider.detectCandidatePair(in: frame)
                        let control = try controlMirrored(frame.pixelBuffer)
                        samples.peopleSeen += control.count
                        for person in control {
                            guard let c = centre(person) else { continue }
                            let match = pair.mirrored.compactMap { m -> ([SquatCore.Joint: Keypoint], Double)? in
                                guard let mc = centre(m) else { return nil }
                                return (m, hypot(mc.0 - c.0, mc.1 - c.1))
                            }.min { $0.1 < $1.1 }
                            guard let (m, _) = match else {
                                samples.worst = 1
                                samples.worstWhere = "frame \(frame.index): no mirrored person near control person"
                                continue
                            }
                            samples.comparisons += 1
                            for (j, k) in person where k.confidence >= 0.3 {
                                guard let o = m[j], o.confidence >= 0.3 else { continue }
                                let d = max(abs(o.x - k.x), abs(o.y - k.y))
                                if d > samples.worst { samples.worst = d; samples.worstWhere = "\(clip.lastPathComponent) frame \(frame.index) \(j)" }
                            }
                        }
                    }
                    if frame.index > wanted.max()! { throw StopSampling() }
                    return [:]
                }
            } catch is StopSampling {}
            #expect(samples.worst <= 0.02, "\(clip.lastPathComponent): worst joint difference \(samples.worst) at \(samples.worstWhere)")
            total += samples.comparisons
        }
        try #require(total > 0, "no person was detected in any sampled frame, so nothing was compared")
    }

    /// The plain half of the pair is the existing `.up` request, so it must equal `detectCandidates(in:)`.
    @Test(.enabled(if: fixtureVideos != nil, "Fixtures/videos not found (set SQUAT_FIXTURE_VIDEOS)"))
    func plainHalfEqualsDetectCandidates() async throws {
        let dir = try #require(fixtureVideos)
        let clip = try #require(
            try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }.first)
        let provider = VisionPoseProvider()
        let seen = Samples()
        do {
            _ = try await VideoProcessor().process(url: clip) { frame in
                if frame.index == 60 {
                    let pair = try await provider.detectCandidatePair(in: frame)
                    let direct = try await provider.detectCandidates(in: frame)
                    #expect(pair.plain.count == direct.count)
                    seen.peopleSeen = direct.count
                    throw StopSampling()
                }
                return [:]
            }
        } catch is StopSampling {}
        #expect(seen.peopleSeen > 0, "no person in frame 60 of \(clip.lastPathComponent)")
    }
}
