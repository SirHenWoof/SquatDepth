import Foundation

/// What lines up between the two videos. Marker lists are `PlaybackModel.displayMarkers` (display time).
enum CompareAlignment: Sendable, Equatable {
    case starts
    /// `RepMarker.repNumber` on each side.
    case reps(a: Int, b: Int)

    /// `.reps(1, 1)` when both lists have rep 1, else `.starts`.
    static func standard(a: [RepMarker], b: [RepMarker]) -> CompareAlignment {
        let firstReps = CompareAlignment.reps(a: 1, b: 1)
        return firstReps.isValid(a: a, b: b) ? firstReps : .starts
    }

    /// `.starts` is always valid; `.reps` needs both rep numbers present.
    func isValid(a: [RepMarker], b: [RepMarker]) -> Bool {
        switch self {
        case .starts: true
        case .reps: chosenMarkers(a: a, b: b) != nil
        }
    }

    /// Each side's `bottomTime` of the chosen rep; `(0, 0)` for `.starts` or when invalid.
    func anchors(a: [RepMarker], b: [RepMarker]) -> (a: TimeInterval, b: TimeInterval) {
        guard let chosen = chosenMarkers(a: a, b: b) else { return (0, 0) }
        return (chosen.a.bottomTime, chosen.b.bottomTime)
    }

    /// By rep number, not by position: a trimmed or saved clip can lack some markers.
    private func chosenMarkers(a: [RepMarker], b: [RepMarker]) -> (a: RepMarker, b: RepMarker)? {
        guard case let .reps(repA, repB) = self,
              let markerA = a.first(where: { $0.repNumber == repA }),
              let markerB = b.first(where: { $0.repNumber == repB }) else { return nil }
        return (markerA, markerB)
    }
}
