import Foundation
import Testing
@testable import SquatUI

private func compareMarkers(_ reps: [(Int, TimeInterval)]) -> [RepMarker] {
    reps.map { RepMarker(repNumber: $0.0, bottomTime: $0.1, startTime: nil, endTime: nil, kind: .depthMet) }
}

private func comparePair(_ a: Int?, _ b: Int?) -> CompareRepPair { CompareRepPair(a: a, b: b) }

private func compareClose(_ x: TimeInterval, _ y: TimeInterval) -> Bool { abs(x - y) < 0.001 }

@Suite("Compare slot state")
struct CompareSlotStateTests {
    @Test(arguments: [false, true], [false, true])
    func everyPhase(isWaiting: Bool, canRetry: Bool) {
        let session = Fixtures.session()
        func state(_ phase: Phase) -> CompareSlotState {
            .make(phase: phase, isWaiting: isWaiting, canRetry: canRetry)
        }
        #expect(state(.idle) == .empty)
        #expect(state(.importing) == .preparing)
        #expect(state(.processing(progress: 0)) == (isWaiting ? .waiting : .analyzing(0)))
        #expect(state(.processing(progress: 0.4)) == (isWaiting ? .waiting : .analyzing(0.4)))
        #expect(state(.processing(progress: 1)) == (isWaiting ? .waiting : .analyzing(1)))
        #expect(state(.results(session)) == .ready)
        #expect(state(.choosingPerson(session, returnTo: nil)) == .choosingPerson)
        #expect(state(.choosingPerson(session, returnTo: session)) == .choosingPerson)
        for failure in AnalysisFailure.allCases {
            #expect(state(.failed(failure)) == .failed(failure))
        }
        #expect(state(.cancelled) == .cancelled(canRetry: canRetry))
        #expect(state(.interrupted) == .interrupted(canRetry: canRetry))
    }
}

@Suite("Compare alignment")
struct CompareAlignmentTests {
    private let a = compareMarkers([(1, 2.5), (2, 6), (3, 9)])
    private let b = compareMarkers([(1, 4), (2, 8.5)])

    @Test func defaultIsRepOneWithRepOne() {
        #expect(CompareAlignment.standard(a: a, b: b) == .reps(a: 1, b: 1))
    }

    @Test func defaultIsStartsWithoutRepOneOnBothSides() {
        // A trimmed or saved clip can lose rep 1's marker while later reps keep theirs.
        let noFirst = compareMarkers([(2, 6), (3, 9)])
        #expect(CompareAlignment.standard(a: noFirst, b: b) == .starts)
        #expect(CompareAlignment.standard(a: a, b: noFirst) == .starts)
        #expect(CompareAlignment.standard(a: [], b: b) == .starts)
        #expect(CompareAlignment.standard(a: a, b: []) == .starts)
        #expect(CompareAlignment.standard(a: [], b: []) == .starts)
    }

    @Test func validity() {
        #expect(CompareAlignment.starts.isValid(a: a, b: b))
        #expect(CompareAlignment.starts.isValid(a: [], b: []))
        #expect(CompareAlignment.reps(a: 3, b: 2).isValid(a: a, b: b))
        #expect(CompareAlignment.reps(a: 1, b: 1).isValid(a: a, b: b))
        #expect(!CompareAlignment.reps(a: 4, b: 1).isValid(a: a, b: b))
        #expect(!CompareAlignment.reps(a: 1, b: 3).isValid(a: a, b: b))
        #expect(!CompareAlignment.reps(a: 0, b: 1).isValid(a: a, b: b))
        #expect(!CompareAlignment.reps(a: 1, b: 1).isValid(a: [], b: b))
        // By rep number, not by position in the list.
        let gap = compareMarkers([(2, 6), (3, 9)])
        #expect(CompareAlignment.reps(a: 3, b: 1).isValid(a: gap, b: b))
        #expect(!CompareAlignment.reps(a: 1, b: 1).isValid(a: gap, b: b))
    }

    @Test func anchorsAreTheChosenBottoms() {
        var anchors = CompareAlignment.reps(a: 3, b: 2).anchors(a: a, b: b)
        #expect(anchors.a == 9 && anchors.b == 8.5)
        anchors = CompareAlignment.reps(a: 3, b: 1).anchors(a: compareMarkers([(2, 6), (3, 9)]), b: b)
        #expect(anchors.a == 9 && anchors.b == 4)
    }

    @Test func startsAndInvalidAnchorAtZero() {
        for alignment in [CompareAlignment.starts, .reps(a: 4, b: 1), .reps(a: 1, b: 3)] {
            let anchors = alignment.anchors(a: a, b: b)
            #expect(anchors.a == 0 && anchors.b == 0, "\(alignment)")
        }
    }
}

