import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 4 (T6): OverlayTimelineBuilder.build(session:) from synthetic CandidateSets (no video, no Vision).
// Expected values are recomputed here from the trace/pose frames with the plain formulas (NOT through the
// SquatCore helpers under construction), so these tests do not depend on T3.

// MARK: - Helpers

private let validConfidence = SquatAnalyzer.Configuration().validConfidence  // 0.3

/// Shoulder-hip-knee-ankle of one side (written out; SkeletonTopology.chain is tested in SquatCore).
private func chain(_ side: Side) -> [Joint] {
    side == .left ? [.leftShoulder, .leftHip, .leftKnee, .leftAnkle] : [.rightShoulder, .rightHip, .rightKnee, .rightAnkle]
}

private func key(_ s: OverlaySegment) -> String { "\(s.from)-\(s.to)" }

/// Segment keys the contract requires for raw keypoints `kps` (both ends >= validConfidence).
private func expectedSegmentKeys(_ kps: [Joint: Keypoint]) -> Set<String> {
    var out = Set<String>()
    for side in [Side.left, .right] {
        let c = chain(side)
        for (a, b) in zip(c, c.dropFirst()) {
            if let ka = kps[a], let kb = kps[b], ka.confidence >= validConfidence, kb.confidence >= validConfidence {
                out.insert("\(a)-\(b)")
            }
        }
    }
    return out
}

private func expectedJoints(_ kps: [Joint: Keypoint]) -> Set<Joint> {
    Set((chain(.left) + chain(.right)).filter { (kps[$0]?.confidence ?? -1) >= validConfidence })
}

private func isValid(_ k: Keypoint?) -> Bool { (k?.confidence ?? -1) >= validConfidence }

private func side(of joint: Joint) -> Side? {
    if chain(.left).contains(joint) { return .left }
    if chain(.right).contains(joint) { return .right }
    return nil
}

private func ready(_ result: OverlayBuildResult, sourceLocation: SourceLocation = #_sourceLocation) throws -> OverlayTimeline {
    guard case .ready(let t) = result else {
        Issue.record("expected .ready, got \(result)", sourceLocation: sourceLocation)
        throw BuildNotReady()
    }
    return t
}

private struct BuildNotReady: Error {}

private func lifter(_ configure: (inout SyntheticLifter) -> Void = { _ in }) -> SyntheticLifter {
    var l = SyntheticLifter()
    configure(&l)
    return l
}

/// Session + built timeline + the reference recomputation.
private func build(
    _ people: [SyntheticLifter], choice: SubjectChoice = .automatic, offset: Double = 0,
    originalStart: Double = 0, sourceLocation: SourceLocation = #_sourceLocation
) throws -> (session: AnalysisSession, timeline: OverlayTimeline, ref: (frames: [PoseFrame], analysis: AnalysisResult, trace: AnalysisTrace)) {
    var config = SquatAnalyzer.Configuration()
    config.topOfKneeOffset = offset
    let session = SyntheticScene.session(SyntheticScene.candidates(people, originalStart: originalStart), choice: choice, configuration: config)
    let ref = SyntheticScene.reference(session)
    try #require(ref.analysis == session.report.analysis, "setup: reference must match the report", sourceLocation: sourceLocation)
    let t = try ready(OverlayTimelineBuilder.build(session: session), sourceLocation: sourceLocation)
    return (session, t, ref)
}

// MARK: - Shape

@Suite("Overlay builder: shape and timing")
struct OverlayBuilderShapeTests {
    @Test func oneFramePerTraceFrameAtAnalysedTimes() throws {
        let (session, t, ref) = try build([lifter { $0.depths = [0.4, -0.2] }], originalStart: 0.25)
        try #require(session.selection.status == .chosen)
        #expect(t.frames.count == session.candidates.times.count)
        #expect(t.frames.map(\.time) == ref.trace.frames.map(\.time))
        #expect(t.frames.map(\.time) == session.candidates.times, "analysed times, not player times")
        #expect(t.timeOffset == 0.25, "offset = candidates.originalStartTime")
        #expect(abs(t.holdTolerance - 0.05) < 1e-9, "30 fps -> 0.05")
        #expect(!t.viewCaveat, "side view: no caveat")
    }

