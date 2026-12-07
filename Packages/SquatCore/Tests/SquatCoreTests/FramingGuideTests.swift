import Foundation
import Testing
@testable import SquatCore

// M5 C3: `FramingGuide` hysteresis over `FramingObservation`s.
//
// Contract pinned here (all timing uses observation timestamps; `timeTolerance` = 1e-9 s on every comparison):
// - Priority = `FramingIssue.allCases` order: noPerson, headOrFeetCutOff, tooFar, tooClose, facingCamera,
//   otherPerson, poorVisibility, phoneTilted.
// - Raw per-frame condition (unknown/nil fields count as OFF):
//     noPerson         personCount == 0
//     headOrFeetCutOff headInFrame == false || feetInFrame == false || sidesInFrame == false
//     tooFar / tooClose on the STANDING height = rolling max of bodyHeightFraction over `thighWindow` (3 s, nil
//                      heights ignored). tooFar turns on below 0.40 and off above 0.43; tooClose on above 0.85 and
//                      off below 0.82 (`bodyHeightHysteresis` = 0.03); in the band the raw sample repeats the previous.
//     otherPerson      competingPerson
//     poorVisibility   lowerBodyConfidence: on below 0.4, off above 0.5, in the band repeats the previous raw sample
//     phoneTilted      on when |roll| > 5 or |pitch| > 15; off when |roll| < 3 and |pitch| < 10; else repeats
// - Smoothing (all of the above): rolling `conditionWindow` (1.0 s, half-open: samples with time > now - 1.0).
//   The smoothed state turns on when the on-share >= 0.5, off when <= 0.3, and otherwise holds.
// - facingCamera keeps its own window: rolling `frontWindow` (2 s, half-open) share of MEASURABLE frames (frontRatio
//   non-nil) that are front-on, needing >= analyzer.minFrames measurable; on > frontViewFrameFraction (0.5), off
//   < 0.3. Per-frame front-on = `FrontViewRule.isFrontOn(analyzer)` on frontRatio * thighSample / (rolling median
//   thighSample over `thighWindow`, 3 s).
// - Timers run on the smoothed state, from the observation at which it flipped:
//   raise after on for >= `raiseAfter` (0.4 s); noPerson / otherPerson only after on for MORE than 1.0 s (strict);
//   clear after off for >= `clearAfter` (1.2 s).
// - Shown issue = highest-priority active issue; a newly shown issue stays >= `minDisplay` (1.5 s) unless a
//   higher-priority issue becomes active.
// - `.ready` needs `readyAfter` (0.5 s) during which no issue was active AND no smoothed condition was on (a pending,
//   not-yet-raised condition restarts the countdown). Once ready, only a raised issue replaces it.
// - Otherwise `.waiting`: at start-up and between an issue clearing (or its min display ending) and `.ready`.
// - Backwards or non-finite timestamps: ignored, returning the current status unchanged.
// Worked numbers at 10 Hz for a condition stepping on at t0 after >= 1 s off: smoothed on at t0 + 0.4, raised at
// t0 + 1.1 (noPerson/otherPerson t0 + 1.5); stepping off at t1: smoothed off t1 + 0.6, cleared t1 + 1.8, ready
// t1 + 2.8. Checks keep >= 0.1 s from these instants except the deliberate strict-> boundary tests.

private let config = FramingConfiguration()

/// A well-framed observation: every check good.
private func good(_ t: Double) -> FramingObservation {
    FramingObservation(time: t, personCount: 1, competingPerson: false,
                       headInFrame: true, feetInFrame: true, sidesInFrame: true,
                       bodyHeightFraction: 0.6, frontRatio: 0.1, thighSample: 0.2,
                       lowerBodyConfidence: 0.9, rollDegrees: 0, pitchDegrees: 0)
}

private func nobody(_ t: Double) -> FramingObservation { FramingObservation(time: t, personCount: 0) }

/// Applies the raw condition for `issue` on top of `obs` (noPerson replaces it). tooFar/tooClose set the height,
/// which acts through the rolling standing height (so tooFar from mid-stream takes 3 s to register).
private func with(_ issue: FramingIssue, _ obs: FramingObservation) -> FramingObservation {
    var o = obs
    switch issue {
    case .noPerson: return nobody(obs.time)
    case .headOrFeetCutOff: o.feetInFrame = false
    case .tooFar: o.bodyHeightFraction = 0.3
    case .tooClose: o.bodyHeightFraction = 0.9
    case .facingCamera: o.frontRatio = 0.9
    case .otherPerson: o.competingPerson = true; o.personCount = 2
    case .poorVisibility: o.lowerBodyConfidence = 0.2
    case .phoneTilted: o.rollDegrees = 8
    }
    return o
}

private func bad(_ issue: FramingIssue, _ t: Double) -> FramingObservation { with(issue, good(t)) }

private func height(_ h: Double?, _ t: Double) -> FramingObservation { var o = good(t); o.bodyHeightFraction = h; return o }

/// Times i / rate for i in 0..<(duration * rate), computed by division so every rate gives identical doubles
/// at shared instants (e.g. 16/5 == 32/10).
private func times(rate: Int, until end: Double) -> [Double] {
    (0..<Int((end * Double(rate)).rounded())).map { Double($0) / Double(rate) }
}

private struct Step: Equatable { var time: Double; var status: FramingStatus }

private func run(_ obs: [FramingObservation], configuration: FramingConfiguration = config) -> [Step] {
    var g = FramingGuide(configuration: configuration)
    return obs.map { Step(time: $0.time, status: g.update($0)) }
}

private func run(rate: Int = 10, until end: Double, configuration: FramingConfiguration = config,
                 _ scenario: (Double) -> FramingObservation) -> [Step] {
    run(times(rate: rate, until: end).map(scenario), configuration: configuration)
}

