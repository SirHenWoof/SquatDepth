import Foundation
import SquatCore

// Pure person-track linking (stage 1 -> 2). No Vision / CoreVideo imports.

/// Identifier of a linked person track within one `SubjectSelection`.
public typealias TrackID = Int

/// One person as detected in one frame (exactly the joints Vision reported, never interpolated).
public struct PersonDetection: Sendable, Equatable {
    public var joints: [SquatCore.Joint: Keypoint]

    public init(joints: [SquatCore.Joint: Keypoint]) {
        self.joints = joints
    }

    /// The tracking anchor of this detection in Vision-normalized coordinates (origin bottom-left, y up):
    /// the mean of the hips, else the knees, else the shoulders/neck, else the ankles (first group with any
    /// joint present). nil when none of those joints is present. Same rule the tracker links people with;
    /// values are not validated (a non-finite joint gives a non-finite anchor).
    public var anchor: (x: Double, y: Double)? {
        SubjectTracking.anchor(of: joints).map { ($0.x, $0.y) }
    }
}

/// Which Vision pass produced a `CandidateSet`'s `candidates` (mirror pass). `.mirrored` candidates are
/// already mapped back to the original image (`MirrorMapping`), so everything downstream is unchanged.
public enum DetectionPass: Sendable, Equatable {
    case plain
    case mirrored
}

/// Pixel-free result of stage 1: every candidate person per kept frame, plus timing and aspect.
public struct CandidateSet: Sendable, Equatable {
    /// Normalized frame times (one per kept frame; index i == video frame index i).
    public var times: [TimeInterval]
    /// `candidates[i]` = everybody detected in frame i (arbitrary order).
    public var candidates: [[PersonDetection]]
    /// width / height of the delivered frames.
    public var imageAspectRatio: Double
    /// Source-file PTS of the first kept frame (diagnostics).
    public var originalStartTime: TimeInterval
    /// The pass `candidates` came from: `PassChooser` picks it once per clip in `PosePipeline.detectCandidates`;
    /// stored by `CandidateSetCodec` (v1 data reads as `.plain`). Tracking, scoring and the picker only ever see
    /// `candidates`, whichever pass that is.
    public var pass: DetectionPass
    /// The plain pass's detections per frame (same indexing as `times`, which both passes share); non-nil only
    /// when `pass == .mirrored`. Companion used to confirm mirrored fails (`PlainShadow`, `PlainConfirmation`
    /// in `PosePipeline.analyze(frames:set:analyzer:)`); never linked into tracks. A mirrored set without a
    /// companion is valid and confirms no fail (every mirrored `.fail` becomes `.uncertain`).
    public var plainCandidates: [[PersonDetection]]?

    public init(
        times: [TimeInterval], candidates: [[PersonDetection]],
        imageAspectRatio: Double, originalStartTime: TimeInterval = 0,
        pass: DetectionPass = .plain, plainCandidates: [[PersonDetection]]? = nil
    ) {
        self.times = times
        self.candidates = candidates
        self.imageAspectRatio = imageAspectRatio
        self.originalStartTime = originalStartTime
        self.pass = pass
        self.plainCandidates = plainCandidates
    }
}

/// Axis-aligned box in Vision-normalized coordinates (origin bottom-left, y up).
public struct NormalizedBox: Sendable, Equatable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }
}

/// Per-frame boxes of one track.
public struct TrackBox: Sendable, Equatable {
    /// Whole-person box over every joint of the detection (debug overlay).
    public var person: NormalizedBox
    /// Box over hips/knees/ankles present; nil when the detection has none of them.
    public var lowerBody: NormalizedBox?

    public init(person: NormalizedBox, lowerBody: NormalizedBox?) {
        self.person = person
        self.lowerBody = lowerBody
    }
}

/// One person followed through the clip. At most one detection per frame.
public struct SubjectTrack: Sendable, Equatable {
    public var id: TrackID
    /// Detection per frame index (frames without an entry are gaps).
    public var detections: [Int: PersonDetection]
    /// Boxes per frame index; same keys as `detections`.
    public var boxes: [Int: TrackBox]

    public init(id: TrackID, detections: [Int: PersonDetection], boxes: [Int: TrackBox]) {
        self.id = id
        self.detections = detections
        self.boxes = boxes
    }

    /// Frame indices with a detection, ascending.
    public var frameIndices: [Int] { detections.keys.sorted() }
}

/// What to analyze. `.point` is the persisted user override (stage 3 / approach C).
public enum SubjectChoice: Sendable, Equatable {
    case automatic
    case track(TrackID)
    /// Normalized image point (Vision convention, y up) on the lifter in frame `frameIndex`.
    case point(x: Double, y: Double, frameIndex: Int)
}