    @Test func phaseAndRepIndexAreCopiedFromTheTrace() throws {
        let (_, t, ref) = try build([lifter { $0.depths = [0.4, 0.3, -0.2] }])
        try #require(t.frames.count == ref.trace.frames.count)
        try #require(ref.analysis.reps.count == 3)
        #expect(t.frames.map(\.phase) == ref.trace.frames.map(\.phase))
        #expect(t.frames.map(\.repIndex) == ref.trace.frames.map(\.repIndex))
        #expect(t.frames.map(\.isHole) == ref.trace.frames.map(\.isHole))
        #expect(Set(t.frames.compactMap(\.repIndex)) == [0, 1, 2])
    }
}

// MARK: - Skeleton

@Suite("Overlay builder: skeleton from raw joints")
struct OverlayBuilderSkeletonTests {
    @Test func segmentsAndJointsAreTheChosenSubjectsRawJointsAtOrAboveValidConfidence() throws {
        let (_, t, ref) = try build([lifter()])
        try #require(t.frames.count == ref.frames.count)
        let sideUsed = try #require(ref.trace.sideUsed)
        var bad: [String] = []
        var drawn = 0
        for (i, f) in t.frames.enumerated() where !ref.trace.frames[i].isHole {
            let kps = ref.frames[i].keypoints
            if Set(f.segments.map(key)) != expectedSegmentKeys(kps) { bad.append("frame \(i) segments \(f.segments.map(key))") }
            if Set(f.joints.map(\.joint)) != expectedJoints(kps) { bad.append("frame \(i) joints \(f.joints.map(\.joint))") }
            for j in f.joints {
                guard let k = kps[j.joint] else { bad.append("frame \(i): \(j.joint) not in raw keypoints"); continue }
                if j.point != NormalizedPoint(x: k.x, y: k.y) { bad.append("frame \(i): \(j.joint) moved") }
                if j.isMeasuredSide != (side(of: j.joint) == sideUsed) { bad.append("frame \(i): \(j.joint) side flag") }
            }
            for s in f.segments {
                guard let ka = kps[s.from], let kb = kps[s.to] else { bad.append("frame \(i): \(key(s)) not raw"); continue }
                if s.a != NormalizedPoint(x: ka.x, y: ka.y) || s.b != NormalizedPoint(x: kb.x, y: kb.y) { bad.append("frame \(i): \(key(s)) ends") }
                if s.isMeasuredSide != (side(of: s.from) == sideUsed) { bad.append("frame \(i): \(key(s)) side flag") }
            }
            if !f.segments.isEmpty { drawn += 1 }
        }
        #expect(drawn > 100, "most frames draw a skeleton, got \(drawn)")
        #expect(bad.isEmpty, "\(bad.count) problems; first: \(bad.prefix(5))")
        // The measured chain is the full prominent chain; the other side is drawn too, not prominent.
        let mid = t.frames[t.frames.count / 2]
        #expect(Set(mid.segments.filter(\.isMeasuredSide).map(key)) == Set(zip(chain(sideUsed), chain(sideUsed).dropFirst()).map { "\($0)-\($1)" }))
        #expect(mid.segments.contains { !$0.isMeasuredSide })
    }

