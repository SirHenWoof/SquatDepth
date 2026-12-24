/// Compare-two-videos strings (C07).
/// TEST STUB: every value is empty until E2 is implemented.
extension Copy {
    public static let compareVideoA = ""
    public static let compareVideoB = ""
    public static let compareButton = ""
    public static let compareButtonHint = ""
    public static let compareTitle = ""
    public static let compareClose = ""
    public static let compareCloseConfirmTitle = ""
    public static let compareCloseConfirmMessage = ""
    public static let compareKeepGoing = ""
    public static let compareSwap = ""
    public static let compareReplace = ""
    public static let compareChoosePerson = ""
    public static let compareWaiting = ""
    public static let compareReady = ""
    public static let compareEmpty = ""
    public static let compareHoldingFirst = ""
    public static let compareHoldingLast = ""
    public static let compareAlignLabel = ""
    public static let compareAlignStarts = ""
    public static let compareNudgeEarlier = ""
    public static let compareNudgeLater = ""
    public static let compareNotAvailable = ""

    /// The B nudge, in frames (positive = later, negative = earlier).
    public static func compareNudgeValue(_ frames: Int) -> String { "" }
    /// Title of a rep-pair row; nil = that side has no rep in this row.
    public static func compareRepPair(_ a: Int?, _ b: Int?) -> String { "" }

    // Summary notes. The flags say which side or sides the note is about.
    public static func compareViewNote(a: Bool, b: Bool) -> String { "" }
    public static func compareLowConfidenceNote(a: Bool, b: Bool) -> String { "" }
    public static func compareNoRepsNote(a: Bool, b: Bool) -> String { "" }
    public static let compareRepCountsDiffer = ""
}
