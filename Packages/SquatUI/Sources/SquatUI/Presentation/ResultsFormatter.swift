import Foundation
import SquatCore
import SquatPipeline

/// Pure mapping from analysis output to `ResultsPresentation`.
public enum ResultsFormatter {
    /// Confidence >= this is "High" (inclusive).
    public static let highConfidenceThreshold = 0.7
    /// Confidence >= this (and below High) is "Medium" (inclusive); below is "Low".
    public static let mediumConfidenceThreshold = 0.4

    /// Tier for a confidence in 0...1 using the thresholds above.
    public static func tier(forConfidence confidence: Double) -> ResultsPresentation.ConfidenceTier {
        if confidence >= highConfidenceThreshold { return .high }
        if confidence >= mediumConfidenceThreshold { return .medium }
        return .low
    }

    /// "m:ss.s" of `seconds` rounded to tenths FIRST (59.96 -> "1:00.0"); minutes are not capped
    /// (600 -> "10:00.0"); negative/NaN -> "0:00.0". Always "." as the decimal separator.
    public static func formatTime(_ seconds: TimeInterval) -> String {
        let safe = seconds.isFinite ? min(max(seconds, 0), 1e9) : 0
        let tenths = Int((safe * 10).rounded())
        let minutes = tenths / 600
        let rest = tenths % 600
        return "\(minutes):" + (rest / 10 < 10 ? "0" : "") + "\(rest / 10).\(rest % 10)"
    }

    /// - Parameters:
    ///   - analysis: The report's analysis.
    ///   - selection: Explains insufficientData (`.ambiguous` / `.none` / `.chosen`).
    ///   - minRepConfidence: Below this an uncertain rep's reason is "low confidence".
    ///     Reason order for uncertain reps: `uncertaintyReason == .hipMayBeHidden` -> hip may be hidden
    ///     (takes precedence); angle nil -> missing data; confidence < minRepConfidence -> low confidence;
    ///     else near knee line.
    ///   - choice: The subject choice the analysis was computed for (milestone 5, P6). A manual choice
    ///     (anything but `.automatic`) with insufficientData shows the untrackable banner whatever the status
    ///     (the status describes the automatic outcome), and sets `choiceNote`. `canChangePerson` is
    ///     `selection.offersPersonChoice` (>= 2 pickable tracks); the ambiguous banner only names "Change person" when offered.
    public static func present(
        analysis: AnalysisResult, selection: SubjectSelection, choice: SubjectChoice = .automatic,
        minRepConfidence: Double = 0.5
    ) -> ResultsPresentation {
        let frontView = analysis.warnings.contains(.frontViewSuspected)
        let rows = analysis.reps.enumerated().map { index, rep in
            row(for: rep, number: index + 1, viewCaveat: frontView ? Copy.viewCaveat : nil,
                minRepConfidence: minRepConfidence)
        }

        var banners: [ResultsPresentation.Banner] = []
        if frontView { banners.append(.init(kind: .frontView, message: Copy.frontViewBanner)) }
        if analysis.warnings.contains(.lowOverallConfidence) {
            banners.append(.init(kind: .lowConfidence, message: Copy.lowConfidenceBanner))
        }
        let isManualChoice = choice != .automatic
        let canChangePerson = selection.offersPersonChoice
        if analysis.warnings.contains(.insufficientData) {
            switch selection.status {
            case _ where isManualChoice:
                banners.append(.init(kind: .untrackable, message: Copy.untrackableBanner))
            case .ambiguous:
                banners.append(.init(
                    kind: .ambiguousSubject,
                    message: canChangePerson ? Copy.ambiguousBanner : Copy.ambiguousBannerNoChoice))
            case .none: banners.append(.init(kind: .noSubject, message: Copy.noSubjectBanner))
            case .chosen: banners.append(.init(kind: .untrackable, message: Copy.untrackableBanner))
            }
        }

        let summary: String
        if analysis.reps.isEmpty {
            summary = Copy.noSquatsSummary
        } else {
            func count(_ verdict: DepthVerdict) -> Int { analysis.reps.filter { $0.verdict == verdict }.count }
            summary = Copy.summary(
                total: analysis.reps.count, passed: count(.pass), failed: count(.fail),
                uncertain: count(.uncertain))
        }

        var footnotes: [String] = []
        if analysis.reps.isEmpty { footnotes.append(Copy.zeroRepFootnote) }
        footnotes.append(Copy.hipCreaseNote)
        return ResultsPresentation(
            summary: summary, banners: banners, rows: rows, footnotes: footnotes,
            choiceNote: isManualChoice ? Copy.manualChoiceNote : nil, canChangePerson: canChangePerson)
    }

