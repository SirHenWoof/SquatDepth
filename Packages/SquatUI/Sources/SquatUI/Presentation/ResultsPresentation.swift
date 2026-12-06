/// Display-ready results; built only by `ResultsFormatter`. Views render this and nothing else.
public struct ResultsPresentation: Sendable, Equatable {
    /// "N reps: a depth met, b above parallel, c couldn't tell." (singular "1 rep"; front view too) or
    /// "No squats detected." (no reps).
    public var summary: String
    /// Ordered: front view, low confidence, then the selection/insufficient-data message.
    public var banners: [Banner]
    public var rows: [RepRow]
    /// Always contains `Copy.hipCreaseNote`; also `Copy.zeroRepFootnote` (no count) when there are no reps.
    public var footnotes: [String]
    /// `Copy.manualChoiceNote` when the user chose who to analyze (`choice != .automatic`); nil otherwise.
    /// (Milestone 5, P6.)
    public var choiceNote: String?
    /// "Change person" is offered: the session has >= 2 pickable tracks (`selection.pickableTracks()`), whatever
    /// the status or choice (D14). Same rule as `AnalysisViewModel.canChangePerson` in `.results`.
    public var canChangePerson: Bool

    public init(
        summary: String, banners: [Banner], rows: [RepRow], footnotes: [String], choiceNote: String? = nil,
        canChangePerson: Bool = false
    ) {
        self.summary = summary
        self.banners = banners
        self.rows = rows
        self.footnotes = footnotes
        self.choiceNote = choiceNote
        self.canChangePerson = canChangePerson
    }

    public struct Banner: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case frontView, lowConfidence, ambiguousSubject, noSubject, untrackable
        }
        public var kind: Kind
        public var message: String
        public init(kind: Kind, message: String) {
            self.kind = kind
            self.message = message
        }
    }

    public enum ConfidenceTier: Sendable, Equatable { case high, medium, low }

    public struct RepRow: Sendable, Equatable, Identifiable {
        /// 1-based, chronological.
        public var repNumber: Int
        public var id: Int { repNumber }
        /// Verdict text (`Copy.verdictPass` / `verdictFail` / `verdictUncertain`), front view included.
        public var verdictLabel: String
        /// SF Symbol name; nil exactly when `showsVerdictBadge` is false (the formatter always sets both).
        public var verdictSymbol: String?
        /// True for every row the formatter builds (front view included).
        public var showsVerdictBadge: Bool
        /// False for every row the formatter builds (front view rows are not dimmed; they carry `viewCaveat`).
        public var isDimmed: Bool
        /// One VoiceOver string for the whole row: rep, verdict, caveat?, reason?, angle, bottom, duration,
        /// confidence.
        public var accessibilityLabel: String
        /// "Knee angle: 92" + degree sign, or "Knee angle: n/a".
        public var angleText: String
        /// "Bottom at m:ss.s".
        public var bottomTimeText: String
        /// "Duration: 2.4 s".
        public var durationText: String
        public var confidenceTier: ConfidenceTier
        /// "Confidence: High (86%)".
        public var confidenceText: String
        /// One-line reason; only for uncertain verdicts.
        public var uncertainReason: String?
        /// `Copy.viewCaveat` on every row when frontViewSuspected, nil otherwise. Also part of
        /// `accessibilityLabel` (right after the verdict).
        public var viewCaveat: String?

        public init(
            repNumber: Int, verdictLabel: String, verdictSymbol: String?, showsVerdictBadge: Bool,
            isDimmed: Bool, accessibilityLabel: String, angleText: String, bottomTimeText: String,
            durationText: String, confidenceTier: ConfidenceTier, confidenceText: String,
            uncertainReason: String?, viewCaveat: String? = nil
        ) {
            self.repNumber = repNumber
            self.verdictLabel = verdictLabel
            self.verdictSymbol = verdictSymbol
            self.showsVerdictBadge = showsVerdictBadge
            self.isDimmed = isDimmed
            self.accessibilityLabel = accessibilityLabel
            self.angleText = angleText
            self.bottomTimeText = bottomTimeText
            self.durationText = durationText
            self.confidenceTier = confidenceTier
            self.confidenceText = confidenceText
            self.uncertainReason = uncertainReason
            self.viewCaveat = viewCaveat
        }
    }
}
