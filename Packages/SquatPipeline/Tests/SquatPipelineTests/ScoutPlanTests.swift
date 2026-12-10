import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// P2a: ScoutPlan (docs/long-clip-perf-plan.md). Constants, the pure range step, and plans on synthetic scout sets
/// (a plain pass at 10 fps = every 3rd frame of a 30 fps clip).
@Suite("Scout plan")
struct ScoutPlanTests {

    // MARK: Builders

    /// One lifter on a synthetic scout set; `depths`/`rest` as in `SyntheticCrowd.Behavior.squat`.
    private static func scout(
        seconds: Double, depths: [Double], repDuration: Double = 3, holdBefore: Double = 10, rest: Double = 1.5,
        stationary: Bool = false
    ) -> CandidateSet {
        let person: SyntheticCrowd.Person = stationary
            ? .bystander(cx: 0.5, scale: 0.9)
            : .squatter(cx: 0.5, depths: depths, repDuration: repDuration, holdBefore: holdBefore, rest: rest)
        let crowd = SyntheticCrowd(people: [person], frameCount: Int(seconds * 10), fps: 10)
        return crowd.candidateSet()
    }

    private static func keptReps(_ set: CandidateSet) -> [RepResult] {
        let sel = SubjectSelection.select(from: set)
        let frames = sel.poseFrames(for: .automatic, in: set)
        return SquatAnalyzer().analyze(frames: frames, imageAspectRatio: set.imageAspectRatio).reps
    }

    private static func focus(_ o: ScoutPlan.Outcome) -> [ClosedRange<TimeInterval>]? {
        if case let .focus(r) = o { return r }
        return nil
    }

    // MARK: Constants

    @Test func constantsMatchThePlan() {
        #expect(ScoutPlan.scoutStride == 3)
        #expect(ScoutPlan.focusMargin == 1)
        #expect(ScoutPlan.scoutMinDuration == 45)
        let c = ScoutPlan.Config()
        #expect(c.scoutMinDuration == 45)
        #expect(c.focusMargin == 1)
        #expect(c.trimPadding == SquatAnalyzer.Configuration().trimPadding)
    }

    // MARK: Pure range step

    @Test func rangesPadByTrimPaddingPlusMargin() {
        let r = ScoutPlan.ranges(forRepSpans: [40...44], clipDuration: 120)
        #expect(r == [34...50])
    }

    @Test func rangesUseConfigPaddingAndMargin() {
        var c = ScoutPlan.Config()
        c.trimPadding = 2
        c.focusMargin = 0.5
        #expect(ScoutPlan.ranges(forRepSpans: [40...44], clipDuration: 120, config: c) == [37.5...46.5])
    }

    @Test func rangesEmptyInputGivesEmptyOutput() {
        #expect(ScoutPlan.ranges(forRepSpans: [], clipDuration: 120).isEmpty)
    }

    @Test func overlappingRangesMerge() {
        // padded: 34...50 and 40...56
        #expect(ScoutPlan.ranges(forRepSpans: [40...44, 46...50], clipDuration: 120) == [34...56])
    }

    @Test func touchingRangesMerge() {
        // padded: 34...50 and 50...66 (touch exactly at 50)
        #expect(ScoutPlan.ranges(forRepSpans: [40...44, 56...60], clipDuration: 120) == [34...66])
    }

    @Test func separatedRangesStayApart() {
        // padded: 34...50 and 50.5...66.5
        #expect(ScoutPlan.ranges(forRepSpans: [40...44, 56.5...60.5], clipDuration: 120) == [34...50, 50.5...66.5])
    }

    @Test func unsortedAndDuplicateSpansAreSortedAndMerged() {
        let r = ScoutPlan.ranges(forRepSpans: [80...84, 40...44, 40...44], clipDuration: 200)
        #expect(r == [34...50, 74...90])
    }

    @Test func rangesClampToTheClipEdges() {
        #expect(ScoutPlan.ranges(forRepSpans: [2...4], clipDuration: 100) == [0...10])
        #expect(ScoutPlan.ranges(forRepSpans: [96...99], clipDuration: 100) == [90...100])
    }

