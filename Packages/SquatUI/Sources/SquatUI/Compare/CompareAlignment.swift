import Foundation

/// What lines up between the two videos. Marker lists are `PlaybackModel.displayMarkers` (display time).
enum CompareAlignment: Sendable, Equatable {
    case starts
    /// `RepMarker.repNumber` on each side.
    case reps(a: Int, b: Int)

    /// Stub (tests first). `.reps(1, 1)` when both lists have rep 1, else `.starts`.
    static func standard(a: [RepMarker], b: [RepMarker]) -> CompareAlignment {
        .starts
    }

    /// Stub (tests first). `.starts` is always valid; `.reps` needs both rep numbers present.
    func isValid(a: [RepMarker], b: [RepMarker]) -> Bool {
        false
    }

    /// Stub (tests first). Each side's `bottomTime` of the chosen rep; `(0, 0)` for `.starts` or when invalid.
    func anchors(a: [RepMarker], b: [RepMarker]) -> (a: TimeInterval, b: TimeInterval) {
        (-1, -1)
    }
}
