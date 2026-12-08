import Foundation

/// Per-set debug trace of how depth was computed.
public struct AnalysisTrace: Sendable, Equatable {
    public var sideUsed: Side?
    /// Aspect-corrected median hip-knee distance.
    public var thighLength: Double
    /// Standing hip height (y, image units).
    public var baselineY: Double
    /// Minimum rep excursion in y units.
    public var minExcursion: Double
    /// One entry per time-sorted, de-duplicated input frame (trimmed frames included).
    public var frames: [FrameTrace]
    /// Fraction of front-view-measurable frames whose shoulder/hip separation exceeded
    /// `frontViewRatio` (the warning fires above `frontViewFrameFraction`); nil if none measurable.
    public var frontViewOverFraction: Double? = nil
    /// Median per-frame separation in thigh lengths (compare with `frontViewRatio`); nil if none measurable.
    public var frontViewMedianRatio: Double? = nil
    /// The analysed windows (first...last analysed frame time), one per set, in time order; empty means the
    /// whole clip was analysed (nothing trimmed). With several sets, `thighLength`, `baselineY`,
    /// `minExcursion` and the front-view fields are those of the set that supplied `sideUsed`, and each
    /// analysed frame's `hip`/`knee`/`ankle` are from its own set's side.
    public var analysisWindows: [ClosedRange<TimeInterval>] = []

    public init(sideUsed: Side?, thighLength: Double, baselineY: Double, minExcursion: Double, frames: [FrameTrace]) {
        self.sideUsed = sideUsed
        self.thighLength = thighLength
        self.baselineY = baselineY
        self.minExcursion = minExcursion
        self.frames = frames
    }

    /// Important frames only, in time order, one `KeyFrame` per frame index:
    /// - `.standing`: the last non-hole frame before the first rep, if that frame is not trimmed (omitted if
    ///   the first rep starts at frame 0 or at the first frame of its analysis window). Trimmed frames are
    ///   never key frames.
    /// - per rep: `.descentStart` (first rep frame), `.bottom` (lowest smoothed hip among non-hole bottom-phase
    ///   frames, earliest on ties; absent if the whole bottom phase is a hole), `.ascentEnd` (last rep frame).
    /// - `.hole`: at most one per rep, the FIRST frame of the hole run nearest that rep's bottom. A hole
    ///   run is adjacent to a rep if it overlaps the rep's frame span or directly touches it (the trace
    ///   carries no config, so there is no time reach beyond that).
    /// When one frame earns several reasons the priority is bottom > descentStart > ascentEnd > hole > standing.
    public func keyFrames() -> [KeyFrame] {
        let n = frames.count
        var first: [Int: Int] = [:], last: [Int: Int] = [:]
        for (i, f) in frames.enumerated() {
            guard let r = f.repIndex else { continue }
            if first[r] == nil { first[r] = i }
            last[r] = i
        }
        guard !first.isEmpty else { return [] }
        let reps = first.keys.sorted()

        // Higher priority wins when reasons collide on one frame.
        func priority(_ r: KeyFrameReason) -> Int {
            switch r { case .bottom: 5; case .descentStart: 4; case .ascentEnd: 3; case .hole: 2; case .standing: 1 }
        }
        var chosen: [Int: KeyFrameReason] = [:]
        func add(_ i: Int, _ r: KeyFrameReason) {
            if let old = chosen[i], priority(old) >= priority(r) { return }
            chosen[i] = r
        }

        if let f0 = first[reps[0]] {
            var i = f0 - 1
            while i >= 0, frames[i].isHole { i -= 1 }
            // A trimmed frame was never analysed, so it cannot stand for the standing position.
            if i >= 0, !frames[i].isTrimmed { add(i, .standing) }
        }
        var bottomIndex: [Int: Int] = [:]
        for r in reps {
            guard let lo = first[r], let hi = last[r] else { continue }
            // A rep whose whole bottom phase is a hole gets a `.hole` key frame instead of `.bottom`.
            let (best, ref) = bottomFrame(rep: r, from: lo, through: hi)
            bottomIndex[r] = best ?? ref ?? lo
            add(lo, .descentStart); add(hi, .ascentEnd)
            if let b = best { add(b, .bottom) }
        }

        // Hole runs, attributed to the rep they overlap or touch; keep the run nearest each bottom.
        var nearest: [Int: (dist: Int, start: Int)] = [:]
        var i = 0
        while i < n {
            guard frames[i].isHole else { i += 1; continue }
            var e = i
            while e + 1 < n, frames[e + 1].isHole { e += 1 }
            let owner = (i...e).lazy.compactMap { frames[$0].repIndex }.first
                ?? (i > 0 ? frames[i - 1].repIndex : nil) ?? (e + 1 < n ? frames[e + 1].repIndex : nil)
            if let r = owner, let b = bottomIndex[r] {
                let dist = (i...e).contains(b) ? 0 : min(abs(i - b), abs(e - b))
                if let cur = nearest[r] { if dist < cur.dist { nearest[r] = (dist, i) } } else { nearest[r] = (dist, i) }
            }
            i = e + 1
        }
        for (_, v) in nearest { add(v.start, .hole) }

        return chosen.keys.sorted().compactMap { idx in
            chosen[idx].map { KeyFrame(frameIndex: idx, time: frames[idx].time, reason: $0) }
        }
    }