/// Statuses in a closed time window (with a small epsilon so grid times are included).
private func statuses(_ steps: [Step], _ range: ClosedRange<Double>) -> [FramingStatus] {
    steps.filter { $0.time >= range.lowerBound - 1e-9 && $0.time <= range.upperBound + 1e-9 }.map(\.status)
}

private func all(_ steps: [Step], _ range: ClosedRange<Double>, _ s: FramingStatus) -> Bool {
    let v = statuses(steps, range)
    return !v.isEmpty && v.allSatisfy { $0 == s }
}

private func none(_ steps: [Step], _ range: ClosedRange<Double>, _ s: FramingStatus) -> Bool {
    let v = statuses(steps, range)
    return !v.isEmpty && !v.contains(s)
}

private func at(_ steps: [Step], _ t: Double) -> FramingStatus? { steps.first { abs($0.time - t) < 1e-9 }?.status }

private func changes(_ v: [FramingStatus]) -> Int { zip(v, v.dropFirst()).filter { $0 != $1 }.count }

private func describe(_ steps: [Step]) -> String {
    var out: [String] = []
    var last: FramingStatus?
    for s in steps where s.status != last { out.append(String(format: "%.2f: ", s.time) + "\(s.status)"); last = s.status }
    return out.joined(separator: ", ")
}

/// Repeating on/off pattern: on for `on` seconds at the END of every `period` seconds, starting at `start`
/// (with `onFirst`, on at the START of every period instead).
private func pattern(_ t: Double, start: Double, period: Double, on: Double, onFirst: Bool) -> Bool {
    let phase = (t - start + 1e-9).truncatingRemainder(dividingBy: period)
    return onFirst ? phase < on : phase >= period - on
}

@Suite("C3 FramingGuide configuration")
struct FramingGuideConfigurationTests {
    @Test func timingDefaults() {
        #expect(config.raiseAfter == 0.4)
        #expect(config.clearAfter == 1.2)
        #expect(config.minDisplay == 1.5)
        #expect(config.readyAfter == 0.5)
        #expect(config.noPersonAfter == 1.0)
        #expect(config.otherPersonAfter == 1.0)
        #expect(config.timeTolerance == 1e-9)
    }

    @Test func smoothingDefaults() {
        #expect(config.conditionWindow == 1.0)
        #expect(config.conditionOnShare == 0.5)
        #expect(config.conditionOffShare == 0.3)
    }

    @Test func thresholdDefaults() {
        #expect(config.minBodyHeightFraction == 0.40)
        #expect(config.maxBodyHeightFraction == 0.85)
        #expect(config.bodyHeightHysteresis == 0.03)
        #expect(config.frontWindow == 2.0)
        #expect(config.frontClearFraction == 0.3)
        #expect(config.thighWindow == 3.0)
        #expect(config.visibilityRaiseBelow == 0.4)
        #expect(config.visibilityClearAbove == 0.5)
        #expect(config.rollRaiseDegrees == 5)
        #expect(config.rollClearDegrees == 3)
        #expect(config.pitchRaiseDegrees == 15)
        #expect(config.pitchClearDegrees == 10)
    }

    /// The guide's front-on rule is the analyzer's: same per-frame cutoff, raise fraction and minimum frames.
    @Test func frontRuleIsTheAnalyzers() {
        let a = SquatAnalyzer.Configuration()
        #expect(config.analyzer == a)
        #expect(config.analyzer.frontViewRatio == a.frontViewRatio)
        #expect(config.analyzer.frontViewFrameFraction == 0.5)
        #expect(config.analyzer.minFrames == a.minFrames)
    }

    @Test func priorityOrder() {
        #expect(FramingIssue.allCases == [.noPerson, .headOrFeetCutOff, .tooFar, .tooClose, .facingCamera,
                                          .otherPerson, .poorVisibility, .phoneTilted])
    }
}

@Suite("C3 FramingGuide: waiting and ready")
struct FramingGuideReadyTests {
    @Test func firstObservationIsWaiting() {
        var g = FramingGuide()
        #expect(g.update(good(0)) == .waiting)
    }

    @Test func readyAfterHalfASecondOfGoodFrames() {
        let s = run(until: 3, good)
        #expect(all(s, 0...0.4, .waiting), "\(describe(s))")
        #expect(all(s, 0.6...2.9, .ready), "\(describe(s))")
    }

    @Test func readyTimingIsRelativeToTheFirstObservation() {
        let s = run(until: 3) { good($0 + 100) }
        #expect(all(s, 100...100.4, .waiting), "\(describe(s))")
        #expect(all(s, 100.6...102.9, .ready), "\(describe(s))")
    }

    @Test func nobodyIsNeverReady() {
        let s = run(until: 10, nobody)
        #expect(none(s, 0...9.9, .ready), "\(describe(s))")
        #expect(all(s, 0...1.0, .waiting), "\(describe(s))")
    }

    @Test func standingHeightBoundariesAreGood() {
        for h in [0.40, 0.85] {
            let s = run(until: 4) { height(h, $0) }
            #expect(all(s, 0.6...3.9, .ready), "height \(h): \(describe(s))")
        }
    }

    /// 3(b): between an issue clearing and ready, the status is `.waiting`.
    @Test func waitingBetweenClearAndReady() {
        // Feet cut off 0..3 (raised 0.4); good from 3.0 -> smoothed off 3.6 -> cleared 4.8 -> ready 5.3.
        let s = run(until: 8) { $0 < 3 ? bad(.headOrFeetCutOff, $0) : good($0) }
        #expect(all(s, 0.8...4.6, .issue(.headOrFeetCutOff)), "\(describe(s))")
        #expect(all(s, 5.0...5.2, .waiting), "\(describe(s))")
        #expect(all(s, 5.5...7.9, .ready), "\(describe(s))")
    }

