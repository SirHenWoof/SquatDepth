import Foundation

// M5 C3: hysteresis over `FramingObservation`s for the live framing guide (advice only, D4).
// Contract: FramingGuideTests.

/// Framing problems, in priority order (`allCases` order; first = highest).
public enum FramingIssue: Sendable, Hashable, CaseIterable {
    case noPerson
    /// Head or feet cut off at the top/bottom edge, or a valid subject joint outside the side margins
    /// (`sidesInFrame == false`). All three mean "part of the body is out of frame" (decision 2).
    case headOrFeetCutOff
    /// The STANDING height (rolling max of `bodyHeightFraction`, see `FramingGuide`) is small.
    case tooFar
    /// The standing height is large. A single spurious tall reading holds this for up to `thighWindow` (3 s)
    /// through the rolling max; accepted for now and on the device-check list.
    case tooClose
    case facingCamera
    case otherPerson
    case poorVisibility
    case phoneTilted
}

public enum FramingStatus: Sendable, Hashable {
    case waiting
    case ready
    case issue(FramingIssue)
}

/// Turns per-frame `FramingObservation`s into a calm, flicker-free status. All timing uses observation
/// timestamps (never the wall clock), so results are deterministic and independent of frame rate. Every time
/// comparison allows `timeTolerance`.
///
/// Three stages per issue:
/// 1. **Raw sample** per frame, on or off; unknown (nil) counts as off. Banded conditions are hysteretic per
///    sample: inside the band the sample repeats the previous raw sample (an unknown frame resets it to off).
///    - tooFar / tooClose use the standing height = rolling max of `bodyHeightFraction` over `thighWindow`
///      (nil ignored), so squatting never reads as too far. tooFar: on below `minBodyHeightFraction`, off above
///      it + `bodyHeightHysteresis`; tooClose: on above `maxBodyHeightFraction`, off below it - the band.
///    - poorVisibility: on below `visibilityRaiseBelow`, off above `visibilityClearAbove`.
///    - phoneTilted: on when |roll| or |pitch| exceeds its raise limit; off when both are inside their clear
///      limits (an unknown axis counts as inside).
/// 2. **Smoothed state** over a half-open `conditionWindow` (samples with time > now - window): turns on at an
///    on-share >= `conditionOnShare`, off at <= `conditionOffShare`, otherwise holds. facingCamera instead keeps
///    its own `frontWindow` share of measurable frames (see `facingSample`).
/// 3. **Timers** on the smoothed state, from the observation at which it flipped: raised after on for
///    >= `raiseAfter` (noPerson / otherPerson: MORE than `noPersonAfter` / `otherPersonAfter`), cleared after off
///    for >= `clearAfter`.
///
/// Display: the highest-priority active issue; a newly shown issue stays >= `minDisplay` unless a higher-priority
/// issue becomes active. With no active issue: `.ready` once, for `readyAfter`, no issue was active and no
/// smoothed condition was on (a pending condition restarts the countdown); once ready only a raised issue
/// replaces it. Otherwise `.waiting`, including between an issue clearing and `.ready` (decision 3).
///
/// Duplicate timestamps are accepted and counted twice in every window. Cost per update is O(1) amortised
/// (FIFO windows with running counts, a monotonic deque for the rolling max), plus a binary-search
/// insert/remove in the thigh median window, which is bounded by `thighWindow` x frame rate (about 90 values at
/// 30 fps); nothing grows with session length.
public struct FramingGuide: Sendable {
    public var configuration: FramingConfiguration

    private var status: FramingStatus = .waiting
    private var shownSince: TimeInterval = 0
    private var lastTime: TimeInterval?
    private var cleanSince: TimeInterval?
    /// Indexed like `FramingIssue.allCases`.
    private var conditions = [ConditionState](repeating: ConditionState(), count: FramingIssue.allCases.count)
    private var standingHeight = RollingMax()
    private var thighs = RollingMedian()
    private var front = FrontShare()

