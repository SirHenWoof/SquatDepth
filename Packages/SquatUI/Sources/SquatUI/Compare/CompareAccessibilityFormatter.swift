/// VoiceOver strings for the comparison (C10). Every string that refers to a side says Video A or Video B.
public enum CompareAccessibilityFormatter {
    public static func row(
        title: String, a: ResultsPresentation.RepRow?, b: ResultsPresentation.RepRow?,
        angleDifference: String?, durationDifference: String?
    ) -> String {
        ""  // TEST STUB
    }

    public static func slot(videoName: String, status: String) -> String {
        ""  // TEST STUB
    }

    public static func pane(videoName: String, holding: String?, isUnavailable: Bool) -> String {
        ""  // TEST STUB
    }

    public static func marker(videoName: String, repNumber: Int, time: String) -> String {
        ""  // TEST STUB
    }
}
