import Foundation
import SquatCore

/// Pure rules mapping reported reps to scrubber markers (D1, D6). No strings here: wording lives in
/// `OverlayFormatter` / `Copy`.
enum OverlayMarkerPolicy {
    /// `.pass -> .depthMet`, `.fail -> .aboveParallel`, `.uncertain -> .couldntTell` (front view too).
    static func kind(for verdict: DepthVerdict) -> RepMarker.Kind {
        switch verdict {
        case .pass: return .depthMet
        case .fail: return .aboveParallel
        case .uncertain: return .couldntTell
        }
    }

    /// One marker per `analysis.reps` entry, in order, `repNumber` = index + 1.
    /// `bottomTime = rep.bottomTime + timeOffset` (the REPORT's bottom); `startTime`/`endTime` =
    /// `spans[index].startTime/endTime + timeOffset`, nil when `spans` has no entry for that index.
    /// The warnings (front view included) do not change any marker. No reps -> [].
    static func markers(for analysis: AnalysisResult, spans: [Int: RepSpan], timeOffset: TimeInterval) -> [RepMarker] {
        analysis.reps.enumerated().map { index, rep in
            let span = spans[index]
            return RepMarker(
                repNumber: index + 1, bottomTime: rep.bottomTime + timeOffset,
                startTime: span.map { $0.startTime + timeOffset }, endTime: span.map { $0.endTime + timeOffset },
                kind: kind(for: rep.verdict))
        }
    }
}