    public init(configuration: FramingConfiguration = FramingConfiguration()) {
        self.configuration = configuration
    }

    /// Feeds one observation; returns the status to show. Backwards or non-finite timestamps are ignored
    /// (the current status is returned unchanged, and they never become the latest time).
    public mutating func update(_ obs: FramingObservation) -> FramingStatus {
        let t = obs.time
        guard t.isFinite else { return status }
        if let lastTime, t < lastTime { return status }
        lastTime = t
        let c = configuration
        let tol = c.timeTolerance

        // Shared windows first (height feeds two conditions; thighs feed facing).
        standingHeight.prune(atOrBefore: t - c.thighWindow + tol)
        if let h = obs.bodyHeightFraction, h.isFinite { standingHeight.insert(h, at: t) }
        let standing = standingHeight.max

        var anyOn = false
        var best: FramingIssue?
        for (i, issue) in FramingIssue.allCases.enumerated() {
            var cond = conditions[i]
            let smoothed: Bool
            if issue == .facingCamera {
                smoothed = facingSmoothed(obs, previous: cond.smoothed)
            } else {
                let raw = rawSample(issue, obs, standing: standing, previous: cond.raw)
                cond.raw = raw
                smoothed = cond.window.feed(raw, at: t, configuration: c)
            }
            cond.smoothed = smoothed
            let strict = issue == .noPerson || issue == .otherPerson
            cond.timer.feed(on: smoothed, at: t, raiseAfter: raiseDelay(issue), strictRaise: strict,
                            clearAfter: c.clearAfter, tolerance: tol)
            conditions[i] = cond
            if smoothed { anyOn = true }
            if best == nil && cond.timer.active { best = issue }
        }

        if best == nil && !anyOn { cleanSince = cleanSince ?? t } else { cleanSince = nil }

        // Minimum display: a shown issue is kept until `minDisplay` has passed, unless a higher-priority issue
        // is now active.
        if case .issue(let current) = status, t - shownSince < c.minDisplay - tol {
            if let best, priority(best) < priority(current) { show(.issue(best), at: t) }
            return status
        }
        if let best {
            show(.issue(best), at: t)
        } else if status == .ready {
            // Stay ready: only a raised issue replaces it.
        } else if let cleanSince, t - cleanSince >= c.readyAfter - tol {
            show(.ready, at: t)
        } else {
            show(.waiting, at: t)
        }
        return status
    }

    private mutating func show(_ s: FramingStatus, at t: TimeInterval) {
        if s != status { shownSince = t }
        status = s
    }

    private func priority(_ issue: FramingIssue) -> Int { FramingIssue.allCases.firstIndex(of: issue) ?? 0 }

    private func raiseDelay(_ issue: FramingIssue) -> TimeInterval {
        switch issue {
        case .noPerson: configuration.noPersonAfter
        case .otherPerson: configuration.otherPersonAfter
        default: configuration.raiseAfter
        }
    }

