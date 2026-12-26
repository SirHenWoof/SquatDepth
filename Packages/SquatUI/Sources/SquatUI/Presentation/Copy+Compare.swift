/// Compare-two-videos strings (C07). Buttons that already exist elsewhere (Photos, Files, Cancel, Analyze again,
/// Play, Pause, overlay toggle, failures) are reused from `Copy.swift`. Nothing here ranks one video above the other.
extension Copy {
    // Sides, start screen and screen chrome
    public static let compareVideoA = "Video A"
    public static let compareVideoB = "Video B"
    /// ImportView button that opens the comparison.
    public static let compareButton = "Compare two videos"
    public static let compareButtonHint = "Analyzes two videos and plays them side by side."
    public static let compareTitle = "Compare"
    public static let compareClose = "Close comparison"
    /// Asked only while a video is still loading (a Photos export, the copy) or being analyzed.
    public static let compareCloseConfirmTitle = "Close this comparison?"
    public static let compareCloseConfirmMessage =
        "A video is still loading or being analyzed, and closing stops it. Finished results stay in History."
    public static let compareKeepGoing = "Keep going"
    public static let compareSwap = "Swap videos"
    public static let compareReplace = "Replace video"
    public static let compareChoosePerson = "Choose person"

    // One side before its results
    public static let compareWaiting = "Waiting for the other video..."
    public static let compareReady = "Ready"
    public static let compareEmpty = "No video chosen"

    /// Status of a side that needs a person chosen.
    public static let compareNeedsPerson = "Choose who to analyze."

    // Alignment control and table (E5)
    /// The alignment choice that lines up one rep of each video.
    public static let compareAlignReps = "Chosen reps"
    public static let compareRepPickerA = "Video A rep"
    public static let compareRepPickerB = "Video B rep"
    public static let compareRowHint = "Moves both videos to these reps."
    public static let compareKneeAngle = "Knee angle"
    public static let compareDuration = "Duration"

    // Playback
    /// The shared clock is before this side's first frame.
    public static let compareHoldingFirst = "Holding first frame"
    /// The shared clock is past this side's last frame.
    public static let compareHoldingLast = "Holding last frame"
    public static let compareAlignLabel = "Line up videos by"
    public static let compareAlignStarts = "Start of both videos"
    public static let compareNudgeEarlier = "Move Video B one frame earlier"
    public static let compareNudgeLater = "Move Video B one frame later"

    // Table
    /// A cell or value that does not exist on one side.
    public static let compareNotAvailable = notAvailable
    /// Says which way round the signed differences are.
    public static let compareDifferenceLabel = "Difference (Video B minus Video A)"

    /// How far Video B is moved: "Video B: 2 frames later", "Video B: 1 frame earlier", "Video B: 0 frames".
    /// Positive = later, negative = earlier.
    public static func compareNudgeValue(_ frames: Int) -> String {
        let amount = frames.magnitude == 1 ? "1 frame" : "\(frames.magnitude) frames"
        if frames == 0 { return compareLabelled(compareVideoB, amount) }
        return compareLabelled(compareVideoB, "\(amount) \(frames > 0 ? "later" : "earlier")")
    }

    /// Title of a rep-pair row: "Video A rep 1 and Video B rep 2", "Video A rep 3 only" (nil = that side has no rep
    /// in this row), "n/a" when neither side has one.
    public static func compareRepPair(_ a: Int?, _ b: Int?) -> String {
        switch (a, b) {
        case let (a?, b?): "\(compareVideoA) rep \(a) and \(compareVideoB) rep \(b)"
        case let (a?, nil): "\(compareVideoA) rep \(a) only"
        case let (nil, b?): "\(compareVideoB) rep \(b) only"
        case (nil, nil): compareNotAvailable
        }
    }

    /// "Video A: Ready". Also joins a label with its value.
    public static func compareLabelled(_ name: String, _ text: String) -> String { "\(name): \(text)" }

    /// Signed whole degrees: "+8°", "−8°" (a real minus sign, which VoiceOver reads), "0°".
    public static func compareAngleDifference(_ degrees: Int) -> String {
        "\(compareSign(degrees))\(degrees.magnitude)\u{00B0}"
    }

    /// Signed seconds from whole tenths: "+0.6 s", "−1.2 s", "0.0 s".
    public static func compareDurationDifference(tenths: Int) -> String {
        "\(compareSign(tenths))\(tenths.magnitude / 10).\(tenths.magnitude % 10) s"
    }

    private static func compareSign(_ value: Int) -> String {
        value == 0 ? "" : value > 0 ? "+" : "\u{2212}"
    }

    // VoiceOver names of the two differences in a row
    public static let compareAngleDifferenceLabel = "Knee angle difference, Video B minus Video A"
    public static let compareDurationDifferenceLabel = "Duration difference, Video B minus Video A"

    // Summary header
    /// "3 reps", "1 rep".
    public static func compareReps(_ count: Int) -> String { count == 1 ? "1 rep" : "\(count) reps" }

    /// "Depth met: 2", or "Depth met: 2 (1 couldn't tell)" so an uncertain rep does not read as a miss.
    public static func compareDepthMet(_ passed: Int, uncertain: Int) -> String {
        let count = uncertain > 0 ? "\(passed) (\(uncertain) couldn't tell)" : "\(passed)"
        return compareLabelled(verdictPass, count)
    }

    // Summary notes. The flags say which side or sides the note is about; "" when neither is.
    public static func compareViewNote(a: Bool, b: Bool) -> String {
        guard let sides = compareSides(a: a, b: b) else { return "" }
        return a && b
            ? "\(sides) look filmed from the front or back, so their results are less reliable than from a side view."
            : "\(sides) looks filmed from the front or back, so its results are less reliable than from a side view."
    }

    public static func compareLowConfidenceNote(a: Bool, b: Bool) -> String {
        guard let sides = compareSides(a: a, b: b) else { return "" }
        return "The app had trouble seeing the joints in \(sides), so \(a && b ? "their" : "its") results may be unreliable."
    }

    public static func compareNoRepsNote(a: Bool, b: Bool) -> String {
        guard let sides = compareSides(a: a, b: b, joiner: "or") else { return "" }
        return "No squats detected in \(sides)."
    }

    public static let compareRepCountsDiffer =
        "The videos have different numbers of reps, so some reps have nothing to compare with."

    private static func compareSides(a: Bool, b: Bool, joiner: String = "and") -> String? {
        switch (a, b) {
        case (true, true): "\(compareVideoA) \(joiner) \(compareVideoB)"
        case (true, false): compareVideoA
        case (false, true): compareVideoB
        case (false, false): nil
        }
    }
}
