import Foundation

// STUB (tester, T1): compiling API only, bodies return [:]. The cv-engineer replaces the bodies.

/// Why a person's card shows the frame it does.
public enum CardFrameBasis: Sendable, Equatable {
    case deepestRep(window: ClosedRange<Int>)
    case clearest
}

/// The frame a person's picker card is cut from.
public struct CardFrame: Sendable, Equatable {
    public var frameIndex: Int
    public var basis: CardFrameBasis

    public init(frameIndex: Int, basis: CardFrameBasis) {
        self.frameIndex = frameIndex
        self.basis = basis
    }
}

extension SubjectSelection {
    public func cardFrames(for pickable: [TrackID], clipFrameCount: Int, config: Config = Config()) -> [TrackID: CardFrame] {
        [:]
    }

    public func cardFrames(for pickable: [TrackID], in candidates: CandidateSet, config: Config = Config()) -> [TrackID: CardFrame] {
        [:]
    }
}