    /// 3(f): from waiting, a pending (smoothed on, not yet raised) condition restarts the ready countdown.
    @Test func pendingConditionRestartsTheReadyCountdown() {
        // raiseAfter 1.0 so the pending spell never raises. Tilt raw on at 0.3...0.7: on-share reaches 3/6 at 0.5
        // (smoothed on), falls to 3/10 at 1.4 (smoothed off): pending 0.9 s, never raised. Ready 0.5 s later: 1.9.
        var c = config; c.raiseAfter = 1.0
        let s = run(until: 5, configuration: c) { ($0 > 0.25 && $0 < 0.75) ? bad(.phoneTilted, $0) : good($0) }
        #expect(none(s, 0...4.9, .issue(.phoneTilted)), "\(describe(s))")
        #expect(all(s, 0...1.8, .waiting), "\(describe(s))")
        #expect(all(s, 2.1...4.9, .ready), "\(describe(s))")
    }

    /// A raw spike too brief to flip the smoothed state does not delay ready.
    @Test func rawSpikeThatNeverSmoothesOnDoesNotDelayReady() {
        // One tilted frame at 0.5: on-share 1/6, never >= 0.5.
        let s = run(until: 3) { abs($0 - 0.5) < 0.01 ? bad(.phoneTilted, $0) : good($0) }
        #expect(all(s, 1.1...2.9, .ready), "\(describe(s))")
    }