    @Test func confidenceJustBelowValidRemovesThatJointsSegmentsAndExactlyValidKeepsThem() throws {
        // Lower one knee of the NON-measured side (so no measurement changes and no hole appears).
        let base = try build([lifter()])
        let other: Side = try #require(base.ref.trace.sideUsed) == .left ? .right : .left
        let knee: Joint = other == .left ? .leftKnee : .rightKnee
        let (shoulder, hip, ankle) = (chain(other)[0], chain(other)[1], chain(other)[3])
        for (conf, kept) in [(0.29, false), (0.3, true)] {
            let (_, t, ref) = try build([lifter { $0.dropouts = [.init(joints: [knee], range: 2.0...2.5, confidence: conf)] }])
            let idx = t.frames.indices.filter { (2.0...2.5).contains(t.frames[$0].time) && !ref.trace.frames[$0].isHole }
            try #require(idx.count >= 10)
            for i in idx {
                let keys = Set(t.frames[i].segments.map(key))
                #expect(keys.contains("\(hip)-\(knee)") == kept && keys.contains("\(knee)-\(ankle)") == kept,
                        "conf \(conf) frame \(i): \(keys)")
                #expect(keys.contains("\(shoulder)-\(hip)"), "the rest of the chain stays (conf \(conf), frame \(i))")
                #expect(t.frames[i].joints.contains { $0.joint == knee } == kept)
            }
        }
    }

    @Test func framesWithoutADetectionHaveNoSkeletonAndNoLines() throws {
        // Absent for 0.1 s: interpolated, so NOT holes, but nothing raw to draw.
        let (_, t, ref) = try build([lifter { $0.absent = [2.0...2.1] }])
        let idx = ref.frames.indices.filter { ref.frames[$0].keypoints.isEmpty }
        try #require(idx.count >= 2)
        for i in idx {
            let f = t.frames[i]
            #expect(!f.hasDetection && f.segments.isEmpty && f.joints.isEmpty, "frame \(i)")
            #expect(f.kneeLineY == nil && f.hipLineY == nil, "frame \(i): no raw hip/knee -> no lines")
        }
        #expect(idx.contains { !ref.trace.frames[$0].isHole }, "setup: some no-detection frames are not holes")
        #expect(t.frames.filter(\.hasDetection).count == ref.frames.count - idx.count)
    }

    @Test func holeFramesHaveNoSkeletonAndNoLinesEvenWithADetection() throws {
        // Ankles missing for 0.6 s: the person is detected, but the frames are holes after interpolation.
        let (_, t, ref) = try build([lifter { $0.dropouts = [.init(joints: [.leftAnkle, .rightAnkle], range: 1.8...2.4)] }])
        let holes = ref.trace.frames.indices.filter { ref.trace.frames[$0].isHole }
        try #require(holes.count >= 5)
        for i in holes {
            let f = t.frames[i]
            #expect(f.isHole, "frame \(i)")
            #expect(f.hasDetection, "frame \(i): the person is still detected")
            #expect(f.segments.isEmpty && f.joints.isEmpty, "frame \(i): hole draws no skeleton")
            #expect(f.kneeLineY == nil && f.hipLineY == nil, "frame \(i): hole draws no lines")
        }
    }

    @Test func longAbsenceIsAHoleWithoutDetection() throws {
        let (_, t, ref) = try build([lifter { $0.absent = [1.8...2.5] }])
        let holes = ref.trace.frames.indices.filter { ref.trace.frames[$0].isHole }
        try #require(holes.count >= 10)
        for i in holes { #expect(t.frames[i].isHole && !t.frames[i].hasDetection && t.frames[i].segments.isEmpty, "frame \(i)") }
    }

    @Test func interpolatedNonHoleFrameWithRawMeasuredKneeMissingHasNoLinesAndNoKneeJoint() throws {
        // The right side is reported at 0.6 for the whole clip so the analyser keeps measuring the left side
        // (dropping the measured knee alone flips the side choice).
        let knee = Joint.leftKnee
        let (_, t, ref) = try build([lifter {
            $0.dropouts = [.init(joints: Set(chain(.right)), range: 0...100, confidence: 0.6),
                           .init(joints: [knee], range: 2.0...2.1)]
        }])
        try #require(ref.trace.sideUsed == .left, "setup: the left side is measured")
        let idx = ref.frames.indices.filter { ref.frames[$0].keypoints[knee] == nil }
        try #require(idx.count >= 2)
        try #require(idx.allSatisfy { !ref.trace.frames[$0].isHole && ref.trace.frames[$0].smoothedKneeY != nil },
                     "setup: interpolated (not hole) frames with a smoothed knee")
        for i in idx {
            let f = t.frames[i]
            #expect(f.kneeLineY == nil && f.hipLineY == nil, "frame \(i): raw knee missing -> no lines")
            #expect(!f.joints.contains { $0.joint == knee }, "frame \(i): no interpolated knee dot")
            #expect(!f.segments.contains { $0.from == knee || $0.to == knee }, "frame \(i)")
            #expect(f.hasDetection && !f.segments.isEmpty, "frame \(i): the rest of the skeleton is drawn")
        }
    }

    /// Weak-but-PRESENT measured-side joint: FrameTrace keeps the raw keypoint verbatim even below
    /// validConfidence, so the line rule must check the confidence, not just presence.
    @Test(arguments: [Joint.leftKnee, .leftHip])
    func presentButWeakMeasuredJointDrawsNoLinesAndExactlyValidDoes(joint: Joint) throws {
        let range = 2.0...2.1
        for (conf, kept) in [(0.29, false), (0.30, true)] {
            // Right side at 0.6 for the whole clip keeps the left side measured (see the test above).
            let (_, t, ref) = try build([lifter {
                $0.dropouts = [.init(joints: Set(chain(.right)), range: 0...100, confidence: 0.6),
                               .init(joints: [joint], range: range, confidence: conf)]
            }])
            try #require(ref.trace.sideUsed == .left, "setup: the left side is measured (conf \(conf))")
            let idx = ref.frames.indices.filter { range.contains(ref.frames[$0].time) }
            try #require(idx.count >= 2)
            let traced: (FrameTrace) -> Keypoint? = { joint == .leftKnee ? $0.knee : $0.hip }
            try #require(idx.allSatisfy { i in
                let f = ref.trace.frames[i]
                return !f.isHole && f.smoothedKneeY != nil && f.smoothedHipY != nil
                    && traced(f)?.confidence == conf && ref.frames[i].keypoints[joint]?.confidence == conf
            }, "setup (conf \(conf)): non-hole frames whose trace keeps the raw joint at \(conf)")
            for i in idx {
                let f = t.frames[i]
                if kept {
                    let tf = ref.trace.frames[i]
                    #expect(f.kneeLineY.map { abs($0 - (tf.smoothedKneeY ?? .nan)) < 1e-12 } == true, "conf \(conf) frame \(i): knee line")
                    #expect(f.hipLineY == tf.smoothedHipY, "conf \(conf) frame \(i): hip line")
                } else {
                    #expect(f.kneeLineY == nil, "conf \(conf) frame \(i): weak \(joint) -> no knee line")
                    #expect(f.hipLineY == nil, "conf \(conf) frame \(i): weak \(joint) -> no hip line")
                }
                #expect(f.joints.contains { $0.joint == joint } == kept, "conf \(conf) frame \(i): \(joint) dot")
                #expect(f.segments.contains { $0.from == joint || $0.to == joint } == kept, "conf \(conf) frame \(i): \(joint) segments")
                #expect(f.hasDetection && !f.segments.isEmpty, "conf \(conf) frame \(i): the rest of the skeleton is drawn")
            }
        }
    }
}

