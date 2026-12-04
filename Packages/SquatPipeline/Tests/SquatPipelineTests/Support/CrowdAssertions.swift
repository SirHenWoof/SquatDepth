import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Ground-truth comparison helpers for tracking/selection tests.
enum CrowdCheck {
    /// For each track: the ground-truth person of each detection (nil when it matches nobody).
    static func owners(of track: SubjectTrack, in crowd: SyntheticCrowd) -> [Int?] {
        track.frameIndices.map { f in track.detections[f].flatMap { crowd.personIndex(matching: $0.joints, frame: f) } }
    }

    /// The track whose detections belong to `person` (majority vote), if any.
    static func trackID(for person: Int, in tracks: [SubjectTrack], crowd: SyntheticCrowd) -> TrackID? {
        var best: (id: TrackID, hits: Int)?
        for t in tracks {
            let hits = owners(of: t, in: crowd).filter { $0 == person }.count
            if hits > 0, hits > (best?.hits ?? 0) { best = (t.id, hits) }
        }
        return best?.id
    }

    /// Every track is pure (one person), every person lives in exactly one track, and every detection
    /// of every present person is in a track. Returns a human-readable reason when violated.
    static func partitionProblem(_ tracks: [SubjectTrack], crowd: SyntheticCrowd) -> String? {
        var personToTracks: [Int: Set<TrackID>] = [:]
        var covered: [Int: Set<Int>] = [:]  // person -> frames covered
        for t in tracks {
            let own = owners(of: t, in: crowd)
            let people = Set(own.compactMap { $0 })
            if own.contains(where: { $0 == nil }) { return "track \(t.id) has a detection matching no person" }
            if people.count != 1 { return "track \(t.id) mixes people \(people.sorted())" }
            let p = people.first!
            personToTracks[p, default: []].insert(t.id)
            covered[p, default: []].formUnion(t.frameIndices)
        }
        for p in crowd.people.indices {
            let expected = Set((0..<crowd.frameCount).filter { crowd.isPresent(person: p, frame: $0) })
            if expected.isEmpty { continue }
            if (personToTracks[p]?.count ?? 0) != 1 { return "person \(p) is spread over tracks \(personToTracks[p]?.sorted() ?? [])" }
            if covered[p] != expected { return "person \(p) covered \(covered[p]?.count ?? 0) of \(expected.count) frames" }
        }
        return nil
    }

    /// Order-independent, id-independent form of a linking result.
    static func canonical(_ tracks: [SubjectTrack]) -> [[Int: PersonDetection]] {
        func key(_ t: SubjectTrack) -> (Int, Double) {
            let f = t.frameIndices.first ?? 0
            let xs = t.detections[f]?.joints.values.map(\.x) ?? []
            return (f, xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count))
        }
        return tracks.sorted { key($0) < key($1) }.map(\.detections)
    }

    /// PoseFrames expected for `person`, with hips/knees only (ignores nothing: full truth).
    static func frames(_ crowd: SyntheticCrowd, person: Int) -> [PoseFrame] { crowd.expectedPoseFrames(person: person) }
}

/// Shuffle seeds used for the order-independence properties.
let crowdShuffleSeeds: [UInt64] = Array(1...12)