    /// The `.bottom` key-frame rule for rep `r` within frames `lo...hi` (shared by `keyFrames()` and
    /// `repSpans()`): `best` is the lowest smoothed hip among NON-hole bottom-phase frames of the rep,
    /// earliest on ties (nil if every bottom-phase frame is a hole); `ref` is the first bottom-phase
    /// frame, hole or not (anchors hole-run selection in `keyFrames()`).
    func bottomFrame(rep r: Int, from lo: Int, through hi: Int) -> (best: Int?, ref: Int?) {
        var best: Int?, ref: Int?
        for i in lo...hi where frames[i].phase == .bottom && frames[i].repIndex == r {
            if ref == nil { ref = i }
            if frames[i].isHole { continue }
            guard let b = best else { best = i; continue }
            if let y = frames[i].smoothedHipY, y < (frames[b].smoothedHipY ?? .infinity) { best = i }
        }
        return (best, ref)
    }

    static func empty(frames: [PoseFrame]) -> AnalysisTrace {
        AnalysisTrace(sideUsed: nil, thighLength: 0, baselineY: 0, minExcursion: 0,
                      frames: frames.map { FrameTrace(time: $0.time) })
    }

    /// Builds the per-frame trace from the analyzer's intermediate series. O(n); only called when tracing.
    ///
    /// Phase/rep rules (same `phaseFraction` boundaries as segmentation):
    /// - A rep owns every frame (holes included) with time in [startTime, endTime] of its segment;
    ///   `repIndex` is set exactly on those frames and `phase != .standing` exactly there.
    /// - `bottom` phase is the contiguous run around the bottom frame whose smoothed hip is within
    ///   `phaseFraction * excursion` of the minimum (mirror of the top boundary). Hole frames sitting
    ///   between two bottom-phase frames are `bottom`. Everything else in the rep is `descent` before
    ///   that run and `ascent` after it, so a hole in the rep takes the phase of its position.
    /// - `depthD` uses smoothed values and the same formula as the verdict (including `topOfKneeOffset`).
    /// - `isHole`: any of the six smoothed measurements is still missing after bounded interpolation
    ///   (the same definition the analyzer uses to veto verdicts near the bottom).
    static func build(
        frames: [PoseFrame], side: Side, configuration c: SquatAnalyzer.Configuration,
        thigh: Double, baseline: Double,
        hipY: [Double], kneeY: [Double], ankleY: [Double], hipX: [Double], kneeX: [Double], ankleX: [Double],
        usable: [Int], segments: [RepSegment],
        front: (suspected: Bool, overFraction: Double?, medianRatio: Double?)
    ) -> AnalysisTrace {
        let n = frames.count
        let joints: (Joint, Joint, Joint) = side == .left ? (.leftHip, .leftKnee, .leftAnkle) : (.rightHip, .rightKnee, .rightAnkle)
        func finite(_ v: Double) -> Double? { v.isFinite ? v : nil }
        var out: [FrameTrace] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let hole = !(hipX[i].isFinite && hipY[i].isFinite && kneeX[i].isFinite && kneeY[i].isFinite
                && ankleX[i].isFinite && ankleY[i].isFinite)
            var d: Double?
            if hipY[i].isFinite, kneeY[i].isFinite { d = (SquatAnalyzer.kneeReferenceY(smoothedKneeY: kneeY[i], thighLength: thigh, configuration: c) - hipY[i]) / thigh }
            out.append(FrameTrace(
                time: frames[i].time,
                hip: frames[i].keypoints[joints.0], knee: frames[i].keypoints[joints.1], ankle: frames[i].keypoints[joints.2],
                smoothedHipY: finite(hipY[i]), smoothedKneeY: finite(kneeY[i]), smoothedAnkleY: finite(ankleY[i]),
                depthD: d, isHole: hole))
        }