// MARK: - Lines

@Suite("Overlay builder: knee and hip lines")
struct OverlayBuilderLineTests {
    /// Frames where the contract draws lines, and the expected values (plain formulas).
    private func expectedLines(_ ref: (frames: [PoseFrame], analysis: AnalysisResult, trace: AnalysisTrace), offset: Double)
        -> [Int: (knee: Double, hip: Double)] {
        var out: [Int: (knee: Double, hip: Double)] = [:]
        for (i, f) in ref.trace.frames.enumerated() where !f.isHole && isValid(f.hip) && isValid(f.knee) {
            guard let k = f.smoothedKneeY, let h = f.smoothedHipY else { continue }
            out[i] = (k + offset * ref.trace.thighLength, h)
        }
        return out
    }

    @Test(arguments: [0.0, 0.1])
    func linesEqualTheDepthLineAndSmoothedHip(offset: Double) throws {
        let (_, t, ref) = try build([lifter { $0.depths = [0.4, -0.2]; $0.dropouts = [.init(joints: [.leftAnkle, .rightAnkle], range: 1.8...2.4)] }], offset: offset)
        let want = expectedLines(ref, offset: offset)
        try #require(want.count > 100)
        let hasHole = ref.trace.frames.contains { $0.isHole }
        try #require(hasHole)
        var bad: [String] = []
        for (i, f) in t.frames.enumerated() {
            if let w = want[i] {
                if f.kneeLineY.map({ abs($0 - w.knee) < 1e-12 }) != true { bad.append("frame \(i) knee \(String(describing: f.kneeLineY)) != \(w.knee)") }
                if f.hipLineY.map({ abs($0 - w.hip) < 1e-12 }) != true { bad.append("frame \(i) hip \(String(describing: f.hipLineY)) != \(w.hip)") }
            } else if f.kneeLineY != nil || f.hipLineY != nil {
                bad.append("frame \(i) must draw no lines")
            }
        }
        #expect(bad.isEmpty, "offset \(offset): \(bad.count) problems; first: \(bad.prefix(5))")
    }

