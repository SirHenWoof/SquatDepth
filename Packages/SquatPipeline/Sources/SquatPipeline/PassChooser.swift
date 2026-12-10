import Foundation
import SquatCore

/// One pass's standing in a `PassDecision` (what `squat-cli --debug` prints per pass).
public struct PassScore: Sendable, Equatable {
    public var pass: DetectionPass
    /// `validCoverage` of this pass's track for the SAME person (see `PassChooser`): the base lifter on its own
    /// side, its co-located counterpart on the other; 0 when this side has no such track.
    public var coverage: Double
    /// The automatic selection status of this pass on its own.
    public var status: SubjectSelection.Status
    /// The track `coverage` was taken from: the base lifter (`PassChooser.lifter(of:)`) on the base side, the
    /// counterpart on the other side; nil = none (no lifter in either pass, or no co-located frame).
    public var lifter: TrackID?

    public init(pass: DetectionPass, coverage: Double, status: SubjectSelection.Status, lifter: TrackID?) {
        self.pass = pass; self.coverage = coverage; self.status = status; self.lifter = lifter
    }
}

/// Why `PassChooser` picked a pass for a clip, with both passes' scores (pure data; printable).
public struct PassDecision: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Mirrored's score exceeds plain's by more than the margin and the status guard allows it.
        case mirroredLeads
        /// Mirrored's lead is at most the margin (a tie, a small lead or a plain lead): plain.
        case withinMargin
        /// Mirrored leads by more than the margin but would make the selection worse (plain `.chosen` ->
        /// `.ambiguous`/`.none`, plain `.ambiguous` -> `.none`) or finds nobody usable (`.none`): plain.
        case statusGuard
        /// The two sets do not share their frame times or frame count, so they cannot be compared: plain.
        case mismatchedFrames
    }

    public var plain: PassScore
    public var mirrored: PassScore
    public var margin: Double
    public var reason: Reason
    /// Frames on which the base lifter's and the counterpart's anchors are co-located (0 = no counterpart found).
    public var matchedFrames: Int

    public init(plain: PassScore, mirrored: PassScore, margin: Double, reason: Reason, matchedFrames: Int = 0) {
        self.plain = plain; self.mirrored = mirrored; self.margin = margin; self.reason = reason
        self.matchedFrames = matchedFrames
    }

    /// The pass the clip is analyzed with.
    public var chosen: DetectionPass { reason == .mirroredLeads ? .mirrored : .plain }
    /// `mirrored.coverage - plain.coverage` (positive = mirrored sees the same person more).
    public var lead: Double { mirrored.coverage - plain.coverage }
}

/// Picks, for a whole clip, between the plain and the (already unmirrored) mirrored candidate sets (mirror pass;
/// docs/mirror-pass-plan.md, "Pass choice needs a margin and a status guard" and T6 "Same-person pass scoring").
///
/// CONTRACT (Tests/SquatPipelineTests/PassChooserTests.swift, PassDecisionTests.swift):
///  * `lifter(of:)` = the auto-chosen track, else the track with the highest squatMotion when that is
///    >= `minSquatMotion` (ties to the lower id), else nil. `passScore(of:)` = its `validCoverage`, else 0.
///  * Both passes are scored on the SAME person (T6; the passes number people independently, and each pass's own
///    strongest squatter can be a different person, as on IMG_7327). Base = plain's `lifter(of:)`; when plain has
///    none, base = mirrored's lifter and the counterpart is searched in plain; when neither has one, both scores
///    are 0 (plain). Counterpart = the track in the other pass with the most frames whose anchor
///    (`SubjectTracking.anchor(of:)`, the linking rule; mirrored anchors are already unmirrored) lies within
///    `Config.pointTolerance` (inclusive), aspect-corrected `hypot(dx * aspect, dy)` with plain's
///    `imageAspectRatio` (non-positive/non-finite = 1), of the base's anchor on the SAME frame index; ties to the
///    lower id; zero co-located frames = no counterpart (that side scores 0, lifter nil; the base keeps its own).
///    Each side's `PassScore.coverage` is that side's person's `validCoverage`, `PassScore.lifter` its track id,
///    and `PassDecision.matchedFrames` the co-located frame count.
///  * Mirrored wins only when its score exceeds plain's by MORE than `margin`, AND the status guard allows it.
///    Everything else (ties, small leads, a lead of exactly the margin) goes to plain.
///  * Status guard (each pass's own selection status): mirrored must not turn a plain `.chosen` selection into
///    `.ambiguous` or `.none` (a mirrored phantom person would break a single-person clip). Applied in the same
///    conservative spirit, it also never turns plain `.ambiguous` into `.none` (the picker would vanish) and a
///    mirrored `.none` never wins.
///  * The result is `plain` untouched when plain wins (the mirrored set is dropped); when mirrored wins it is the
///    mirrored set with `pass == .mirrored` and `plainCandidates == plain.candidates` (sharing the mirrored times).
/// Pure and deterministic. Links and scores each pass once (`SubjectSelection.select`); matching is
/// O(base track frames + other pass detections).
public enum PassChooser {
    /// Coverage lead (fraction of clip frames) mirrored needs over plain. Tunable; validate on the fixture clips.
    public static let margin = 0.10
    /// Absorbs float noise in `lead > margin`, so a lead of exactly the margin (0.4 - 0.3 is 0.10000000000000003)
    /// consistently goes to plain.
    static let marginTolerance = 1e-9