    @Test func rangesThatCoverTheWholeClipCollapseToOne() {
        // padded: -3...11 (-> 0...11), 9...26, 24...46, 44...63 (-> 44...60): each overlaps the next.
        #expect(ScoutPlan.ranges(forRepSpans: [3...5, 15...20, 30...40, 50...57], clipDuration: 60) == [0...60])
        // Two far-apart spans do not cover the clip: the gap 11...49 stays.
        #expect(ScoutPlan.ranges(forRepSpans: [3...5, 55...57], clipDuration: 60) == [0...11, 49...60])
    }

    // MARK: Rep span

    @Test func repSpanIsBottomPlusMinusDuration() {
        let rep = RepResult(
            verdict: .pass, minHipKneeAnkleAngleDegrees: 80, bottomTime: 20, duration: 3, confidence: 0.9)
        #expect(ScoutPlan.span(of: rep) == 17...23)
    }

    // MARK: Plans on synthetic scout sets

    @Test func syntheticSetupFindsTheReps() {
        // Guards the tests below: the scout fixture itself must yield reps (not a stub concern).
        let set = Self.scout(seconds: 120, depths: [0.4, 0.4, 0.4])
        #expect(Self.keptReps(set).count == 3)
    }

    @Test func shortClipIsNotScouted() {
        let set = Self.scout(seconds: 30, depths: [0.4, 0.4, 0.4])
        #expect(ScoutPlan.plan(scout: set, clipDuration: 30) == .noScout)
    }

    @Test func clipJustUnderTheMinimumIsNotScouted() {
        let set = Self.scout(seconds: 44.9, depths: [0.4, 0.4])
        #expect(ScoutPlan.plan(scout: set, clipDuration: 44.9) == .noScout)
    }

    @Test func clipAtTheMinimumIsScouted() {
        let set = Self.scout(seconds: 45, depths: [0.4, 0.4, 0.4], holdBefore: 15)
        #expect(ScoutPlan.plan(scout: set, clipDuration: 45) != .noScout)
    }

    @Test func oneSetGivesOneRangeAroundIt() throws {
        let set = Self.scout(seconds: 120, depths: [0.4, 0.4, 0.4])
        let reps = Self.keptReps(set)
        try #require(reps.count == 3)
        let range = try #require(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 120))?.first)
        #expect(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 120))?.count == 1)
        // Contains every rep padded by trimPadding + focusMargin (6 s) around its bottom.
        #expect(range.lowerBound <= reps[0].bottomTime - 6)
        #expect(range.upperBound >= reps[2].bottomTime + 6)
        // And is not the whole clip.
        #expect(range.lowerBound > 0)
        #expect(range.upperBound < 120)
        // Bounded: no more than the rep spans (+- duration) plus the 6 s pad each side.
        let maxDuration = reps.map(\.duration).max() ?? 0
        #expect(range.lowerBound >= reps[0].bottomTime - maxDuration - 6 - 1e-9)
        #expect(range.upperBound <= reps[2].bottomTime + maxDuration + 6 + 1e-9)
    }

    @Test func twoDistantSetsGiveTwoOrderedRanges() throws {
        // Reps at ~10-13 s and ~63-66 s (rest 50 s): far more than 2 x 6 s apart.
        let set = Self.scout(seconds: 150, depths: [0.4, 0.4], rest: 50)
        let reps = Self.keptReps(set)
        try #require(reps.count == 2)
        let ranges = try #require(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 150)))
        #expect(ranges.count == 2)
        #expect(ranges[0].upperBound < ranges[1].lowerBound)
        #expect(ranges[0].contains(reps[0].bottomTime))
        #expect(ranges[1].contains(reps[1].bottomTime))
        #expect(!ranges[0].contains(reps[1].bottomTime))
    }

    @Test func nearbyRepsMergeIntoOneRange() throws {
        // Rest 8 s: padded spans (6 s each side) overlap.
        let set = Self.scout(seconds: 120, depths: [0.4, 0.4], rest: 8)
        try #require(Self.keptReps(set).count == 2)
        #expect(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 120))?.count == 1)
    }

