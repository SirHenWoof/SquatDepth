/// Display-ready results; built only by `ResultsFormatter`. Views render this and nothing else.
public struct ResultsPresentation: Sendable, Equatable {
    /// "N reps: a depth met, b above parallel, c couldn't tell." (singular "1 rep"), "Depth not
    /// measurable" (front view with reps) or "No squats detected." (no reps).
    public var summary: String
    /// Ordered: front view, low confidence, then the selection/insufficient-data message.
    public var banners: [Banner]
    public var rows: [RepRow]
    /// Always contains `Copy.hipCreaseNote`; also `Copy.zeroRepFootnote` (no count) when there are no reps.
    public var footnotes: [String]

    public init(summary: String, banners: [Banner], rows: [RepRow], footnotes: [String]) {
        self.summary = summary
        self.banners = banners
        self.rows = rows
        self.footnotes = footnotes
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
        /// Verdict text, or `Copy.depthNotJudged` when the front-view rule suppresses verdicts.
        public var verdictLabel: String
        /// SF Symbol name; nil exactly when `showsVerdictBadge` is false.
        public var verdictSymbol: String?
        /// False for every row when frontViewSuspected.
        public var showsVerdictBadge: Bool
        /// True for every row when frontViewSuspected (angle/time/duration stay visible but dimmed).
        public var isDimmed: Bool
        /// One VoiceOver string for the whole row (never contains a verdict label when suppressed).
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
        /// One-line reason; only for uncertain verdicts that are shown (never when suppressed).
        public var uncertainReason: String?

        public init(
            repNumber: Int, verdictLabel: String, verdictSymbol: String?, showsVerdictBadge: Bool,
            isDimmed: Bool, accessibilityLabel: String, angleText: String, bottomTimeText: String,
            durationText: String, confidenceTier: ConfidenceTier, confidenceText: String,
            uncertainReason: String?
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
        }
    }
}
