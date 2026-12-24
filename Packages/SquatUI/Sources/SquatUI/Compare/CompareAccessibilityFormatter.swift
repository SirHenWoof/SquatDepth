/// VoiceOver strings for the comparison (C10). Every string that refers to a side says Video A or Video B.
public enum CompareAccessibilityFormatter {
    /// Title, then each video's own row as the single-video results read it ("n/a" when it has no rep here), then
    /// the differences that exist.
    public static func row(
        title: String, a: ResultsPresentation.RepRow?, b: ResultsPresentation.RepRow?,
        angleDifference: String?, durationDifference: String?
    ) -> String {
        [
            title,
            Copy.compareLabelled(Copy.compareVideoA, a?.accessibilityLabel ?? Copy.compareNotAvailable),
            Copy.compareLabelled(Copy.compareVideoB, b?.accessibilityLabel ?? Copy.compareNotAvailable),
            angleDifference.map { Copy.compareLabelled(Copy.compareAngleDifferenceLabel, $0) },
            durationDifference.map { Copy.compareLabelled(Copy.compareDurationDifferenceLabel, $0) },
        ]
        .compactMap { $0 }.joined(separator: ". ")
    }

    /// "Video A: Waiting for the other video...". Also fits a button of that side ("Video A: Replace video").
    public static func slot(videoName: String, status: String) -> String {
        Copy.compareLabelled(videoName, status)
    }

    /// "Video A: Analyzed video", "Video A: Analyzed video, Holding last frame", "Video A: Video unavailable"
    /// (no frame is on screen then, so `holding` is not read).
    public static func pane(videoName: String, holding: String?, isUnavailable: Bool) -> String {
        let state = isUnavailable
            ? Copy.videoUnavailable
            : [Copy.videoAreaLabel, holding].compactMap { $0 }.joined(separator: ", ")
        return Copy.compareLabelled(videoName, state)
    }

    /// "Video A: Rep 3, Bottom at 0:07.0". `time` is already formatted.
    public static func marker(videoName: String, repNumber: Int, time: String) -> String {
        let text = [Copy.repLabel(repNumber), Copy.bottomTime(time)].joined(separator: ", ")
        return Copy.compareLabelled(videoName, text)
    }
}