    /// Once ready, a pending condition does not demote ready; only a raised issue replaces it.
    @Test func pendingDoesNotDemoteReady() {
        // Feet cut off from 2.0: smoothed on 2.4, raised 2.8.
        let s = run(until: 5) { $0 < 2 ? good($0) : bad(.headOrFeetCutOff, $0) }
        #expect(all(s, 0.6...2.7, .ready), "\(describe(s))")
        #expect(all(s, 3.0...4.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: raise and clear timing")
struct FramingGuideTimingTests {
    @Test func issueFromTheStartReplacesWaiting() {
        let s = run(until: 3) { bad(.headOrFeetCutOff, $0) }
        #expect(all(s, 0...0.3, .waiting), "\(describe(s))")
        #expect(all(s, 0.6...2.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    @Test func briefRawSpellNeverSmoothesOn() {
        // 4 raw-on frames (2.0...2.3) in a full window: share 0.4 < 0.5.
        let s = run(until: 5) { ($0 > 1.95 && $0 < 2.35) ? bad(.headOrFeetCutOff, $0) : good($0) }
        #expect(all(s, 1.1...4.9, .ready), "\(describe(s))")
    }

    @Test func shortGoodSpellDoesNotClear() {
        // Good 2.0...3.0: smoothed off 2.6, on again 3.5 (0.9 s < clearAfter).
        let s = run(until: 6) { ($0 > 1.95 && $0 < 3.05) ? good($0) : bad(.headOrFeetCutOff, $0) }
        #expect(all(s, 0.8...5.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    @Test(arguments: [FramingIssue.headOrFeetCutOff, .tooClose, .otherPerson, .poorVisibility, .phoneTilted])
    func eachPerFrameIssueIsRaised(issue: FramingIssue) {
        // From 2.0: smoothed on 2.4; raised 2.8 (otherPerson 3.5).
        let s = run(until: 6) { $0 < 2 ? good($0) : bad(issue, $0) }
        #expect(all(s, 0.6...2.7, .ready), "\(describe(s))")
        #expect(all(s, 4.0...5.9, .issue(issue)), "\(describe(s))")
    }

    @Test func headOutOfFrameRaisesCutOff() {
        let s = run(until: 4) { t in var o = good(t); o.headInFrame = false; return o }
        #expect(all(s, 1.0...3.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    /// 3(a): sides out of frame alone raises headOrFeetCutOff.
    @Test func sidesOutOfFrameAloneRaisesCutOff() {
        let s = run(until: 4) { t in var o = good(t); o.sidesInFrame = false; return o }
        #expect(all(s, 1.0...3.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    @Test func unknownFramingIsNotCutOff() {
        let s = run(until: 4) { t in var o = good(t); o.headInFrame = nil; o.feetInFrame = nil; o.sidesInFrame = nil; return o }
        #expect(all(s, 1.1...3.9, .ready), "\(describe(s))")
    }

    @Test func customTimingIsHonoured() {
        // raise 2.0, clear 0.3. Cut 2..5: smoothed on 2.4 -> raised 4.4; smoothed off 5.6 -> cleared 5.9.
        var c = config; c.raiseAfter = 2.0; c.clearAfter = 0.3
        let s = run(until: 8, configuration: c) { ($0 >= 2 && $0 < 5) ? bad(.headOrFeetCutOff, $0) : good($0) }
        #expect(all(s, 1.1...4.2, .ready), "\(describe(s))")
        #expect(all(s, 4.6...5.7, .issue(.headOrFeetCutOff)), "\(describe(s))")
        #expect(none(s, 6.1...7.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    @Test func customShareThresholdsAreHonoured() {
        // With an on-share of 0.8, 7 raw-on frames out of 10 never turn the condition on.
        var c = config; c.conditionOnShare = 0.8
        let s = run(until: 8, configuration: c) { t in
            pattern(t, start: 0, period: 1.0, on: 0.7, onFirst: false) ? bad(.headOrFeetCutOff, t) : good(t)
        }
        #expect(none(s, 0...7.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: standing height (too far / too close)")
struct FramingGuideHeightTests {
    @Test func squattingNeverLooksTooFar() {
        // Standing 0.5 for 2 s, squatting at 0.32 for 1 s, five times.
        let s = run(until: 15) { t in height(t.truncatingRemainder(dividingBy: 3) >= 2 ? 0.32 : 0.5, t) }
        #expect(all(s, 1.1...14.9, .ready), "\(describe(s))")
    }

    @Test func standingSmallIsTooFar() {
        let s = run(until: 6) { height(0.35, $0) }
        #expect(all(s, 0.8...5.9, .issue(.tooFar)), "\(describe(s))")
    }

    @Test func steppingBackRegistersOnceTheTallerReadingsLeaveTheWindow() {
        // 0.6 until 2.0, then 0.35: the 3 s max stays 0.6 until 4.9 -> smoothed on 5.3 -> raised 5.7.
        let s = run(until: 9) { height($0 < 2 ? 0.6 : 0.35, $0) }
        #expect(all(s, 0.6...5.5, .ready), "\(describe(s))")
        #expect(all(s, 6.2...8.9, .issue(.tooFar)), "\(describe(s))")
    }

    @Test func steppingCloserRegistersAtOnce() {
        let s = run(until: 6) { height($0 < 2 ? 0.6 : 0.9, $0) }
        #expect(all(s, 0.6...2.7, .ready), "\(describe(s))")
        #expect(all(s, 3.0...5.9, .issue(.tooClose)), "\(describe(s))")
    }

    @Test func tooFarHysteresisBand() {
        // 0.42 is inside 0.40...0.43: it neither raises from ready nor clears once raised.
        let fromReady = run(until: 12) { height($0 < 2 ? 0.6 : 0.42, $0) }
        #expect(all(fromReady, 1.1...11.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 12) { height($0 < 4 ? 0.35 : 0.42, $0) }
        #expect(all(fromRaised, 0.8...11.9, .issue(.tooFar)), "\(describe(fromRaised))")
        // 0.45 > 0.43 clears: max 0.45 from 4.0 -> smoothed off 4.6 -> cleared 5.8 -> ready 6.8.
        let cleared = run(until: 10) { height($0 < 4 ? 0.35 : 0.45, $0) }
        #expect(all(cleared, 0.8...5.6, .issue(.tooFar)), "\(describe(cleared))")
        #expect(all(cleared, 7.0...9.9, .ready), "\(describe(cleared))")
    }

    @Test func tooCloseHysteresisBand() {
        // 0.83 is inside 0.82...0.85.
        let fromReady = run(until: 12) { height($0 < 2 ? 0.6 : 0.83, $0) }
        #expect(all(fromReady, 1.1...11.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 12) { height($0 < 2 ? 0.9 : 0.83, $0) }
        #expect(all(fromRaised, 0.8...11.9, .issue(.tooClose)), "\(describe(fromRaised))")
        // 0.80 < 0.82: the max drops to 0.80 at 4.9 -> smoothed off 5.5 -> cleared 6.7 -> ready 7.7.
        let cleared = run(until: 11) { height($0 < 2 ? 0.9 : 0.80, $0) }
        #expect(all(cleared, 0.8...6.5, .issue(.tooClose)), "\(describe(cleared))")
        #expect(all(cleared, 8.0...10.9, .ready), "\(describe(cleared))")
    }

    @Test func bandIsConfigurable() {
        var c = config; c.bodyHeightHysteresis = 0.01
        // 0.42 is now above 0.41, so it clears.
        let s = run(until: 10, configuration: c) { height($0 < 4 ? 0.35 : 0.42, $0) }
        #expect(all(s, 7.0...9.9, .ready), "\(describe(s))")
    }

    @Test func unknownHeightIsNotTooFar() {
        let s = run(until: 6) { height(nil, $0) }
        #expect(all(s, 1.1...5.9, .ready), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: noPerson and otherPerson")
struct FramingGuidePeopleTests {
    /// 3(e): from the start, smoothed on at 0.0; not raised at exactly 1.0, raised at 1.1.
    @Test func noPersonStrictlyAfterOneSecondFromStart() {
        let s = run(until: 4, nobody)
        #expect(all(s, 0...1.0, .waiting), "\(describe(s))")
        #expect(at(s, 1.0) == .waiting, "\(describe(s))")
        #expect(all(s, 1.1...3.9, .issue(.noPerson)), "\(describe(s))")
    }

    /// 3(e): mid-stream, smoothed on at 2.4 (5 of 10 frames); not raised at exactly 3.4, raised at 3.5.
    @Test func noPersonStrictlyAfterOneSecondMidStream() {
        let s = run(until: 6) { $0 < 2 ? good($0) : nobody($0) }
        #expect(all(s, 1.1...3.4, .ready), "\(describe(s))")
        #expect(at(s, 3.4) == .ready, "\(describe(s))")
        #expect(at(s, 3.5) == .issue(.noPerson), "\(describe(s))")
        #expect(all(s, 3.5...5.9, .issue(.noPerson)), "\(describe(s))")
    }

    @Test func otherPersonStrictlyAfterOneSecondFromStart() {
        let s = run(until: 4) { bad(.otherPerson, $0) }
        #expect(at(s, 1.0) == .waiting, "\(describe(s))")
        #expect(all(s, 1.1...3.9, .issue(.otherPerson)), "\(describe(s))")
    }

    @Test func otherPersonStrictlyAfterOneSecondMidStream() {
        let s = run(until: 6) { $0 < 2 ? good($0) : bad(.otherPerson, $0) }
        #expect(at(s, 3.4) == .ready, "\(describe(s))")
        #expect(all(s, 3.5...5.9, .issue(.otherPerson)), "\(describe(s))")
    }

    @Test func briefDropoutKeepsReady() {
        // Nobody 2.0...2.5: smoothed on 2.4, off 3.2 (0.8 s): never raised.
        let s = run(until: 6) { ($0 > 1.95 && $0 < 2.55) ? nobody($0) : good($0) }
        #expect(all(s, 1.1...5.9, .ready), "\(describe(s))")
    }

    @Test func personReturningClearsNoPerson() {
        // Nobody 0..3: raised 1.1; good from 3 -> smoothed off 3.6 -> cleared 4.8 -> ready 5.3.
        let s = run(until: 9) { $0 < 3 ? nobody($0) : good($0) }
        #expect(all(s, 1.1...4.6, .issue(.noPerson)), "\(describe(s))")
        #expect(all(s, 5.0...5.2, .waiting), "\(describe(s))")
        #expect(all(s, 5.5...8.9, .ready), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: hysteresis bands")
struct FramingGuideHysteresisTests {
    private func vis(_ v: Double?, _ t: Double) -> FramingObservation { var o = good(t); o.lowerBodyConfidence = v; return o }
    private func tilt(roll: Double? = 0, pitch: Double? = 0, _ t: Double) -> FramingObservation {
        var o = good(t); o.rollDegrees = roll; o.pitchDegrees = pitch; return o
    }

    @Test func visibilityBetweenBandsNeitherRaisesNorClears() {
        let fromReady = run(until: 12) { $0 < 2 ? good($0) : vis(0.45, $0) }
        #expect(all(fromReady, 1.1...11.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 12) { $0 < 3 ? vis(0.3, $0) : vis(0.45, $0) }
        #expect(all(fromRaised, 0.8...11.9, .issue(.poorVisibility)), "\(describe(fromRaised))")
    }

    @Test func visibilityAboveClearBandClears() {
        // 0.6 from 3.0 -> smoothed off 3.6 -> cleared 4.8 -> ready 5.8.
        let s = run(until: 9) { $0 < 3 ? vis(0.3, $0) : vis(0.6, $0) }
        #expect(all(s, 0.8...4.6, .issue(.poorVisibility)), "\(describe(s))")
        #expect(all(s, 6.0...8.9, .ready), "\(describe(s))")
    }

    @Test func unknownVisibilityIsNotPoor() {
        let s = run(until: 4) { vis(nil, $0) }
        #expect(all(s, 1.1...3.9, .ready), "\(describe(s))")
    }

    @Test(arguments: [6.0, -6.0])
    func rollRaises(roll: Double) {
        let s = run(until: 4) { tilt(roll: roll, $0) }
        #expect(all(s, 0.8...3.9, .issue(.phoneTilted)), "\(describe(s))")
    }

    @Test(arguments: [16.0, -16.0])
    func pitchRaises(pitch: Double) {
        let s = run(until: 4) { tilt(pitch: pitch, $0) }
        #expect(all(s, 0.8...3.9, .issue(.phoneTilted)), "\(describe(s))")
    }

    @Test func rollBetweenBandsNeitherRaisesNorClears() {
        let fromReady = run(until: 10) { $0 < 2 ? good($0) : tilt(roll: 4, $0) }
        #expect(all(fromReady, 1.1...9.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 10) { $0 < 2 ? tilt(roll: 6, $0) : tilt(roll: -4, $0) }
        #expect(all(fromRaised, 0.8...9.9, .issue(.phoneTilted)), "\(describe(fromRaised))")
        let cleared = run(until: 10) { $0 < 2 ? tilt(roll: 6, $0) : tilt(roll: 2, $0) }
        #expect(all(cleared, 5.0...9.9, .ready), "\(describe(cleared))")
    }

    @Test func pitchBetweenBandsNeitherRaisesNorClears() {
        let fromReady = run(until: 10) { $0 < 2 ? good($0) : tilt(pitch: 12, $0) }
        #expect(all(fromReady, 1.1...9.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 10) { $0 < 2 ? tilt(pitch: 16, $0) : tilt(pitch: 12, $0) }
        #expect(all(fromRaised, 0.8...9.9, .issue(.phoneTilted)), "\(describe(fromRaised))")
        let cleared = run(until: 10) { $0 < 2 ? tilt(pitch: 16, $0) : tilt(pitch: 8, $0) }
        #expect(all(cleared, 5.0...9.9, .ready), "\(describe(cleared))")
    }

    @Test func tiltClearsOnlyWhenBothAxesAreInside() {
        // Raised by roll; then roll 1 but pitch 12 (in its band): not cleared.
        let s = run(until: 10) { $0 < 2 ? tilt(roll: 6, $0) : tilt(roll: 1, pitch: 12, $0) }
        #expect(all(s, 0.8...9.9, .issue(.phoneTilted)), "\(describe(s))")
    }

    @Test func unknownTiltIsNotTilted() {
        let s = run(until: 4) { tilt(roll: nil, pitch: nil, $0) }
        #expect(all(s, 1.1...3.9, .ready), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: facing the camera")
struct FramingGuideFacingTests {
    private func front(_ ratio: Double?, thigh: Double? = 0.2, _ t: Double) -> FramingObservation {
        var o = good(t); o.frontRatio = ratio; o.thighSample = ratio == nil ? nil : thigh; return o
    }

    @Test func steadyFrontOnRaises() {
        // From 2.0: share > 0.5 at 3.0 -> raised 3.7.
        let s = run(until: 6) { $0 < 2 ? good($0) : front(0.9, $0) }
        #expect(all(s, 1.1...2.8, .ready), "\(describe(s))")
        #expect(all(s, 4.5...5.9, .issue(.facingCamera)), "\(describe(s))")
    }

    @Test func cutoffIsTheAnalyzersFrontViewRatio() {
        let cut = SquatAnalyzer.Configuration().frontViewRatio
        let above = run(until: 6) { front(cut + 0.01, $0) }
        #expect(all(above, 4.0...5.9, .issue(.facingCamera)), "\(describe(above))")
        let below = run(until: 6) { front(cut - 0.01, $0) }
        #expect(all(below, 1.1...5.9, .ready), "\(describe(below))")
    }

    @Test func cutoffFollowsTheConfiguredAnalyzer() {
        var c = config; c.analyzer.frontViewRatio = 1.0
        let s = run(until: 6, configuration: c) { front(0.9, $0) }
        #expect(all(s, 1.1...5.9, .ready), "\(describe(s))")
    }

    /// 40% front-on frames (2 of every 5): between the clear (0.3) and raise (0.5) fractions.
    private func forty(_ t: Double) -> FramingObservation {
        let i = Int((t * 10).rounded())
        return front(i % 5 < 2 ? 0.9 : 0.1, t)
    }

    @Test func fractionBetweenBandsNeitherRaisesNorClears() {
        let fromReady = run(until: 12) { $0 < 2 ? good($0) : forty($0) }
        #expect(all(fromReady, 1.1...11.9, .ready), "\(describe(fromReady))")
        let fromRaised = run(until: 14) { $0 < 4 ? front(0.9, $0) : forty($0) }
        #expect(all(fromRaised, 3.5...13.9, .issue(.facingCamera)), "\(describe(fromRaised))")
    }

    @Test func fractionBelowClearBandClears() {
        // 20% front-on (1 of every 5) after being raised.
        let s = run(until: 12) { t in
            if t < 4 { return front(0.9, t) }
            return Int((t * 10).rounded()) % 5 == 0 ? front(0.9, t) : front(0.1, t)
        }
        #expect(all(s, 3.5...3.9, .issue(.facingCamera)), "\(describe(s))")
        #expect(all(s, 9.0...11.9, .ready), "\(describe(s))")
    }

    @Test func tooFewMeasurableFramesNeverRaises() {
        // Only every 7th frame is measurable: at most 3 in any 2 s window (< minFrames = 5).
        let s = run(until: 10) { t in Int((t * 10).rounded()) % 7 == 0 ? front(0.9, t) : front(nil, t) }
        #expect(all(s, 1.1...9.9, .ready), "\(describe(s))")
    }

    @Test func unmeasurableFramesDoNotDiluteTheShare() {
        // Every 3rd frame measurable (6-7 per window), all front-on: share 1.0 of the measurable frames.
        let s = run(until: 8) { t in Int((t * 10).rounded()) % 3 == 0 ? front(0.9, t) : front(nil, t) }
        #expect(all(s, 5.0...7.9, .issue(.facingCamera)), "\(describe(s))")
    }

    @Test func ratioIsRescaledToTheRollingMedianThigh() {
        // Side-on with thigh 0.2 (ratio 0.4) for 4 s. From 4.0 the per-frame thigh drops to 0.1 with the same
        // separation, so this frame's ratio doubles to 0.8. Against the 3 s rolling median thigh (0.2 until ~5.5)
        // the rescaled ratio stays 0.4; an implementation using each frame's own thigh would raise by ~5.7.
        let s = run(until: 10) { $0 < 4 ? front(0.4, thigh: 0.2, $0) : front(0.8, thigh: 0.1, $0) }
        #expect(all(s, 1.1...6.2, .ready), "\(describe(s))")
        #expect(all(s, 8.5...9.9, .issue(.facingCamera)), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: priority and minimum display")
struct FramingGuidePriorityTests {
    private static let combinable: [(FramingIssue, FramingIssue)] = {
        let issues = Array(FramingIssue.allCases.dropFirst())  // noPerson cannot co-occur with the others
        var pairs: [(FramingIssue, FramingIssue)] = []
        for (i, a) in issues.enumerated() {
            for b in issues[(i + 1)...] where !(a == .tooFar && b == .tooClose) { pairs.append((a, b)) }
        }
        return pairs
    }()

    @Test func higherPriorityWinsForEveryPair() {
        for (high, low) in Self.combinable {
            let s = run(until: 6) { with(high, with(low, good($0))) }
            #expect(all(s, 4.5...5.9, .issue(high)), "\(high) over \(low): \(describe(s))")
        }
    }

    @Test func noPersonBeatsEverything() {
        // Cut off until 2, then nobody: smoothed on 2.4 -> noPerson 3.5.
        let s = run(until: 6) { $0 < 2 ? bad(.headOrFeetCutOff, $0) : nobody($0) }
        #expect(all(s, 3.7...5.9, .issue(.noPerson)), "\(describe(s))")
    }

    @Test func higherPriorityPreemptsBeforeMinDisplay() {
        // minDisplay 3.0: tilt shown 0.4 (held until 3.4 without preemption). Feet cut off from 1.0 -> smoothed on
        // 1.4 -> raised 1.8 and shown at once.
        var c = config; c.minDisplay = 3.0
        let s = run(until: 6, configuration: c) { $0 < 1 ? bad(.phoneTilted, $0) : with(.headOrFeetCutOff, bad(.phoneTilted, $0)) }
        #expect(all(s, 0.5...1.7, .issue(.phoneTilted)), "\(describe(s))")
        #expect(all(s, 2.0...5.9, .issue(.headOrFeetCutOff)), "\(describe(s))")
    }

    @Test func lowerPriorityDoesNotPreempt() {
        let s = run(until: 6) { $0 < 2 ? bad(.tooFar, $0) : with(.phoneTilted, bad(.tooFar, $0)) }
        #expect(all(s, 0.8...5.9, .issue(.tooFar)), "\(describe(s))")
    }

    @Test func lowerIssueIsShownWhenTheHigherClears() {
        // Tilt all along; too far until 3.0 (max jumps to 0.6 at 3.0) -> smoothed off 3.6 -> cleared 4.8 -> tilt.
        let s = run(until: 8) { $0 < 3 ? with(.tooFar, bad(.phoneTilted, $0)) : bad(.phoneTilted, $0) }
        #expect(all(s, 0.8...4.6, .issue(.tooFar)), "\(describe(s))")
        #expect(all(s, 5.0...7.9, .issue(.phoneTilted)), "\(describe(s))")
    }

    @Test func newlyShownIssueStaysForMinDisplay() {
        // raise 0.5, clear 0.5, min display 3.0. Tilt from 0 (shown 0.5). Cut off 1.0..2.0 -> smoothed on 1.4 ->
        // raised 1.9 (preempts) -> smoothed off 2.6 -> cleared 3.1 while tilt is still active. Without min display
        // tilt would return at 3.1; with it, cut off stays until 4.9.
        var c = config; c.raiseAfter = 0.5; c.clearAfter = 0.5; c.minDisplay = 3.0
        let s = run(until: 8, configuration: c) { t in
            (t >= 1 && t < 2) ? with(.headOrFeetCutOff, bad(.phoneTilted, t)) : bad(.phoneTilted, t)
        }
        #expect(all(s, 0.6...1.7, .issue(.phoneTilted)), "\(describe(s))")
        #expect(all(s, 2.1...4.7, .issue(.headOrFeetCutOff)), "\(describe(s))")
        #expect(all(s, 5.1...7.9, .issue(.phoneTilted)), "\(describe(s))")
    }

    @Test func minDisplayDelaysReadyToo() {
        // raise 0.5, clear 0.5, min display 4.0. Cut off 0..1.2 -> shown 0.5 -> cleared 2.3; held until 4.5.
        var c = config; c.raiseAfter = 0.5; c.clearAfter = 0.5; c.minDisplay = 4.0
        let s = run(until: 8, configuration: c) { $0 < 1.2 ? bad(.headOrFeetCutOff, $0) : good($0) }
        #expect(all(s, 0.6...4.3, .issue(.headOrFeetCutOff)), "\(describe(s))")
        #expect(all(s, 4.7...7.9, .ready), "\(describe(s))")
    }
}

@Suite("C3 FramingGuide: determinism, rate independence, flicker")
struct FramingGuideRobustnessTests {
    /// Transitions on the 0.2 s grid. Expected at 10 Hz: waiting; tooFar 0.7 (smoothed off 4.6, cleared 5.8);
    /// tilt (on 3.4, raised 4.1) shown 5.8, cleared 8.8; waiting; ready 9.8; facing (share > 0.5 at 11.0) 11.7,
    /// cleared 15.6 (share < 0.3 at 14.4); poor visibility (raised 13.1 behind facing) shown 15.6, cleared 17.8;
    /// waiting; ready 18.8; noPerson (on 19.4) 20.5, cleared 23.4; waiting; ready 24.4.
    private func scenario(_ t: Double) -> FramingObservation {
        if t >= 19 && t < 21.6 { return nobody(t) }
        var o = good(t)
        if t < 4 { o = with(.tooFar, o) }
        if t >= 3 && t < 7 { o = with(.phoneTilted, o) }
        if t >= 10 && t < 13 { o = with(.facingCamera, o) }
        if t >= 12 && t < 16 { o = with(.poorVisibility, o) }
        return o
    }

    @Test func deterministic() {
        let a = run(until: 25, scenario)
        let b = run(until: 25, scenario)
        #expect(a == b)
    }

    @Test func scenarioIsNotTrivial() {
        let s = run(until: 25, scenario)
        let shown = Set(s.map(\.status))
        let expected: [FramingStatus] = [.waiting, .ready, .issue(.tooFar), .issue(.phoneTilted), .issue(.facingCamera),
                                         .issue(.poorVisibility), .issue(.noPerson)]
        for st in expected { #expect(shown.contains(st), "\(st) never shown: \(describe(s))") }
        #expect(all(s, 12.0...15.4, .issue(.facingCamera)), "\(describe(s))")
        #expect(all(s, 15.8...17.6, .issue(.poorVisibility)), "\(describe(s))")
    }

    /// 4: same statuses at 5 Hz and 10 Hz at every shared instant, including facingCamera and poorVisibility.
    @Test func sameResultAt5HzAnd10Hz() {
        let slow = run(rate: 5, until: 25, scenario)
        let fast = run(rate: 10, until: 25, scenario)
        let fastByTime = Dictionary(fast.map { ($0.time, $0.status) }, uniquingKeysWith: { a, _ in a })
        #expect(slow.count == 125)
        for step in slow {
            #expect(fastByTime[step.time] == step.status,
                    "t=\(step.time): 5 Hz \(step.status) vs 10 Hz \(String(describing: fastByTime[step.time]))\n5 Hz: \(describe(slow))\n10 Hz: \(describe(fast))")
        }
    }

    // 2: a condition on 50% of the time (alternating every 0.2 s) is eventually raised and then shown steadily.
    // tooFar is excluded (the rolling standing max ignores the low readings: never too far) and facingCamera is
    // excluded (exactly 50% is not > 0.5 under its own rule).
    static let fiftyPercent: [FramingIssue] = [.noPerson, .headOrFeetCutOff, .tooClose, .otherPerson, .poorVisibility, .phoneTilted]

    private func checkRaisedSteadily(_ s: [Step], _ issue: FramingIssue, by latest: Double) {
        guard let first = s.firstIndex(where: { $0.status == .issue(issue) }) else {
            Issue.record("\(issue) never raised: \(describe(s))"); return
        }
        #expect(s[first].time <= latest, "\(issue) raised late: \(describe(s))")
        #expect(changes(s[first...].map(\.status)) <= 1, "\(issue) not steady: \(describe(s))")
        #expect(s.last?.status == .issue(issue), "\(issue): \(describe(s))")
    }

    @Test(arguments: fiftyPercent)
    func fiftyPercentFromReadyIsRaisedSteadily(issue: FramingIssue) {
        let s = run(until: 12) { t in
            t >= 2 && pattern(t, start: 2, period: 0.4, on: 0.2, onFirst: true) ? bad(issue, t) : good(t)
        }
        #expect(all(s, 1.1...1.9, .ready), "\(issue): \(describe(s))")
        checkRaisedSteadily(s, issue, by: 4.5)
    }

    @Test(arguments: fiftyPercent)
    func fiftyPercentFromWaitingIsRaisedSteadily(issue: FramingIssue) {
        let s = run(until: 10) { t in
            pattern(t, start: 0, period: 0.4, on: 0.2, onFirst: true) ? bad(issue, t) : good(t)
        }
        #expect(none(s, 0...9.9, .ready), "\(issue): \(describe(s))")
        checkRaisedSteadily(s, issue, by: 2.0)
    }

    // 2: a condition on 20% of the time (0.2 s in every 1 s) is never raised; the guide stays ready.
    // tooClose is excluded: by design the rolling standing max holds a brief tall reading for 3 s.
    static let twentyPercent: [FramingIssue] = [.noPerson, .headOrFeetCutOff, .tooFar, .facingCamera, .otherPerson,
                                                .poorVisibility, .phoneTilted]

    @Test(arguments: twentyPercent)
    func twentyPercentFromReadyNeverRaises(issue: FramingIssue) {
        let s = run(until: 12) { t in
            t >= 2 && pattern(t, start: 2, period: 1.0, on: 0.2, onFirst: false) ? bad(issue, t) : good(t)
        }
        #expect(all(s, 1.1...11.9, .ready), "\(issue): \(describe(s))")
    }

    @Test(arguments: twentyPercent)
    func twentyPercentFromWaitingNeverRaises(issue: FramingIssue) {
        let s = run(until: 12) { t in
            pattern(t, start: 0, period: 1.0, on: 0.2, onFirst: false) ? bad(issue, t) : good(t)
        }
        #expect(all(s, 0...0.4, .waiting), "\(issue): \(describe(s))")
        #expect(all(s, 1.1...11.9, .ready), "\(issue): \(describe(s))")
    }
}

@Suite("C3 FramingGuide: bad timestamps")
struct FramingGuideTimestampTests {
    @Test func backwardsAndNonFiniteTimestampsAreIgnored() {
        let base = times(rate: 10, until: 7).map { t in (t >= 2 && t < 4) ? bad(.headOrFeetCutOff, t) : good(t) }
        let reference = run(base)
        #expect(reference.contains { $0.status == .issue(.headOrFeetCutOff) }, "reference must raise: \(describe(reference))")

        var g = FramingGuide()
        var last: FramingStatus?
        for (i, o) in base.enumerated() {
            let st = g.update(o)
            #expect(st == reference[i].status, "t=\(o.time)")
            last = st
            // After every valid frame, inject junk that would be bad if believed.
            for junkTime in [Double.nan, .infinity, -.infinity, o.time - 0.5, -1] {
                let junk = i % 2 == 0 ? nobody(junkTime) : bad(.tooClose, junkTime)
                #expect(g.update(junk) == last, "junk at t=\(junkTime) after \(o.time)")
            }
        }
    }

    @Test func nonFiniteNeverAdvancesTime() {
        // Non-finite frames must not become the latest time (a later finite frame would then look backwards).
        var g = FramingGuide()
        #expect(g.update(nobody(.nan)) == .waiting)
        #expect(g.update(nobody(.infinity)) == .waiting)
        let s = (0..<30).map { g.update(good(Double($0) / 10)) }
        #expect(s.prefix(4).allSatisfy { $0 == .waiting })
        #expect(s.suffix(15).allSatisfy { $0 == .ready }, "a non-finite time was taken as the latest: \(s)")
    }

    @Test func nonFiniteFirstObservationLeavesWaiting() {
        var g = FramingGuide()
        #expect(g.update(bad(.headOrFeetCutOff, .nan)) == .waiting)
        let s = (0..<30).map { g.update(good(Double($0) / 10)) }
        #expect(s.prefix(4).allSatisfy { $0 == .waiting })
        #expect(s.suffix(15).allSatisfy { $0 == .ready })
    }
}

@Suite("D8 FramingGuide end-to-end lags")
struct FramingGuideLagTests {
    /// First grid time at or after `from` at which the status equals `s`.
    private func first(_ steps: [Step], _ s: FramingStatus, from: Double = 0) -> Double? {
        steps.first { $0.time >= from - 1e-9 && $0.status == s }?.time
    }

    private func expect(_ actual: Double?, _ expected: Double, _ what: String, _ steps: [Step]) {
        #expect(actual != nil && abs(actual! - expected) < 0.05, "\(what): got \(String(describing: actual)), want \(expected); \(describe(steps))")
    }

    /// Ready from a clean start: readyAfter (0.5 s). Was 1.0 s before D8.
    @Test func readyLagFromStart() {
        let s = run(until: 6, good)
        expect(first(s, .ready), 0.5, "ready", s)
    }

    /// Step on at 3.0 (smoothed on 3.4) + raiseAfter 0.4 = 3.8. Was 4.1 before D8.
    @Test func raiseLagOnStepOn() {
        let feet = run(until: 8) { $0 < 3 ? good($0) : bad(.headOrFeetCutOff, $0) }
        expect(first(feet, .issue(.headOrFeetCutOff)), 3.8, "feet raise", feet)
        let tilt = run(until: 8) { $0 < 3 ? good($0) : bad(.phoneTilted, $0) }
        expect(first(tilt, .issue(.phoneTilted)), 3.8, "tilt raise", tilt)
    }

    /// noPerson has its own strict 1.0 s delay: unchanged by D8 (4.5).
    @Test func noPersonRaiseLagUnchanged() {
        let s = run(until: 8) { $0 < 3 ? good($0) : nobody($0) }
        expect(first(s, .issue(.noPerson)), 4.5, "noPerson raise", s)
    }

    /// Step off at 3.0: smoothed off 3.6, cleared 4.8 (clearAfter unchanged), ready 4.8 + 0.5 = 5.3 (was 5.8).
    @Test func clearAndReadyLagOnStepOff() {
        let s = run(until: 12) { $0 < 3 ? bad(.headOrFeetCutOff, $0) : good($0) }
        expect(first(s, .waiting, from: 3), 4.8, "waiting", s)
        expect(first(s, .ready, from: 3), 5.3, "ready", s)
    }
}