    @Test func topOfKneeOffsetShiftsTheKneeLineOnly() throws {
        let a = try build([lifter()], offset: 0)
        let b = try build([lifter()], offset: 0.1)
        try #require(a.timeline.frames.count == b.timeline.frames.count)
        let thigh = a.ref.trace.thighLength
        try #require(thigh > 0 && thigh == b.ref.trace.thighLength)
        var checked = 0
        var bad: [Int] = []
        for i in a.timeline.frames.indices {
            guard let k0 = a.timeline.frames[i].kneeLineY, let k1 = b.timeline.frames[i].kneeLineY else { continue }
            checked += 1
            if abs((k1 - k0) - 0.1 * thigh) > 1e-12 { bad.append(i) }
            if a.timeline.frames[i].hipLineY != b.timeline.frames[i].hipLineY { bad.append(i) }
        }
        #expect(checked > 100)
        #expect(bad.isEmpty, "frames: \(bad.prefix(10))")
    }

    @Test func frontViewDrawsTheLinesWithTheSameRulesAndKeepsRealMarkerKinds() throws {
        let (session, t, ref) = try build([lifter { $0.lateral = 1.2; $0.forward = 0.7 }])
        try #require(session.report.analysis.warnings.contains(.frontViewSuspected), "setup: front-on synthetic view")
        #expect(t.viewCaveat, "front view: caveat flag set")
        #expect(t.frames.filter { !$0.segments.isEmpty }.count > 100, "skeleton still drawn")

        // Same line rule as a side view: not a hole, raw measured hip and knee >= validConfidence.
        var want: [Int: (knee: Double, hip: Double)] = [:]
        for (i, f) in ref.trace.frames.enumerated() where !f.isHole && isValid(f.hip) && isValid(f.knee) {
            guard let k = f.smoothedKneeY, let h = f.smoothedHipY else { continue }
            want[i] = (k, h)  // topOfKneeOffset 0
        }
        try #require(want.count > 100, "setup: the front-on clip has measurable frames")
        var bad: [String] = []
        for (i, f) in t.frames.enumerated() {
            if let w = want[i] {
                if f.kneeLineY.map({ abs($0 - w.knee) < 1e-12 }) != true { bad.append("frame \(i) knee \(String(describing: f.kneeLineY)) != \(w.knee)") }
                if f.hipLineY.map({ abs($0 - w.hip) < 1e-12 }) != true { bad.append("frame \(i) hip \(String(describing: f.hipLineY)) != \(w.hip)") }
            } else if f.kneeLineY != nil || f.hipLineY != nil {
                bad.append("frame \(i) must draw no lines")
            }
        }
        #expect(bad.isEmpty, "\(bad.count) problems; first: \(bad.prefix(5))")

        let reps = session.report.analysis.reps
        try #require(!reps.isEmpty && t.markers.count == reps.count)
        for (m, rep) in zip(t.markers, reps) {
            let kind: RepMarker.Kind = switch rep.verdict { case .pass: .depthMet; case .fail: .aboveParallel; case .uncertain: .couldntTell }
            #expect(m.kind == kind, "rep \(m.repNumber): the real verdict kind")
        }
    }

    @Test func frontViewHoleFramesStillDrawNothingButTheChipData() throws {
        let (session, t, ref) = try build([lifter {
            $0.lateral = 1.2; $0.forward = 0.7
            $0.dropouts = [.init(joints: [.leftAnkle, .rightAnkle], range: 1.8...2.4)]
        }])
        try #require(session.report.analysis.warnings.contains(.frontViewSuspected), "setup: front-on synthetic view")
        let holes = ref.trace.frames.indices.filter { ref.trace.frames[$0].isHole }
        try #require(!holes.isEmpty, "setup: the dropout makes hole frames")
        for i in holes {
            let f = t.frames[i]
            #expect(f.isHole && f.segments.isEmpty && f.joints.isEmpty && f.kneeLineY == nil && f.hipLineY == nil, "frame \(i)")
        }
    }
}

