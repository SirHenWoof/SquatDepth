import Foundation
import SquatCore

/// One pass's standing in a `PassDecision` (what `squat-cli --debug` prints per pass).
public struct PassScore: Sendable, Equatable {
    public var pass: DetectionPass
    /// `PassChooser.passScore(of:)`: valid coverage of the lifter track, 0 without one.
    public var coverage: Double
    /// The automatic selection status of this pass on its own.
    public var status: SubjectSelection.Status
    /// The track `coverage` was taken from (the auto choice, else the strongest squatter); nil = no lifter.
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
    /// Frames on which the two sides' person anchors are co-located (0 = no counterpart found).
    public var matchedFrames: Int

    public init(plain: PassScore, mirrored: PassScore, margin: Double, reason: Reason, matchedFrames: Int = 0) {
        self.plain = plain; self.mirrored = mirrored; self.margin = margin; self.reason = reason
        self.matchedFrames = matchedFrames
    }

    /// The pass the clip is analyzed with.
    public var chosen: DetectionPass { reason == .mirroredLeads ? .mirrored : .plain }
    /// `mirrored.coverage - plain.coverage` (positive = mirrored sees the lifter more).
    public var lead: Double { mirrored.coverage - plain.coverage }
}

/// Picks, for a whole clip, between the plain and the (already unmirrored) mirrored candidate sets (mirror pass;
/// docs/mirror-pass-plan.md, "Pass choice needs a margin and a status guard").
///
/// CONTRACT (Tests/SquatPipelineTests/PassChooserTests.swift):
///  * `passScore(of:)` = `validCoverage` of the lifter track: the auto-chosen track, else the pickable track with
///    the highest squatMotion when that is >= `minSquatMotion` (ties to the lower id), else 0.
///  * Mirrored wins only when its passScore exceeds plain's by MORE than `margin`, AND the status guard allows it.
///    Everything else (ties, small leads, a lead of exactly the margin) goes to plain.
///  * Status guard: mirrored must not turn a plain `.chosen` selection into `.ambiguous` or `.none` (a mirrored
///    phantom person would break a single-person clip). Applied in the same conservative spirit, it also never
///    turns plain `.ambiguous` into `.none` (the picker would vanish) and a mirrored `.none` never wins.
///  * The result is `plain` untouched when plain wins (the mirrored set is dropped); when mirrored wins it is the
///    mirrored set with `pass == .mirrored` and `plainCandidates == plain.candidates` (sharing the mirrored times).
/// Pure and deterministic. Links and scores each pass once (`SubjectSelection.select`).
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

    /// The lifter track `passScore` is taken from: the auto choice, else the track with the highest squatMotion
    /// when that is >= `config.minSquatMotion` (such a track is pickable by definition), ties to the lower id.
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
        func score(_ pass: DetectionPass, _ s: SubjectSelection) -> PassScore {
            PassScore(pass: pass, coverage: passScore(of: s, config: config), status: s.status,
                      lifter: lifter(of: s, config: config))
        }
        let p = score(.plain, plain), m = score(.mirrored, mirrored)
        let reason: PassDecision.Reason
        if !(m.coverage - p.coverage > margin + marginTolerance) {
            reason = .withinMargin  // also NaN
        } else if m.status == .none || rank(m.status) < rank(p.status) {
            reason = .statusGuard
        } else {
            reason = .mirroredLeads
        }
        return PassDecision(plain: p, mirrored: m, margin: margin, reason: reason)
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