    public static func passScore(of selection: SubjectSelection, config: SubjectSelection.Config = .init()) -> Double {
        guard let id = lifter(of: selection, config: config) else { return 0 }
        return selection.scores[id]?.validCoverage ?? 0
    }

    /// A pass's own lifter (the same-person base, see the CONTRACT): the auto choice, else the track with the
    /// highest squatMotion when that is >= `config.minSquatMotion` (such a track is pickable by definition), ties
    /// to the lower id.
    public static func lifter(of selection: SubjectSelection, config: SubjectSelection.Config = .init()) -> TrackID? {
        if let id = selection.autoChoice { return id }
        var best: (id: TrackID, motion: Double)?
        for track in selection.tracks {
            guard let s = selection.scores[track.id], s.squatMotion >= config.minSquatMotion else { continue }
            if let b = best, s.squatMotion < b.motion || (s.squatMotion == b.motion && track.id >= b.id) { continue }
            best = (track.id, s.squatMotion)
        }
        return best?.id
    }

    public static func choose(plain: CandidateSet, mirrored: CandidateSet, margin: Double = PassChooser.margin) -> CandidateSet {
        chooseWithDecision(plain: plain, mirrored: mirrored, margin: margin).set
    }

    /// `choose`, plus the decision behind it (both passes' scores) for the debug summary.
    public static func chooseWithDecision(
        plain: CandidateSet, mirrored: CandidateSet, margin: Double = PassChooser.margin,
        config: SubjectSelection.Config = .init()
    ) -> (set: CandidateSet, decision: PassDecision) {
        let decision = decide(plain: plain, mirrored: mirrored, margin: margin, config: config)
        guard decision.chosen == .mirrored else { return (plain, decision) }
        var set = mirrored
        set.pass = .mirrored
        set.plainCandidates = plain.candidates
        return (set, decision)
    }

    /// The decision on two candidate sets (links and scores both).
    public static func decide(
        plain: CandidateSet, mirrored: CandidateSet, margin: Double = PassChooser.margin,
        config: SubjectSelection.Config = .init()
    ) -> PassDecision {
        var decision = decide(
            plain: SubjectSelection.select(from: plain, config: config),
            mirrored: SubjectSelection.select(from: mirrored, config: config), margin: margin, config: config)
        let aligned = plain.times == mirrored.times && plain.candidates.count == mirrored.candidates.count
            && plain.candidates.count == plain.times.count
        if !aligned { decision.reason = .mismatchedFrames }
        return decision
    }