// MARK: - Subject

@Suite("Overlay builder: subject choice")
struct OverlayBuilderSubjectTests {
    static let lifterAt = 0.3, bystanderAt = 0.75

    static var scene: [SyntheticLifter] {
        [lifter { $0.cx = lifterAt }, lifter { $0.cx = bystanderAt; $0.stationary = true }]
    }

    /// Mean x of every drawn joint.
    private func meanX(_ t: OverlayTimeline) -> Double? {
        let xs = t.frames.flatMap { $0.joints.map(\.point.x) }
        return xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
    }

    @Test func automaticDrawsOnlyTheChosenLifter() throws {
        let (session, t, _) = try build(Self.scene)
        try #require(session.selection.status == .chosen && session.report.analysis.reps.count == 1)
        let x = try #require(meanX(t))
        #expect(abs(x - Self.lifterAt) < 0.12, "mean joint x \(x)")
        #expect(!t.frames.flatMap(\.joints).contains { $0.point.x > 0.6 }, "no bystander joints")
    }

    @Test func trackOverrideDrawsThatTrack() throws {
        let auto = try build(Self.scene)
        let bystander = try #require(auto.session.selection.tracks.first { track in
            track.id != auto.session.selection.autoChoice
                && (track.detections.values.first?.joints[.leftHip]?.x ?? 0) > 0.6
        })
        let (session, t, ref) = try build(Self.scene, choice: .track(bystander.id))
        #expect(session.choice == .track(bystander.id))
        let x = try #require(meanX(t))
        #expect(abs(x - Self.bystanderAt) < 0.12, "mean joint x \(x)")
        #expect(!t.frames.flatMap(\.joints).contains { $0.point.x < 0.5 }, "no lifter joints")
        for (i, f) in t.frames.enumerated() where !ref.trace.frames[i].isHole {
            #expect(Set(f.joints.map(\.joint)) == expectedJoints(ref.frames[i].keypoints), "frame \(i)")
        }
        #expect(t.markers.isEmpty, "the bystander has no reps")
    }

    @Test func ambiguousSceneDrawsNothing() throws {
        let (session, t, _) = try build([lifter { $0.cx = 0.3 }, lifter { $0.cx = 0.75 }])
        try #require(session.selection.status == .ambiguous, "setup: two equal squatters are ambiguous")
        #expect(t.frames.count == session.candidates.times.count, "frames still exist for lookups")
        #expect(t.frames.allSatisfy { !$0.hasDetection && $0.segments.isEmpty && $0.joints.isEmpty && $0.kneeLineY == nil && $0.hipLineY == nil })
        #expect(t.markers.isEmpty)
    }

    @Test func noSubjectDrawsNothing() throws {
        let (session, t, _) = try build([lifter { $0.absent = [0...100] }])
        try #require(session.selection.status == .none)
        #expect(t.frames.count == session.candidates.times.count)
        #expect(t.frames.allSatisfy { !$0.hasDetection && $0.segments.isEmpty && $0.joints.isEmpty && $0.kneeLineY == nil })
        #expect(t.markers.isEmpty)
    }
}

// MARK: - Markers

@Suite("Overlay builder: markers")
struct OverlayBuilderMarkerTests {
    @Test(arguments: [0.0, 0.25])
    func markersUseTheReportBottomAndTheTraceSpanOnThePlayerTimeline(originalStart: Double) throws {
        let (session, t, ref) = try build([lifter { $0.depths = [0.4, -0.3, 0.02] }], originalStart: originalStart)
        let reps = session.report.analysis.reps
        try #require(reps.count == 3)
        try #require(t.markers.count == 3)
        for (k, rep) in reps.enumerated() {
            let m = t.markers[k]
            #expect(m.repNumber == k + 1)
            #expect(m.bottomTime == rep.bottomTime + originalStart, "rep \(k + 1): the REPORT's bottom + offset")
            let first = try #require(ref.trace.frames.firstIndex { $0.repIndex == k })
            let last = try #require(ref.trace.frames.lastIndex { $0.repIndex == k })
            #expect(m.startTime == ref.trace.frames[first].time + originalStart, "rep \(k + 1) start")
            #expect(m.endTime == ref.trace.frames[last].time + originalStart, "rep \(k + 1) end")
            let want: RepMarker.Kind = switch rep.verdict { case .pass: .depthMet; case .fail: .aboveParallel; case .uncertain: .couldntTell }
            #expect(m.kind == want, "rep \(k + 1)")
        }
        #expect(Set(t.markers.map(\.kind)).isSuperset(of: [.depthMet, .aboveParallel]), "setup covers pass and fail")
    }