    @Test func repsNearTheClipStartClampToZero() throws {
        let set = Self.scout(seconds: 90, depths: [0.4, 0.4], holdBefore: 2)
        try #require(!Self.keptReps(set).isEmpty)
        let ranges = try #require(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 90)))
        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= 90 })
    }

    @Test func repsNearTheClipEndClampToTheDuration() throws {
        // Reps run from ~80 to ~86 s of a 90 s clip.
        let set = Self.scout(seconds: 90, depths: [0.4, 0.4], holdBefore: 80)
        try #require(!Self.keptReps(set).isEmpty)
        let ranges = try #require(Self.focus(ScoutPlan.plan(scout: set, clipDuration: 90)))
        #expect(ranges.last?.upperBound == 90)
        #expect(ranges.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= 90 })
    }

    @Test func noSquatMotionFallsBackToTheWholeClip() {
        let set = Self.scout(seconds: 120, depths: [], stationary: true)
        #expect(ScoutPlan.plan(scout: set, clipDuration: 120) == .wholeClip)
    }

    @Test func emptyScoutSetOnALongClipFallsBackToTheWholeClip() {
        let empty = CandidateSet(times: [], candidates: [], imageAspectRatio: 16.0 / 9.0)
        #expect(ScoutPlan.plan(scout: empty, clipDuration: 120) == .wholeClip)
    }

    @Test func analyzerWithoutTrimmingIsNotScouted() {
        // No trimming = the whole clip feeds one analysis, so scout-rate frames outside a focus would change it.
        var analyzer = SquatAnalyzer()
        analyzer.configuration.trimToSquats = false
        let set = Self.scout(seconds: 120, depths: [0.4, 0.4, 0.4])
        #expect(!ScoutPlan.shouldScout(clipDuration: 120, analyzer: analyzer))
        #expect(ScoutPlan.plan(scout: set, clipDuration: 120, analyzer: analyzer) == .noScout)
        analyzer.configuration.trimToSquats = true
        analyzer.configuration.trimPadding = -1   // disables trimming in the analyzer too
        #expect(ScoutPlan.plan(scout: set, clipDuration: 120, analyzer: analyzer) == .noScout)
        #expect(ScoutPlan.shouldScout(clipDuration: 120))
        #expect(!ScoutPlan.shouldScout(clipDuration: .nan))
    }

    @Test func padIsNeverBelowTheAnalyzersTrimPadding() throws {
        // The analyzer pads its windows by 8 s; the focus must still hold them (+ the 1 s margin).
        var analyzer = SquatAnalyzer()
        analyzer.configuration.trimPadding = 8
        let set = Self.scout(seconds: 120, depths: [0.4, 0.4, 0.4], holdBefore: 30)
        let reps = Self.keptReps(set)
        try #require(reps.count == 3)
        let outcome = ScoutPlan.plan(scout: set, clipDuration: 120, analyzer: analyzer)
        let range = try #require(Self.focus(outcome)?.first)
        // Rep span (bottom +- duration) plus 8 + 1 s, not the default 5 + 1 s.
        #expect(range.lowerBound <= reps[0].bottomTime - reps[0].duration - 9 + 1e-9)
        #expect(range.upperBound >= reps[2].bottomTime + reps[2].duration + 9 - 1e-9)
        // Same as asking for 8 s explicitly.
        var config = ScoutPlan.Config()
        config.trimPadding = 8
        #expect(outcome == ScoutPlan.plan(scout: set, clipDuration: 120, analyzer: analyzer, config: config))
    }

    @Test func everyPickableTracksRepsCount() throws {
        // Two lifters: A early (reps ~10 s), B late (reps ~70 s); both pickable, both get a range.
        var a = SyntheticCrowd.Person.squatter(cx: 0.3, depths: [0.4, 0.4], holdBefore: 10)
        a.lastFrame = 400
        var b = SyntheticCrowd.Person.squatter(cx: 0.7, depths: [0.4, 0.4], holdBefore: 70)
        b.firstFrame = 500
        let crowd = SyntheticCrowd(people: [a, b], frameCount: 1500, fps: 10)
        let ranges = try #require(Self.focus(ScoutPlan.plan(scout: crowd.candidateSet(), clipDuration: 150)))
        #expect(ranges.count == 2)
        #expect(ranges[0].contains(11))
        #expect(ranges[1].contains(71))
    }
}