public enum SubjectTracking {
    /// Tunable linking parameters. Distances are in "body scales" (diagonal of the person box, floored)
    /// so the gates adapt to how big the person is; all lengths are aspect-corrected (image-height units).
    public struct Config: Sendable, Equatable {
        /// Only the top-N candidates by box size are linked per frame.
        public var maxCandidatesPerFrame = 8
        /// Tracks survive gaps up to this long (seconds) before stitching is needed.
        public var maxGapSeconds = 1.0
        /// Gate for a frame-to-frame link: allowed distance = scale * (gateBase + gateSpeed * dt).
        /// Time-based (not per frame) so variable frame rate cannot loosen or tighten it.
        public var gateBase = 0.3
        public var gateSpeed = 1.5
        /// Gate for stitching across long gaps; position must nearly agree because the person was unseen.
        public var stitchBase = 0.4
        public var stitchSpeed = 0.25
        /// dt beyond this adds no more allowance when stitching (a person gone for 1 min is not 60x further).
        public var stitchMaxAllowanceSeconds = 5.0
        /// Stitching only joins tracklets whose body scales agree within this ratio.
        public var stitchScaleRatio = 1.6
        /// Quadratic stitching is limited to the longest N tracklets (others stay separate tracks).
        public var maxStitchTracklets = 200
        public init() {}
    }

    /// Links the candidates of every frame into tracks. Result must not depend on candidate order:
    /// candidates are put in a canonical total order first, assignment is a deterministic global
    /// optimum, and track ids are assigned after sorting tracks by (first frame, first position).
    public static func link(_ set: CandidateSet, config: Config = Config()) -> [SubjectTrack] {
        let aspect = set.imageAspectRatio > 0 && set.imageAspectRatio.isFinite ? set.imageAspectRatio : 1
        var works: [Work] = []
        for f in 0..<set.candidates.count {
            let time = f < set.times.count ? set.times[f] : Double(f) / 30
            let people = prepare(set.candidates[f], aspect: aspect, cap: config.maxCandidatesPerFrame)
            if people.isEmpty { continue }
            let active = works.indices.filter { time - works[$0].lastTime <= config.maxGapSeconds + 1e-9 }
            var taken = Set<Int>()  // person indices already assigned
            if !active.isEmpty {
                let costs: [[Double?]] = people.map { p in
                    active.map { cost(works[$0], p, dt: time - works[$0].lastTime, config: config) }
                }
                for (i, col) in assign(costs) {
                    works[active[col]].append(people[i], frame: f, time: time)
                    taken.insert(i)
                }
            }
            for (i, p) in people.enumerated() where !taken.contains(i) {
                works.append(Work(first: p, frame: f, time: time))  // unmatched starts a new track
            }
        }
        let merged = stitch(works, set: set, config: config)
        return finalize(merged)
    }

    // MARK: Per-detection features

    enum AnchorKind: Int { case hips = 0, knees, shoulders, ankles }

    struct Prepared {
        var det: PersonDetection
        /// Aspect-corrected anchor (x * aspect, y).
        var ax: Double
        var ay: Double
        var kind: AnchorKind
        var aspect: Double
        var scale: Double
        var size: Double
        /// +1 / -1 by hip left-right order, 0 when unknown.
        var hipSign: Int
        var key: [Double]
    }