    /// This frame's raw (pre-smoothing) sample for every issue except facingCamera. `previous` is the issue's
    /// previous raw sample, repeated inside a hysteresis band.
    private func rawSample(_ issue: FramingIssue, _ o: FramingObservation, standing: Double?,
                           previous: Bool) -> Bool {
        let c = configuration
        switch issue {
        case .noPerson:
            return o.personCount <= 0
        case .headOrFeetCutOff:
            return o.headInFrame == false || o.feetInFrame == false || o.sidesInFrame == false
        case .tooFar:
            guard let h = standing else { return false }
            if h < c.minBodyHeightFraction { return true }
            return h > c.minBodyHeightFraction + c.bodyHeightHysteresis ? false : previous
        case .tooClose:
            guard let h = standing else { return false }
            if h > c.maxBodyHeightFraction { return true }
            return h < c.maxBodyHeightFraction - c.bodyHeightHysteresis ? false : previous
        case .facingCamera:
            return false  // Not used: facing has its own window (`facingSmoothed`).
        case .otherPerson:
            return o.competingPerson
        case .poorVisibility:
            guard let v = o.lowerBodyConfidence, v.isFinite else { return false }
            if v < c.visibilityRaiseBelow { return true }
            return v > c.visibilityClearAbove ? false : previous
        case .phoneTilted:
            let roll = o.rollDegrees.flatMap { $0.isFinite ? abs($0) : nil }
            let pitch = o.pitchDegrees.flatMap { $0.isFinite ? abs($0) : nil }
            guard roll != nil || pitch != nil else { return false }
            if (roll ?? 0) > c.rollRaiseDegrees || (pitch ?? 0) > c.pitchRaiseDegrees { return true }
            return ((roll ?? 0) < c.rollClearDegrees && (pitch ?? 0) < c.pitchClearDegrees) ? false : previous
        }
    }

    /// facingCamera's smoothed state: the analyzer's per-frame front-on rule on this frame's ratio rescaled to
    /// the rolling median thigh (`frontRatio * thighSample / rollingThigh`; one frame's thigh foreshortens at the
    /// bottom of a squat, which would inflate the ratio), as a share of the measurable frames in the half-open
    /// `frontWindow`. On above `frontViewFrameFraction`, off below `frontClearFraction`, otherwise holds.
    /// Fewer than `analyzer.minFrames` measurable frames in the window is unknown (off), so facing cannot be
    /// raised below about minFrames / frontWindow = 2.5 fps of measurable frames.
    private mutating func facingSmoothed(_ o: FramingObservation, previous: Bool) -> Bool {
        let c = configuration
        let tol = c.timeTolerance
        thighs.prune(atOrBefore: o.time - c.thighWindow + tol)
        front.prune(atOrBefore: o.time - c.frontWindow + tol)
        if let thigh = o.thighSample, thigh.isFinite, thigh > 0 {
            thighs.insert(thigh, at: o.time)
            if let ratio = o.frontRatio, ratio.isFinite, let rolling = thighs.median, rolling > 0 {
                let rescaled = ratio * thigh / rolling
                if rescaled.isFinite {
                    front.append(FrontViewRule.isFrontOn(ratio: rescaled, configuration: c.analyzer), at: o.time)
                }
            }
        }
        guard front.count >= c.analyzer.minFrames, front.count > 0 else { return false }
        let share = Double(front.frontOn) / Double(front.count)
        if share > c.analyzer.frontViewFrameFraction { return true }
        return share < c.frontClearFraction ? false : previous
    }
}

/// Per-issue state: last raw sample (for the bands), the smoothing window, the smoothed state and the timer.
private struct ConditionState: Sendable {
    var raw = false
    var smoothed = false
    var window = ShareWindow()
    var timer = IssueTimer()
}

/// Raise/clear timing on a smoothed state. `since` is the time of the observation at which the smoothed state
/// last flipped away from the issue's state (on while inactive, off while active).
private struct IssueTimer: Sendable {
    var active = false
    var since: TimeInterval?

    mutating func feed(on: Bool, at t: TimeInterval, raiseAfter: TimeInterval, strictRaise: Bool,
                       clearAfter: TimeInterval, tolerance: TimeInterval) {
        guard on != active else { since = nil; return }
        let start = since ?? t
        since = start
        let held = t - start
        let done: Bool
        if active { done = held >= clearAfter - tolerance }
        else if strictRaise { done = held > raiseAfter + tolerance }
        else { done = held >= raiseAfter - tolerance }
        if done {
            active.toggle()
            since = nil
        }
    }
}

/// A FIFO of timestamped entries with an advancing head; compaction keeps pruning O(1) amortised.
private struct TimedQueue<Value: Sendable>: Sendable {
    private var items: [(time: TimeInterval, value: Value)] = []
    private var head = 0