    /// Convenience over `present(analysis:selection:choice:minRepConfidence:)` using the session's own values.
    public static func present(_ session: AnalysisSession) -> ResultsPresentation {
        present(
            analysis: session.report.analysis, selection: session.selection, choice: session.choice,
            minRepConfidence: session.analyzerConfiguration.minRepConfidence)
    }

    // MARK: Rows

    /// Front/rear view (`viewCaveat != nil`): the row is the side-view row (real verdict, reason and
    /// confidence as measured) plus the caveat, which VoiceOver reads right after the verdict.
    private static func row(
        for rep: RepResult, number: Int, viewCaveat: String?, minRepConfidence: Double
    ) -> ResultsPresentation.RepRow {
        let verdictLabel: String
        let symbol: String
        switch rep.verdict {
        case .pass: (verdictLabel, symbol) = (Copy.verdictPass, Copy.symbolPass)
        case .fail: (verdictLabel, symbol) = (Copy.verdictFail, Copy.symbolFail)
        case .uncertain: (verdictLabel, symbol) = (Copy.verdictUncertain, Copy.symbolUncertain)
        }

        var reason: String?
        if rep.verdict == .uncertain {
            if rep.uncertaintyReason == .hipMayBeHidden {
                // A fail seen only by the mirrored detection pass and not confirmed by the plain pass
                // (PlainConfirmation). Takes precedence over the other reasons.
                reason = Copy.reasonHipMayBeHidden
            } else if rep.minHipKneeAnkleAngleDegrees == nil {
                reason = Copy.reasonMissingData
            } else if rep.confidence < minRepConfidence {
                reason = Copy.reasonLowConfidence
            } else {
                reason = Copy.reasonNearKneeLine
            }
        }

        let angle = rep.minHipKneeAnkleAngleDegrees.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
        let angleText = Copy.kneeAngle(angle)
        let bottomText = Copy.bottomTime(formatTime(rep.bottomTime))
        let durationText = Copy.duration(String(format: "%.1f", rep.duration.isFinite ? rep.duration : 0))
        let tier = tier(forConfidence: rep.confidence)
        let confidenceText = Copy.confidence(tierName: tierName(tier), percent: percent(forConfidence: rep.confidence, tier: tier))

        let accessibility = [
            Copy.repLabel(number), verdictLabel, viewCaveat, reason, angleText, bottomText, durationText, confidenceText,
        ]
            .compactMap { $0 }.joined(separator: ", ")

        return ResultsPresentation.RepRow(
            repNumber: number, verdictLabel: verdictLabel, verdictSymbol: symbol,
            showsVerdictBadge: true, isDimmed: false,
            accessibilityLabel: accessibility, angleText: angleText, bottomTimeText: bottomText,
            durationText: durationText, confidenceTier: tier, confidenceText: confidenceText,
            uncertainReason: reason, viewCaveat: viewCaveat)
    }

    private static func tierName(_ tier: ResultsPresentation.ConfidenceTier) -> String {
        switch tier {
        case .high: Copy.tierHigh
        case .medium: Copy.tierMedium
        case .low: Copy.tierLow
        }
    }

    /// Whole-number percent that never contradicts the tier it is shown next to. Rounding alone would
    /// turn 0.6999 (Medium) into "70%", which reads as High, so the rounded value is clamped into the
    /// tier's own range: High 70...100, Medium 40...69, Low 0...39 (derived from the thresholds).
    static func percent(forConfidence confidence: Double, tier: ResultsPresentation.ConfidenceTier) -> Int {
        let raw = confidence.isNaN ? 0 : Int((min(max(confidence, 0), 1) * 100).rounded())
        let high = Int((highConfidenceThreshold * 100).rounded())
        let medium = Int((mediumConfidenceThreshold * 100).rounded())
        switch tier {
        case .high: return min(max(raw, high), 100)
        case .medium: return min(max(raw, medium), high - 1)
        case .low: return min(max(raw, 0), medium - 1)
        }
    }
}