@Suite("Compare timeline")
struct CompareTimelineTests {
    @Test func unionAroundTheAnchors() {
        let t = CompareTimeline(durationA: 10, durationB: 6, anchorA: 4, anchorB: 1)
        #expect(t.startTime(.a) == 0 && t.endTime(.a) == 10)
        #expect(t.startTime(.b) == 3 && t.endTime(.b) == 9)
        #expect(t.duration == 10)
        // The later-starting side can also be the one that ends last.
        let longer = CompareTimeline(durationA: 10, durationB: 12, anchorA: 4, anchorB: 1)
        #expect(longer.duration == 15)
        // Mirrored: B leads.
        let mirrored = CompareTimeline(durationA: 6, durationB: 10, anchorA: 1, anchorB: 4)
        #expect(mirrored.startTime(.a) == 3 && mirrored.startTime(.b) == 0 && mirrored.duration == 10)
    }

    @Test func anchorsMeetAtTheSameSharedTime() {
        let t = CompareTimeline(durationA: 10, durationB: 6, anchorA: 4, anchorB: 1)
        #expect(t.displayTime(.a, at: 4) == 4)
        #expect(t.displayTime(.b, at: 4) == 1)
        #expect(t.sharedTime(.a, displayTime: 4) == 4)
        #expect(t.sharedTime(.b, displayTime: 1) == 4)
    }

    @Test func holdsFirstAndLastFrames() {
        let t = CompareTimeline(durationA: 10, durationB: 6, anchorA: 4, anchorB: 1)
        #expect(t.hold(.b, at: 0) == .first)
        #expect(t.displayTime(.b, at: 0) == 0)
        #expect(t.hold(.b, at: 2.9) == .first)
        #expect(t.hold(.b, at: 3) == nil)
        #expect(t.hold(.b, at: 9) == nil)
        #expect(t.hold(.b, at: 9.1) == .last)
        #expect(t.displayTime(.b, at: 9.5) == 6)
        #expect(t.hold(.a, at: 0) == nil)
        #expect(t.hold(.a, at: 10) == nil)
        #expect(t.hold(.a, at: 11) == .last)
        #expect(t.displayTime(.a, at: 11) == 10)
        #expect(t.hold(.a, at: -1) == .first)
        #expect(t.displayTime(.a, at: -1) == 0)
    }

    @Test func anchorsOutsideTheClipAreNotClamped() {
        // A nudge can push B's anchor below zero.
        let nudged = CompareTimeline(durationA: 5, durationB: 5, anchorA: 1, anchorB: -0.5)
        #expect(nudged.startTime(.a) == 0 && nudged.startTime(.b) == 1.5 && nudged.duration == 6.5)
        let bothNegative = CompareTimeline(durationA: 5, durationB: 5, anchorA: -0.25, anchorB: -0.5)
        #expect(bothNegative.startTime(.a) == 0 && bothNegative.startTime(.b) == 0.25)
        let past = CompareTimeline(durationA: 5, durationB: 5, anchorA: 8, anchorB: 0)
        #expect(past.startTime(.b) == 8 && past.duration == 13)
    }

    @Test(arguments: [(0.0, 0.0), (4.0, 1.0), (1.0 / 3, 7.0 / 30), (2.0, -0.1)])
    func roundTripsWithinAMillisecond(anchors: (Double, Double)) {
        let t = CompareTimeline(durationA: 9.97, durationB: 30000.0 / 1001, anchorA: anchors.0, anchorB: anchors.1)
        for side in CompareSide.allCases {
            var display = 0.0
            let length = t.endTime(side) - t.startTime(side)
            #expect(length > 9)
            while display <= length {
                let shared = t.sharedTime(side, displayTime: display)
                #expect(compareClose(t.displayTime(side, at: shared), display))
                #expect(compareClose(t.sharedTime(side, displayTime: t.displayTime(side, at: shared)), shared))
                display += 0.0371
            }
        }
    }

    @Test func unknownAndBadDurationsCountAsZero() {
        for bad: TimeInterval? in [nil, 0, -3, .nan] {
            let both = CompareTimeline(durationA: bad, durationB: bad, anchorA: 0, anchorB: 0)
            #expect(both.duration == 0, "\(String(describing: bad))")
            #expect(both.displayTime(.a, at: 2) == 0)
            let one = CompareTimeline(durationA: 8, durationB: bad, anchorA: 3, anchorB: 1)
            #expect(one.startTime(.b) == 2 && one.endTime(.b) == 2 && one.duration == 8)
            #expect(one.hold(.b, at: 1) == .first)
            #expect(one.hold(.b, at: 2) == nil)
            #expect(one.hold(.b, at: 3) == .last)
            #expect(one.displayTime(.b, at: 3) == 0)
        }
    }

