import Testing
@testable import SquatUI

/// Regression: rounding alone rendered 0.6999 as "Medium (70%)", contradicting the High threshold.
@Suite("Confidence percent clamp")
struct ConfidencePercentClampTests {
    func text(_ confidence: Double) -> String {
        let tier = ResultsFormatter.tier(forConfidence: confidence)
        let name = [ResultsPresentation.ConfidenceTier.high: "High", .medium: "Medium", .low: "Low"][tier]!
        return "\(name) (\(ResultsFormatter.percent(forConfidence: confidence, tier: tier))%)"
    }

    /// End to end through the public formatter too (the string users actually see).
    func shown(_ confidence: Double) -> String {
        let p = ResultsFormatter.present(
            analysis: .init(reps: [Fixtures.rep(confidence: confidence)], warnings: [], sideUsed: .left),
            selection: Fixtures.selection(.chosen))
        return p.rows[0].confidenceText
    }

    @Test(arguments: [
        (0.6999, "Medium (69%)"), (0.7, "High (70%)"), (0.3999, "Low (39%)"), (0.4, "Medium (40%)"),
        (1.0, "High (100%)"), (0.0, "Low (0%)"), (0.695, "Medium (69%)"), (0.699999999, "Medium (69%)"),
        (0.3949, "Low (39%)"), (0.9951, "High (100%)"),
    ])
    func clampNeverContradictsTier(confidence: Double, expected: String) {
        #expect(text(confidence) == expected)
        #expect(shown(confidence) == "Confidence: " + expected)
    }

    @Test func justBelowThresholdsNeverRoundUpAcrossTheTier() {
        #expect(text(ResultsFormatter.highConfidenceThreshold.nextDown) == "Medium (69%)")
        #expect(text(ResultsFormatter.mediumConfidenceThreshold.nextDown) == "Low (39%)")
    }

    /// Documents current behaviour for out-of-range input: clamped into 0...1, NaN treated as 0 (Low).
    @Test func outOfRangeInputsAreClampedAndNaNIsLowZero() {
        #expect(text(.nan) == "Low (0%)")
        #expect(text(-0.5) == "Low (0%)")
        #expect(text(-.infinity) == "Low (0%)")
        #expect(text(1.7) == "High (100%)")
        #expect(text(.infinity) == "High (100%)")
    }

    @Test func percentStaysInsideItsTierRangeAcrossASweep() {
        for i in 0...10_000 {
            let c = Double(i) / 10_000
            let tier = ResultsFormatter.tier(forConfidence: c)
            let pct = ResultsFormatter.percent(forConfidence: c, tier: tier)
            switch tier {
            case .high: #expect((70...100).contains(pct), "c=\(c) pct=\(pct)")
            case .medium: #expect((40...69).contains(pct), "c=\(c) pct=\(pct)")
            case .low: #expect((0...39).contains(pct), "c=\(c) pct=\(pct)")
            }
        }
    }
}