        let times = frames.map(\.time)
        func lowerBound(_ v: Double) -> Int {
            var lo = 0, hi = n
            while lo < hi { let m = (lo + hi) / 2; if times[m] < v { lo = m + 1 } else { hi = m } }
            return lo
        }
        for (ri, seg) in segments.enumerated() {
            let b = usable[seg.bottom]
            let lo = min(lowerBound(seg.startTime - 1e-9), b)
            let hi = max(lowerBound(seg.endTime + 1e-9) - 1, b)
            let hmin = hipY[b]
            let threshold = hmin + c.phaseFraction * (baseline - hmin)
            var bs = b, be = b
            var k = b - 1
            while k >= lo { if hipY[k].isFinite { if hipY[k] <= threshold { bs = k } else { break } }; k -= 1 }
            k = b + 1
            while k <= hi { if hipY[k].isFinite { if hipY[k] <= threshold { be = k } else { break } }; k += 1 }
            for i in lo...hi where out[i].repIndex == nil {
                out[i].repIndex = ri
                out[i].phase = i < bs ? .descent : (i <= be ? .bottom : .ascent)
            }
        }
        var trace = AnalysisTrace(sideUsed: side, thighLength: thigh, baselineY: baseline,
                                  minExcursion: c.minExcursion * thigh, frames: out)
        trace.frontViewOverFraction = front.overFraction
        trace.frontViewMedianRatio = front.medianRatio
        return trace
    }
}

public struct FrameTrace: Sendable, Equatable {
    public enum Phase: Sendable, Equatable { case standing, descent, bottom, ascent }

    public var time: TimeInterval
    public var hip: Keypoint?
    public var knee: Keypoint?
    public var ankle: Keypoint?
    public var smoothedHipY: Double?
    public var smoothedKneeY: Double?
    public var smoothedAnkleY: Double?
    public var depthD: Double?
    public var isHole: Bool
    public var phase: Phase
    public var repIndex: Int?
    /// The frame lies outside every analysis window and was not analysed: phase `.standing`, no rep, no
    /// smoothed values or depth, not a hole; `hip`/`knee`/`ankle` still echo the raw keypoints of `sideUsed`.
    public var isTrimmed: Bool

    public init(
        time: TimeInterval, hip: Keypoint? = nil, knee: Keypoint? = nil, ankle: Keypoint? = nil,
        smoothedHipY: Double? = nil, smoothedKneeY: Double? = nil, smoothedAnkleY: Double? = nil,
        depthD: Double? = nil, isHole: Bool = false, phase: Phase = .standing, repIndex: Int? = nil,
        isTrimmed: Bool = false
    ) {
        self.time = time
        self.hip = hip
        self.knee = knee
        self.ankle = ankle
        self.smoothedHipY = smoothedHipY
        self.smoothedKneeY = smoothedKneeY
        self.smoothedAnkleY = smoothedAnkleY
        self.depthD = depthD
        self.isHole = isHole
        self.phase = phase
        self.repIndex = repIndex
        self.isTrimmed = isTrimmed
    }
}

public enum KeyFrameReason: Sendable, Equatable {
    case standing, descentStart, bottom, ascentEnd, hole
}

public struct KeyFrame: Sendable, Equatable {
    public var frameIndex: Int
    public var time: TimeInterval
    public var reason: KeyFrameReason

    public init(frameIndex: Int, time: TimeInterval, reason: KeyFrameReason) {
        self.frameIndex = frameIndex
        self.time = time
        self.reason = reason
    }
}

extension SquatAnalyzer {
    /// Same result as `analyze` (one shared implementation), plus a per-frame trace aligned 1:1 with
    /// the sorted, de-duplicated input frames. Insufficient data yields standing/empty trace entries.
    public func analyzeWithTrace(frames: [PoseFrame], imageAspectRatio: Double) -> (result: AnalysisResult, trace: AnalysisTrace) {
        let r = analyzeCore(frames: frames, imageAspectRatio: imageAspectRatio, recordTrace: true)
        // `recordTrace: true` always yields a trace; the fallback only satisfies the optional type.
        return (r.result, r.trace ?? AnalysisTrace.empty(frames: []))
    }
}