    var count: Int { items.count - head }
    var first: (time: TimeInterval, value: Value)? { head < items.count ? items[head] : nil }
    var last: (time: TimeInterval, value: Value)? { head < items.count ? items.last : nil }

    mutating func append(_ v: Value, at t: TimeInterval) { items.append((t, v)) }

    mutating func popFirst() -> Value? {
        guard head < items.count else { return nil }
        let v = items[head].value
        head += 1
        if head > 64 && head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return v
    }

    mutating func popLast() {
        guard head < items.count else { return }
        items.removeLast()
    }
}

/// On-share smoothing over a half-open time window, with a running on-count.
private struct ShareWindow: Sendable {
    private var queue = TimedQueue<Bool>()
    private var onCount = 0
    private var state = false

    /// Adds `sample` at `t`, drops samples at or before `t - conditionWindow`, and returns the smoothed state.
    mutating func feed(_ sample: Bool, at t: TimeInterval, configuration c: FramingConfiguration) -> Bool {
        let cutoff = t - c.conditionWindow + c.timeTolerance
        while let f = queue.first, f.time <= cutoff {
            if f.value { onCount -= 1 }
            _ = queue.popFirst()
        }
        queue.append(sample, at: t)
        if sample { onCount += 1 }
        // k / n is correctly rounded, so it equals a decimal threshold such as 0.3 exactly when k / n is that
        // fraction; no epsilon needed.
        let share = Double(onCount) / Double(queue.count)
        if share >= c.conditionOnShare { state = true } else if share <= c.conditionOffShare { state = false }
        return state
    }
}

/// Rolling max over a time window: a monotonic (non-increasing) deque, O(1) amortised per update.
private struct RollingMax: Sendable {
    private var queue = TimedQueue<Double>()

    var max: Double? { queue.first?.value }

    mutating func prune(atOrBefore cutoff: TimeInterval) {
        while let f = queue.first, f.time <= cutoff { _ = queue.popFirst() }
    }

    /// Finite values only (callers check). Smaller earlier values can never be the max again, so drop them.
    mutating func insert(_ v: Double, at t: TimeInterval) {
        while let l = queue.last, l.value <= v { queue.popLast() }
        queue.append(v, at: t)
    }
}

/// Median over a time window: a FIFO for expiry plus a sorted copy for the median.
private struct RollingMedian: Sendable {
    private var queue = TimedQueue<Double>()
    private var sorted: [Double] = []

    mutating func prune(atOrBefore cutoff: TimeInterval) {
        while let f = queue.first, f.time <= cutoff {
            let v = f.value
            _ = queue.popFirst()
            let i = lowerBound(v)
            if i < sorted.count, sorted[i] == v { sorted.remove(at: i) }
        }
    }

    /// Finite values only (callers check), so `==` lookup on removal always finds the value.
    mutating func insert(_ v: Double, at t: TimeInterval) {
        queue.append(v, at: t)
        sorted.insert(v, at: lowerBound(v))
    }

    /// Same definition as `Geometry.median` (mean of the middle two for an even count).
    var median: Double? {
        guard !sorted.isEmpty else { return nil }
        let m = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[m] : (sorted[m - 1] + sorted[m]) / 2
    }

    private func lowerBound(_ v: Double) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < v { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// Front-on share over a time window, with running counts.
private struct FrontShare: Sendable {
    private var queue = TimedQueue<Bool>()
    private(set) var frontOn = 0
    var count: Int { queue.count }

    mutating func append(_ isFrontOn: Bool, at t: TimeInterval) {
        queue.append(isFrontOn, at: t)
        if isFrontOn { frontOn += 1 }
    }

    mutating func prune(atOrBefore cutoff: TimeInterval) {
        while let f = queue.first, f.time <= cutoff {
            if f.value { frontOn -= 1 }
            _ = queue.popFirst()
        }
    }
}