    @Test(arguments: [TimeInterval.nan, .infinity, -.infinity])
    func nonFiniteAnchorsAndTimesCountAsZero(bad: TimeInterval) {
        let t = CompareTimeline(durationA: 10, durationB: 6, anchorA: 4, anchorB: bad)
        let zero = CompareTimeline(durationA: 10, durationB: 6, anchorA: 4, anchorB: 0)
        #expect(t.startTime(.b) == zero.startTime(.b) && t.duration == zero.duration)
        #expect(t.startTime(.b) == 4)
        #expect(t.displayTime(.a, at: bad) == 0)
        #expect(t.hold(.a, at: bad) == nil)
        #expect(t.hold(.b, at: bad) == .first)
        #expect(t.sharedTime(.b, displayTime: bad) == 4)
    }

    @Test func nothingIsNegativeOrNaN() {
        let t = CompareTimeline(durationA: .nan, durationB: 6, anchorA: .nan, anchorB: -2)
        for side in CompareSide.allCases {
            for time in [-5, 0, 3, 100, TimeInterval.nan] {
                for value in [t.duration, t.startTime(side), t.endTime(side), t.displayTime(side, at: time),
                              t.sharedTime(side, displayTime: time)] {
                    #expect(value.isFinite && value >= 0)
                }
            }
        }
    }
}

@Suite("Compare rep pairing")
struct CompareRepPairingTests {
    private func pairs(_ a: Int, _ b: Int, _ alignment: CompareAlignment) -> [CompareRepPair] {
        CompareRepPairing.pairs(countA: a, countB: b, alignment: alignment)
    }

    @Test func equalCountsPairInOrder() {
        let expected = [comparePair(1, 1), comparePair(2, 2), comparePair(3, 3)]
        #expect(pairs(3, 3, .starts) == expected)
        #expect(pairs(3, 3, .reps(a: 1, b: 1)) == expected)
        #expect(pairs(3, 3, .reps(a: 2, b: 2)) == expected)
    }

    @Test func offsetsKeepLeftoversOnBothSides() {
        #expect(pairs(3, 3, .reps(a: 2, b: 1))
            == [comparePair(1, nil), comparePair(2, 1), comparePair(3, 2), comparePair(nil, 3)])
        #expect(pairs(3, 4, .reps(a: 1, b: 3))
            == [comparePair(nil, 1), comparePair(nil, 2), comparePair(1, 3), comparePair(2, 4), comparePair(3, nil)])
    }

    @Test func offsetPastBothListsGivesOnlyUnpairedRows() {
        #expect(pairs(2, 2, .reps(a: 5, b: 1))
            == [comparePair(1, nil), comparePair(2, nil), comparePair(nil, 1), comparePair(nil, 2)])
    }

    @Test func unequalAndZeroCounts() {
        #expect(pairs(3, 1, .starts) == [comparePair(1, 1), comparePair(2, nil), comparePair(3, nil)])
        #expect(pairs(1, 3, .starts) == [comparePair(1, 1), comparePair(nil, 2), comparePair(nil, 3)])
        #expect(pairs(0, 2, .starts) == [comparePair(nil, 1), comparePair(nil, 2)])
        #expect(pairs(2, 0, .reps(a: 1, b: 1)) == [comparePair(1, nil), comparePair(2, nil)])
        #expect(pairs(0, 0, .starts) == [])
    }

    @Test func everyRepAppearsExactlyOnceInOrder() {
        for countA in 0...4 {
            for countB in 0...4 {
                for x in 1...5 {
                    for y in 1...5 {
                        let rows = pairs(countA, countB, .reps(a: x, b: y))
                        let label: Comment = "\(countA), \(countB), \(x)-\(y)"
                        #expect(rows.compactMap(\.a) == Array(1..<(countA + 1)), label)
                        #expect(rows.compactMap(\.b) == Array(1..<(countB + 1)), label)
                        // Positions on A's numbering strictly increase; paired rows keep the offset.
                        let positions = rows.map { $0.a ?? (($0.b ?? 0) + x - y) }
                        #expect(zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 }, label)
                        #expect(rows.allSatisfy { r in r.a == nil || r.b == nil || r.a! - r.b! == x - y }, label)
                    }
                }
            }
        }
    }
}