    private static let groups: [(AnchorKind, [SquatCore.Joint])] = [
        (.hips, [.leftHip, .rightHip]), (.knees, [.leftKnee, .rightKnee]),
        (.shoulders, [.leftShoulder, .rightShoulder, .neck]), (.ankles, [.leftAnkle, .rightAnkle]),
    ]
    static let lowerJoints: [SquatCore.Joint] = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]

    /// Anchor priority from the plan: hips, then knees, then shoulders/neck, then ankles.
    static func anchor(of joints: [SquatCore.Joint: Keypoint]) -> (x: Double, y: Double, kind: AnchorKind)? {
        for (kind, group) in groups {
            let pts = group.compactMap { joints[$0] }
            if pts.isEmpty { continue }
            let n = Double(pts.count)
            return (pts.reduce(0) { $0 + $1.x } / n, pts.reduce(0) { $0 + $1.y } / n, kind)
        }
        return nil
    }

    static func bounds(_ pts: [Keypoint]) -> NormalizedBox? {
        guard let f = pts.first else { return nil }
        var b = NormalizedBox(minX: f.x, minY: f.y, maxX: f.x, maxY: f.y)
        for p in pts {
            b.minX = min(b.minX, p.x); b.maxX = max(b.maxX, p.x)
            b.minY = min(b.minY, p.y); b.maxY = max(b.maxY, p.y)
        }
        return b
    }

    private static func prepare(_ raw: [PersonDetection], aspect: Double, cap: Int) -> [Prepared] {
        var list: [Prepared] = []
        for det in raw {
            let pts = Array(det.joints.values)
            guard pts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
                  let a = anchor(of: det.joints), let box = bounds(pts) else { continue }
            let w = (box.maxX - box.minX) * aspect, h = box.maxY - box.minY
            let diag = (w * w + h * h).squareRoot()
            var sign = 0
            if let l = det.joints[.leftHip], let r = det.joints[.rightHip], l.x != r.x { sign = l.x > r.x ? 1 : -1 }
            var key: [Double] = []
            for j in SquatCore.Joint.allCases {
                if let k = det.joints[j] { key += [1, k.x, k.y, k.confidence] } else { key += [0, 0, 0, 0] }
            }
            list.append(Prepared(
                det: det, ax: a.x * aspect, ay: a.y, kind: a.kind, aspect: aspect,
                scale: max(diag, minScale), size: w * h + 1e-6 * diag, hipSign: sign, key: key))
        }
        // Canonical total order (content only) so that nothing downstream sees the input order.
        list.sort { lexLess($0.key, $1.key) }
        // Cap by body size, largest first; the index tie-break keeps this deterministic and stable.
        let ranked = list.indices.sorted { a, b in
            list[a].size != list[b].size ? list[a].size > list[b].size : a < b
        }
        let keep = Set(ranked.prefix(max(cap, 1)))
        return list.indices.filter { keep.contains($0) }.map { list[$0] }
    }

    /// Floor on a person's scale so ankle-only or tiny detections do not get a vanishing gate.
    static let minScale = 0.2

    static func lexLess(_ a: [Double], _ b: [Double]) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x < y }
        return a.count < b.count
    }

    // MARK: Track state

    struct Work {
        var frames: [Int]
        var prepared: [Prepared]
        var firstTime: Double
        var lastTime: Double
        var scale: Double
        var sign: Int

        init(first p: Prepared, frame: Int, time: Double) {
            frames = [frame]; prepared = [p]; firstTime = time; lastTime = time
            scale = p.scale; sign = p.hipSign
        }

        var last: Prepared { prepared[prepared.count - 1] }

        mutating func append(_ p: Prepared, frame: Int, time: Double) {
            frames.append(frame); prepared.append(p); lastTime = time
            // A poorer detection (missing joints => smaller box) must not shrink the gate.
            scale = p.scale >= 0.7 * scale ? 0.8 * scale + 0.2 * p.scale : scale
            if p.hipSign != 0 { sign = p.hipSign }
        }
    }

    /// Displacement between two detections: anchors when they are the same kind, otherwise the mean
    /// over joints both have (a hip-less frame must not look like a jump by one thigh length).
    /// `exact` is false when only mismatched anchors were available.
    private static func displacement(_ a: Prepared, _ b: Prepared) -> (d: Double, exact: Bool) {
        if a.kind == b.kind { return (hypot(a.ax - b.ax, a.ay - b.ay), true) }
        var sum = 0.0, n = 0.0
        for (j, ka) in a.det.joints {
            guard let kb = b.det.joints[j] else { continue }
            sum += hypot((ka.x - kb.x) * a.aspect, ka.y - kb.y)
            n += 1
        }
        return n > 0 ? (sum / n, true) : (hypot(a.ax - b.ax, a.ay - b.ay), false)
    }

    private static func cost(_ w: Work, _ p: Prepared, dt: Double, config: Config) -> Double? {
        let (d, exact) = displacement(w.last, p)
        var allow = w.scale * (config.gateBase + config.gateSpeed * max(dt, 0))
        if !exact { allow += 0.5 * w.scale }
        guard d <= allow else { return nil }
        var c = d / w.scale
        // Consistency cues for crossings: similar body size, same hip left/right order.
        if w.last.kind == p.kind { c += 0.5 * abs(log(p.scale / w.scale)) }
        if w.sign != 0, p.hipSign != 0, w.sign != p.hipSign { c += 0.25 }
        return c
    }

    // MARK: Assignment

    private static let unmatchedCost = 1000.0
    private static let infeasibleCost = 1e6

    /// Minimum-cost global assignment of people (rows) to tracks (columns); returns (row, column)
    /// pairs. Maximizes the number of links first (each unmatched side costs 1000, far above any
    /// real cost), then minimizes total distance. nil = gated out.
    private static func assign(_ costs: [[Double?]]) -> [(Int, Int)] {
        let r = costs.count, c = costs.first?.count ?? 0
        guard r > 0, c > 0 else { return [] }
        let n = r + c
        var m = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in 0..<n {
                switch (i < r, j < c) {
                case (true, true): m[i][j] = costs[i][j] ?? infeasibleCost
                case (true, false), (false, true): m[i][j] = unmatchedCost
                case (false, false): m[i][j] = 0
                }
            }
        }
        let rowToCol = hungarian(m)
        return (0..<r).compactMap { i in
            let j = rowToCol[i]
            return j < c && costs[i][j] != nil ? (i, j) : nil
        }
    }

    /// Classic O(n^3) Hungarian (potentials); deterministic for a given matrix.
    private static func hungarian(_ a: [[Double]]) -> [Int] {
        let n = a.count
        var u = [Double](repeating: 0, count: n + 1), v = u
        var p = [Int](repeating: 0, count: n + 1), way = p
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: .infinity, count: n + 1)
            var used = [Bool](repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity, j1 = 0
                for j in 1...n where !used[j] {
                    let cur = a[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat { let j1 = way[j0]; p[j0] = p[j1]; j0 = j1 } while j0 != 0
        }
        var ans = [Int](repeating: 0, count: n)
        for j in 1...n { ans[p[j] - 1] = j - 1 }
        return ans
    }

    // MARK: Stitching

    /// Joins tracklets across gaps longer than `maxGapSeconds` when the end position and body scale of one
    /// agree with the start of a later one. Greedy by cost over all feasible (tail, head) pairs; every
    /// tracklet is the tail of at most one link and the head of at most one, and a link always goes
    /// forward in time, so merged tracks never hold two detections in one frame.
    private static func stitch(_ works: [Work], set: CandidateSet, config: Config) -> [Work] {
        guard works.count > 1 else { return works }
        // Cap: only the longest tracklets take part (quadratic pair search); the rest stay as they are.
        let order = works.indices.sorted { a, b in
            works[a].frames.count != works[b].frames.count ? works[a].frames.count > works[b].frames.count : a < b
        }
        let part = Array(order.prefix(max(config.maxStitchTracklets, 2)))
        var pairs: [(cost: Double, a: Int, b: Int)] = []
        for a in part {
            for b in part where a != b {
                let tail = works[a], head = works[b]
                guard let endFrame = tail.frames.last, let startFrame = head.frames.first, endFrame < startFrame else { continue }
                let dt = head.firstTime - tail.lastTime
                guard dt > 0 else { continue }
                let ratio = head.scale / tail.scale
                guard ratio <= config.stitchScaleRatio, ratio >= 1 / config.stitchScaleRatio else { continue }
                let (d, exact) = displacement(tail.last, head.prepared[0])
                var allow = tail.scale * (config.stitchBase + config.stitchSpeed * min(dt, config.stitchMaxAllowanceSeconds))
                if !exact { allow += 0.5 * tail.scale }
                guard d <= allow else { continue }
                pairs.append((d / tail.scale + 0.5 * abs(log(ratio)), a, b))
            }
        }
        pairs.sort { $0.cost != $1.cost ? $0.cost < $1.cost : ($0.a != $1.a ? $0.a < $1.a : $0.b < $1.b) }
        var next = [Int?](repeating: nil, count: works.count)
        var hasPrev = [Bool](repeating: false, count: works.count)
        for pr in pairs where next[pr.a] == nil && !hasPrev[pr.b] {
            next[pr.a] = pr.b
            hasPrev[pr.b] = true
        }
        var result: [Work] = []
        for i in works.indices where !hasPrev[i] {
            var w = works[i]
            var cur = i
            while let n = next[cur] {
                w.frames += works[n].frames
                w.prepared += works[n].prepared
                w.lastTime = works[n].lastTime
                cur = n
            }
            result.append(w)
        }
        return result
    }

    // MARK: Output

    private static func finalize(_ works: [Work]) -> [SubjectTrack] {
        let sorted = works.sorted { a, b in
            let fa = a.frames[0], fb = b.frames[0]
            if fa != fb { return fa < fb }
            let pa = a.prepared[0], pb = b.prepared[0]
            if pa.ax != pb.ax { return pa.ax < pb.ax }
            if pa.ay != pb.ay { return pa.ay < pb.ay }
            return lexLess(pa.key, pb.key)
        }
        return sorted.enumerated().map { id, w in
            var dets: [Int: PersonDetection] = [:]
            var boxes: [Int: TrackBox] = [:]
            for (f, p) in zip(w.frames, w.prepared) {
                dets[f] = p.det
                let person = bounds(Array(p.det.joints.values)) ?? NormalizedBox(minX: 0, minY: 0, maxX: 0, maxY: 0)
                boxes[f] = TrackBox(person: person, lowerBody: bounds(lowerJoints.compactMap { p.det.joints[$0] }))
            }
            return SubjectTrack(id: id, detections: dets, boxes: boxes)
        }
    }
}