    /// The decision on two already-built selections (no linking).
    public static func decide(
        plain: SubjectSelection, mirrored: SubjectSelection, margin: Double = PassChooser.margin,
        config: SubjectSelection.Config = .init()
    ) -> PassDecision {
        let match = samePerson(plain: plain, mirrored: mirrored, config: config)
        func score(_ pass: DetectionPass, _ s: SubjectSelection, _ id: TrackID?) -> PassScore {
            PassScore(pass: pass, coverage: id.flatMap { s.scores[$0]?.validCoverage } ?? 0, status: s.status, lifter: id)
        }
        let p = score(.plain, plain, match.plain), m = score(.mirrored, mirrored, match.mirrored)
        let reason: PassDecision.Reason
        if !(m.coverage - p.coverage > margin + marginTolerance) {
            reason = .withinMargin  // also NaN
        } else if m.status == .none || rank(m.status) < rank(p.status) {
            reason = .statusGuard
        } else {
            reason = .mirroredLeads
        }
        return PassDecision(plain: p, mirrored: m, margin: margin, reason: reason, matchedFrames: match.frames)
    }

    /// The same person's track on each side (nil = none) and their co-located frame count (see the CONTRACT).
    static func samePerson(
        plain: SubjectSelection, mirrored: SubjectSelection, config: SubjectSelection.Config = .init()
    ) -> (plain: TrackID?, mirrored: TrackID?, frames: Int) {
        let a = plain.imageAspectRatio
        let aspect = a > 0 && a.isFinite ? a : 1
        if let base = lifter(of: plain, config: config) {
            let c = counterpart(of: base, in: plain, among: mirrored, aspect: aspect, tolerance: config.pointTolerance)
            return (base, c?.id, c?.frames ?? 0)
        }
        if let base = lifter(of: mirrored, config: config) {
            let c = counterpart(of: base, in: mirrored, among: plain, aspect: aspect, tolerance: config.pointTolerance)
            return (c?.id, base, c?.frames ?? 0)
        }
        return (nil, nil, 0)
    }

    /// The track of `other` with the most frames co-located with track `id` of `base` (>= 1), ties to the lower id.
    private static func counterpart(
        of id: TrackID, in base: SubjectSelection, among other: SubjectSelection, aspect: Double, tolerance: Double
    ) -> (id: TrackID, frames: Int)? {
        guard let track = base.tracks.first(where: { $0.id == id }) else { return nil }
        var anchors: [Int: (x: Double, y: Double)] = [:]
        anchors.reserveCapacity(track.detections.count)
        for (frame, detection) in track.detections {
            if let a = SubjectTracking.anchor(of: detection.joints) { anchors[frame] = (a.x, a.y) }
        }
        var best: (id: TrackID, frames: Int)?
        for candidate in other.tracks {
            var frames = 0
            for (frame, detection) in candidate.detections {
                guard let a = anchors[frame], let b = SubjectTracking.anchor(of: detection.joints) else { continue }
                // NaN fails `<=`, so a non-finite anchor never matches (as in PlainShadow).
                if hypot((b.x - a.x) * aspect, b.y - a.y) <= tolerance { frames += 1 }
            }
            guard frames > 0 else { continue }
            if let b = best, frames < b.frames || (frames == b.frames && candidate.id >= b.id) { continue }
            best = (candidate.id, frames)
        }
        return best
    }

    private static func rank(_ status: SubjectSelection.Status) -> Int {
        switch status {
        case .chosen: 2
        case .ambiguous: 1
        case .none: 0
        }
    }
}

/// How `squat-cli` shows the detection pass (T5). Plain output stays byte-identical to the pre-mirror CLI.
///  * `line(for:)`: `pass: mirrored` for a mirrored clip, nil for plain (no line at all).
///  * `jsonValue(for:)`: `"mirrored"` for the JSON `pass` key, nil for plain (key omitted).
///  * `column(for:)`: `plain` / `mirrored`, the fixtures-table column (always shown).
public enum PassOutput {
    public static func line(for pass: DetectionPass) -> String? { pass == .mirrored ? "pass: mirrored" : nil }
    public static func jsonValue(for pass: DetectionPass) -> String? { pass == .mirrored ? "mirrored" : nil }
    public static func column(for pass: DetectionPass) -> String { pass == .mirrored ? "mirrored" : "plain" }
}