    @Test func noRepsNoMarkers() throws {
        let (session, t, _) = try build([lifter { $0.stationary = true }])
        try #require(session.report.analysis.reps.isEmpty)
        #expect(t.markers.isEmpty)
        #expect(t.frames.contains { !$0.segments.isEmpty }, "the skeleton is still drawn")
    }
}

// MARK: - Trimmed frames (T3)

/// Two sets with a long rest, so the analyser trims the lead-in, the rest and the tail (`FrameTrace.isTrimmed`).
private func trimmedScene() throws -> (session: AnalysisSession, timeline: OverlayTimeline, ref: (frames: [PoseFrame], analysis: AnalysisResult, trace: AnalysisTrace)) {
    let r = try build([lifter { $0.depths = [0.4, 0.4]; $0.rest = 10; $0.holdBefore = 5; $0.holdAfter = 5 }], originalStart: 0.5)
    try #require(r.ref.trace.frames.contains { $0.isTrimmed }, "setup: the trace has trimmed frames")
    try #require(r.ref.trace.frames.contains { !$0.isTrimmed })
    return (r.session, r.timeline, r.ref)
}

@Suite("Overlay builder: trimmed frames (T3)")
struct OverlayBuilderTrimmedTests {
    @Test func trimmedFramesAreFlaggedAndEmptyWhileTheRawKeypointsStillCountAsDetection() throws {
        let (_, t, ref) = try trimmedScene()
        try #require(t.frames.count == ref.trace.frames.count)
        var checked = 0
        for (i, f) in ref.trace.frames.enumerated() where f.isTrimmed {
            let o = t.frames[i]
            #expect(o.isTrimmed, "frame \(i)")
            #expect(o.segments.isEmpty, "frame \(i): no skeleton on a trimmed frame")
            #expect(o.joints.isEmpty, "frame \(i)")
            #expect(o.kneeLineY == nil && o.hipLineY == nil, "frame \(i): no lines, even though raw hip and knee pass validConfidence")
            #expect(!o.isHole, "frame \(i): trimmed is not a hole (the 'No measurement' chip stays for holes)")
            #expect(o.hasDetection, "frame \(i): hasDetection still reflects the raw keypoints")
            #expect(o.time == f.time)
            checked += 1
        }
        #expect(checked > 10)
    }

    @Test func untrimmedFramesAreUnchanged() throws {
        let (_, t, ref) = try trimmedScene()
        var drew = 0
        for (i, f) in ref.trace.frames.enumerated() where !f.isTrimmed {
            let o = t.frames[i]
            #expect(!o.isTrimmed, "frame \(i)")
            let kps = ref.frames[i].keypoints
            #expect(Set(o.segments.map(key)) == expectedSegmentKeys(kps), "frame \(i)")
            #expect(Set(o.joints.map(\.joint)) == expectedJoints(kps), "frame \(i)")
            #expect(o.phase == f.phase)
            #expect(o.repIndex == f.repIndex)
            if !o.segments.isEmpty { drew += 1 }
        }
        #expect(drew > 100, "the analysed frames still draw the skeleton")
        #expect(t.frames.contains { $0.kneeLineY != nil && $0.hipLineY != nil }, "and the lines")
    }

    @Test func trimmingDoesNotChangeMarkersOrTimes() throws {
        let (session, t, ref) = try trimmedScene()
        #expect(t.frames.map(\.time) == session.candidates.times)
        #expect(t.markers.count == 2)
        #expect(t.timeOffset == 0.5)
        _ = ref
    }

    @Test func aClipWithoutTrimmedFramesHasNoTrimmedOverlayFrames() throws {
        let (_, t, ref) = try build([lifter { $0.stationary = true; $0.holdBefore = 1 }])
        try #require(!ref.trace.frames.contains { $0.isTrimmed }, "setup: nothing trimmed")
        #expect(!t.frames.contains { $0.isTrimmed })
    }

