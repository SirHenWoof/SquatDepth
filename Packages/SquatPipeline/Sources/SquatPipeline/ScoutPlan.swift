import Foundation
import SquatCore

// P2a: scout-and-focus planning (pure, no Vision). docs/long-clip-perf-plan.md.
//
// Rule (CONTRACT: Tests/SquatPipelineTests/ScoutPlanTests.swift):
//  * Not scouted (`.noScout`, today's path unchanged by construction) when the clip is shorter than
//    `scoutMinDuration` (strict: 45 s exactly is scouted), the duration is not finite, or the analyzer does not
//    trim to squats (`trimToSquats` off or an invalid `trimPadding`): without trimming the whole clip feeds one
//    analysis, so scout-rate frames outside the focus would change it. `shouldScout` is the same test, for a
//    caller deciding before it decodes the scout pass.
//  * Otherwise: link and score the scout set (`SubjectSelection.select`), and for every track that is the auto
//    choice, eligible, or has squatMotion >= `minSquatMotion` (the pickable rule without the top-6 cap or the
//    "at least 2" gate: a lone lifter must count, and the cap ranks by scout-rate scores, which can order people
//    differently from full-rate ones), take its kept reps from both the analyzer's pass 1 (trimming off) and its
//    trimmed result (a rep cut by a trim edge can reach past pass 1's padded span), as `span(of:)`, and turn
//    them into ranges with `ranges(forRepSpans:...)`. The padding is never below the analyzer's own
//    `trimPadding`, so every analysis window of the full analysis lies inside the focus (plus `focusMargin` for
//    scout-vs-full timing differences).
//  * No range at all (nobody squats, or squat motion without a kept rep) -> `.wholeClip`: the scout does not
//    know where the reps are, so the full-rate passes cover everything (today's result, plus the scout's cost).

/// Where a long clip needs full-rate detection, decided from a cheap plain "scout" pass (every `scoutStride`-th
/// decoded frame).
public enum ScoutPlan {
    public static let scoutStride = 3
    public static let focusMargin: TimeInterval = 1
    public static let scoutMinDuration: TimeInterval = 45

    public struct Config: Sendable, Equatable {
        public var scoutMinDuration: TimeInterval = ScoutPlan.scoutMinDuration
        public var focusMargin: TimeInterval = ScoutPlan.focusMargin
        /// Padding around each rep; defaults to `SquatAnalyzer.Configuration().trimPadding`. `plan` never pads
        /// less than the analyzer's own `trimPadding`.
        public var trimPadding: TimeInterval = SquatAnalyzer.Configuration().trimPadding
        public init() {}
    }

    public enum Outcome: Sendable, Equatable {
        /// Clip shorter than `scoutMinDuration`: today's path (full-rate plain + mirrored over the whole clip).
        case noScout
        /// Scouted, no squat motion found: focus = the whole clip.
        case wholeClip
        /// Scouted: full-rate ranges (ascending, disjoint, clamped to 0...clipDuration, times on the normalized timeline).
        case focus([ClosedRange<TimeInterval>])
    }

    /// True when a clip of `clipDuration` seconds analysed by `analyzer` is scouted at all (see the file header).
    public static func shouldScout(
        clipDuration: TimeInterval, analyzer: SquatAnalyzer = SquatAnalyzer(), config: Config = Config()
    ) -> Bool {
        let a = analyzer.configuration
        return clipDuration.isFinite && clipDuration >= config.scoutMinDuration
            && a.trimToSquats && a.trimPadding.isFinite && a.trimPadding >= 0
    }

    /// Decides from the scout candidate set (see the file header for the rule).
    public static func plan(
        scout: CandidateSet, clipDuration: TimeInterval,
        analyzer: SquatAnalyzer = SquatAnalyzer(),
        selectionConfig: SubjectSelection.Config = .init(),
        config: Config = Config()
    ) -> Outcome {
        guard shouldScout(clipDuration: clipDuration, analyzer: analyzer, config: config) else { return .noScout }
        var padded = config
        padded.trimPadding = max(config.trimPadding, analyzer.configuration.trimPadding)
        var pass1 = analyzer
        pass1.configuration.trimToSquats = false
        let selection = SubjectSelection.select(from: scout, config: selectionConfig)
        var spans: [ClosedRange<TimeInterval>] = []
        for id in focusTracks(of: selection, config: selectionConfig) {
            let frames = selection.poseFrames(for: .track(id), in: scout)
            let reps = pass1.analyze(frames: frames, imageAspectRatio: scout.imageAspectRatio).reps
                + analyzer.analyze(frames: frames, imageAspectRatio: scout.imageAspectRatio).reps
            spans += reps.filter { !$0.bottomTime.isNaN }.map(span(of:))
        }
        let focus = ranges(forRepSpans: spans, clipDuration: clipDuration, config: padded)
        return focus.isEmpty ? .wholeClip : .focus(focus)
    }

    /// The tracks whose reps set the focus, ascending by id: the auto choice plus every track that is eligible or
    /// has squatMotion >= `config.minSquatMotion` (see the file header for why this is wider than `pickableTracks`).
    static func focusTracks(of selection: SubjectSelection, config: SubjectSelection.Config) -> [TrackID] {
        var ids = Set<TrackID>()
        if let auto = selection.autoChoice { ids.insert(auto) }
        for track in selection.tracks {
            guard let s = selection.scores[track.id], s.eligible || s.squatMotion >= config.minSquatMotion else { continue }
            ids.insert(track.id)
        }
        return ids.sorted()
    }

    /// The pure range step: pads each rep span by `trimPadding + focusMargin`, clamps to 0...clipDuration, sorts and
    /// merges ranges that overlap or touch (next.lower <= previous.upper). Empty input -> empty output.
    /// A negative padding counts as 0; a non-finite one covers the whole clip. A span left empty by the clamp
    /// (wholly outside the clip) is dropped. A NaN `clipDuration` clamps only at 0.
    public static func ranges(
        forRepSpans spans: [ClosedRange<TimeInterval>], clipDuration: TimeInterval, config: Config = Config()
    ) -> [ClosedRange<TimeInterval>] {
        let raw = config.trimPadding + config.focusMargin
        let pad = raw.isFinite ? max(0, raw) : .infinity   // NaN too: conservative, cover more
        let end = clipDuration.isNaN ? .infinity : clipDuration
        var clamped: [(lo: TimeInterval, hi: TimeInterval)] = []
        for s in spans {
            let lo = max(0, s.lowerBound - pad), hi = min(end, s.upperBound + pad)
            if lo <= hi { clamped.append((lo, hi)) }   // NaN bounds fail `<=` and are dropped
        }
        clamped.sort { $0.lo != $1.lo ? $0.lo < $1.lo : $0.hi < $1.hi }
        var merged: [(lo: TimeInterval, hi: TimeInterval)] = []
        for r in clamped {
            if let last = merged.last, r.lo <= last.hi { merged[merged.count - 1].hi = max(last.hi, r.hi) }
            else { merged.append(r) }
        }
        return merged.map { $0.lo...$0.hi }
    }

    /// The span of one kept rep on the normalized timeline: bottomTime - duration ... bottomTime + duration
    /// (conservative: the bottom is somewhere inside the rep, the rep lasts `duration`). A negative or non-finite
    /// duration counts as 0. `bottomTime` must not be NaN (`plan` skips such reps).
    public static func span(of rep: RepResult) -> ClosedRange<TimeInterval> {
        let d = rep.duration.isFinite ? max(0, rep.duration) : 0
        return (rep.bottomTime - d)...(rep.bottomTime + d)
    }
}