    @Test func ambiguousSubjectFramesAreNotTrimmed() throws {
        let set = SyntheticScene.candidates([lifter { $0.cx = 0.3 }, lifter { $0.cx = 0.7 }])
        let session = SyntheticScene.session(set)
        try #require(session.selection.status == .ambiguous)
        let t = try ready(OverlayTimelineBuilder.build(session: session))
        #expect(!t.frames.contains { $0.isTrimmed })
    }

    @Test func theOverlayFrameDefaultsToNotTrimmed() {
        #expect(!OverlayFrame(time: 0).isTrimmed)
        #expect(OverlayFrame(time: 0, isTrimmed: true).isTrimmed)
    }
}

// MARK: - Mismatch

@Suite("Overlay builder: mismatch")
struct OverlayBuilderMismatchTests {
    static func base() -> AnalysisSession {
        SyntheticScene.session(SyntheticScene.candidates([lifter { $0.depths = [0.4, -0.3] }]))
    }

    @Test func consistentSessionIsReady() {
        let r = OverlayTimelineBuilder.build(session: Self.base())
        guard case .ready = r else { Issue.record("expected .ready, got \(r)"); return }
    }

    @Test func alteredVerdictIsAMismatch() throws {
        var s = Self.base()
        try #require(!s.report.analysis.reps.isEmpty)
        s.report.analysis.reps[0].verdict = s.report.analysis.reps[0].verdict == .pass ? .fail : .pass
        #expect(OverlayTimelineBuilder.build(session: s) == .mismatch)
    }

    @Test func extraOrMissingRepIsAMismatch() throws {
        var extra = Self.base()
        try #require(!extra.report.analysis.reps.isEmpty)
        extra.report.analysis.reps.append(Fixtures.rep())
        #expect(OverlayTimelineBuilder.build(session: extra) == .mismatch)
        var missing = Self.base()
        missing.report.analysis.reps.removeLast()
        #expect(OverlayTimelineBuilder.build(session: missing) == .mismatch)
    }

    @Test func changedWarningsOrSideIsAMismatch() {
        var w = Self.base()
        w.report.analysis.warnings.append(.lowOverallConfidence)
        #expect(OverlayTimelineBuilder.build(session: w) == .mismatch)
        var side = Self.base()
        side.report.analysis.sideUsed = side.report.analysis.sideUsed == .left ? .right : .left
        #expect(OverlayTimelineBuilder.build(session: side) == .mismatch)
    }

    @Test func configurationThatChangesTheAnalysisIsAMismatch() {
        // The report was computed with the default configuration; a session claiming another one must not
        // silently draw a different analysis.
        var s = Self.base()
        s.analyzerConfiguration.topOfKneeOffset = 0.5
        #expect(OverlayTimelineBuilder.build(session: s) == .mismatch)
    }

    @Test func traceTimesThatDifferFromCandidateTimesAreAMismatch() throws {
        // A duplicated timestamp: the analyzer de-duplicates, so the trace has one frame fewer than the
        // candidate times even though the analysis may be identical.
        var set = SyntheticScene.candidates([lifter()])
        try #require(set.times.count > 40)
        set.times[20] = set.times[19]
        let s = SyntheticScene.session(set)
        let ref = SyntheticScene.reference(s)
        try #require(ref.trace.frames.count != set.times.count, "setup: trace de-duplicated")
        #expect(OverlayTimelineBuilder.build(session: s) == .mismatch)
    }
}

// MARK: - Concurrency

@Suite("Overlay builder: off the main actor", .timeLimit(.minutes(1)))
struct OverlayBuilderConcurrencyTests {
    @Test func buildsInADetachedTaskAndIsDeterministic() async throws {
        let session = SyntheticScene.session(SyntheticScene.candidates([lifter()]))
        // Calling it synchronously inside Task.detached only compiles if build(session:) is nonisolated.
        let detached = await Task.detached { OverlayTimelineBuilder.build(session: session) }.value
        let again = OverlayTimelineBuilder.build(session: session)
        #expect(detached == again)
        _ = try ready(detached)
    }
}
