import Foundation
import SquatCore
import SquatPipeline

// Codable wrappers for history entries live here (SquatCore and SquatPipeline stay free of persistence).

/// Codable form of `SubjectChoice`.
public enum StoredChoice: Codable, Sendable, Equatable {
    case automatic
    case track(Int)
    case point(x: Double, y: Double, frameIndex: Int)

    public init(_ choice: SubjectChoice) {
        switch choice {
        case .automatic: self = .automatic
        case let .track(id): self = .track(id)
        case let .point(x, y, frameIndex): self = .point(x: x, y: y, frameIndex: frameIndex)
        }
    }

    public var choice: SubjectChoice {
        switch self {
        case .automatic: .automatic
        case let .track(id): .track(id)
        case let .point(x, y, frameIndex): .point(x: x, y: y, frameIndex: frameIndex)
        }
    }
}

/// Median anchor of the chosen track (Vision-normalized, y up) plus a frame whose detection is nearest it,
/// so a `.point(x:y:frameIndex:)` fallback finds the same person if track ids change.
public struct StoredAnchor: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var frameIndex: Int
    public init(x: Double, y: Double, frameIndex: Int) { self.x = x; self.y = y; self.frameIndex = frameIndex }
}

/// Codable form of `SquatAnalyzer.Configuration` (every field). Keys missing from older JSON decode to the
/// current defaults, so adding a field later does not make existing entries unreadable.
public struct StoredAnalyzerConfiguration: Codable, Sendable, Equatable {
    public var configuration: SquatAnalyzer.Configuration

    public init(_ configuration: SquatAnalyzer.Configuration) { self.configuration = configuration }

    private enum CodingKeys: String, CodingKey {
        case validConfidence, depthBand, topOfKneeOffset, smoothingWindow, maxInterpolationGap, minExcursion
        case phaseFraction, minRepSeparation, minRepConfidence, minValidFraction, minSideCoverage, frontViewRatio
        case frontViewFrameFraction, bottomWindow, minFrames, minOverallConfidence, maxRepKneeAngleDegrees
        case minDepthHoldFrames, minDepthHoldSeconds
        // Pipeline 2. Entries saved before it lack these keys and decode to the defaults; they were measured
        // under pipeline 1, so the version mismatch re-measures them anyway.
        case trimToSquats, trimPadding
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var v = SquatAnalyzer.Configuration()
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let decoded = try c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        try read(.validConfidence, &v.validConfidence)
        try read(.depthBand, &v.depthBand)
        try read(.topOfKneeOffset, &v.topOfKneeOffset)
        try read(.smoothingWindow, &v.smoothingWindow)
        try read(.maxInterpolationGap, &v.maxInterpolationGap)
        try read(.minExcursion, &v.minExcursion)
        try read(.phaseFraction, &v.phaseFraction)
        try read(.minRepSeparation, &v.minRepSeparation)
        try read(.minRepConfidence, &v.minRepConfidence)
        try read(.minValidFraction, &v.minValidFraction)
        try read(.minSideCoverage, &v.minSideCoverage)
        try read(.frontViewRatio, &v.frontViewRatio)
        try read(.frontViewFrameFraction, &v.frontViewFrameFraction)
        try read(.bottomWindow, &v.bottomWindow)
        try read(.minFrames, &v.minFrames)
        try read(.minOverallConfidence, &v.minOverallConfidence)
        try read(.maxRepKneeAngleDegrees, &v.maxRepKneeAngleDegrees)
        try read(.minDepthHoldFrames, &v.minDepthHoldFrames)
        try read(.minDepthHoldSeconds, &v.minDepthHoldSeconds)
        try read(.trimToSquats, &v.trimToSquats)
        try read(.trimPadding, &v.trimPadding)
        configuration = v
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let v = configuration
        try c.encode(v.validConfidence, forKey: .validConfidence)
        try c.encode(v.depthBand, forKey: .depthBand)
        try c.encode(v.topOfKneeOffset, forKey: .topOfKneeOffset)
        try c.encode(v.smoothingWindow, forKey: .smoothingWindow)
        try c.encode(v.maxInterpolationGap, forKey: .maxInterpolationGap)
        try c.encode(v.minExcursion, forKey: .minExcursion)
        try c.encode(v.phaseFraction, forKey: .phaseFraction)
        try c.encode(v.minRepSeparation, forKey: .minRepSeparation)
        try c.encode(v.minRepConfidence, forKey: .minRepConfidence)
        try c.encode(v.minValidFraction, forKey: .minValidFraction)
        try c.encode(v.minSideCoverage, forKey: .minSideCoverage)
        try c.encode(v.frontViewRatio, forKey: .frontViewRatio)
        try c.encode(v.frontViewFrameFraction, forKey: .frontViewFrameFraction)
        try c.encode(v.bottomWindow, forKey: .bottomWindow)
        try c.encode(v.minFrames, forKey: .minFrames)
        try c.encode(v.minOverallConfidence, forKey: .minOverallConfidence)
        try c.encode(v.maxRepKneeAngleDegrees, forKey: .maxRepKneeAngleDegrees)
        try c.encode(v.minDepthHoldFrames, forKey: .minDepthHoldFrames)
        try c.encode(v.minDepthHoldSeconds, forKey: .minDepthHoldSeconds)
        try c.encode(v.trimToSquats, forKey: .trimToSquats)
        try c.encode(v.trimPadding, forKey: .trimPadding)
    }
}

/// Rep counts shown in the history list without loading candidates.
public struct HistoryRepSummary: Codable, Sendable, Equatable {
    public var total: Int
    public var passed: Int
    public var failed: Int
    public var uncertain: Int
    public init(total: Int, passed: Int, failed: Int, uncertain: Int) {
        self.total = total; self.passed = passed; self.failed = failed; self.uncertain = uncertain
    }
}

/// The source-time segments (seconds, `[start, end)` pairs in source player time) the saved `video.mov` holds,
/// in file order (T4a). Present only when the video was trimmed; absent keys decode to nil.
public struct StoredTrimmedVideo: Codable, Sendable, Equatable {
    /// `[start, end]` pairs.
    public var segments: [[Double]]
    public init(segments: [[Double]]) { self.segments = segments }
    public init(ranges: [Range<TimeInterval>]) { self.segments = ranges.map { [$0.lowerBound, $0.upperBound] } }
    /// The segments as ranges; malformed pairs (not exactly two finite values, start >= end) are dropped.
    public var ranges: [Range<TimeInterval>] {
        segments.compactMap { pair in
            guard pair.count == 2, pair[0].isFinite, pair[1].isFinite, pair[0] < pair[1] else { return nil }
            return pair[0]..<pair[1]
        }
    }
}

/// `entry.json`: everything `list()` needs. Never contains paths or the user's name.
public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public static let currentFormatVersion = 1
    public var formatVersion: Int
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    /// `PipelineVersion.current` when the entry was last measured.
    public var pipelineVersion: Int
    public var hasVideo: Bool
    public var choice: StoredChoice
    public var anchor: StoredAnchor?
    public var analyzerConfiguration: StoredAnalyzerConfiguration
    public var summary: HistoryRepSummary
    /// Set when `video.mov` holds only the analysed part of the clip (T4a); nil for a full clone or no video.
    public var trimmedVideo: StoredTrimmedVideo? = nil

    public init(
        formatVersion: Int = HistoryEntry.currentFormatVersion, id: UUID, createdAt: Date, updatedAt: Date,
        pipelineVersion: Int, hasVideo: Bool, choice: StoredChoice, anchor: StoredAnchor?,
        analyzerConfiguration: StoredAnalyzerConfiguration, summary: HistoryRepSummary,
        trimmedVideo: StoredTrimmedVideo? = nil
    ) {
        self.trimmedVideo = trimmedVideo
        self.formatVersion = formatVersion; self.id = id; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.pipelineVersion = pipelineVersion; self.hasVideo = hasVideo; self.choice = choice
        self.anchor = anchor; self.analyzerConfiguration = analyzerConfiguration; self.summary = summary
    }
}

/// A directory in the history root that could not be read as an entry. Never auto-deleted.
public struct UnreadableHistoryEntry: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case corrupt
        case unsupportedVersion(Int)
    }
    /// Directory name.
    public var directoryName: String
    public var reason: Reason
    public var bytes: Int64
    public init(directoryName: String, reason: Reason, bytes: Int64) {
        self.directoryName = directoryName; self.reason = reason; self.bytes = bytes
    }
}

public enum HistoryListing: Sendable, Equatable {
    case entry(HistoryEntry)
    case unreadable(UnreadableHistoryEntry)
}

/// Result of `HistoryStore.load`.
public struct LoadedHistoryEntry: Sendable, Equatable {
    public var entry: HistoryEntry
    /// `session.videoURL` is `video.mov` inside the entry directory when `videoURL != nil`, else a
    /// placeholder that does not exist.
    public var session: AnalysisSession
    public var videoURL: URL?
    /// True when `entry.pipelineVersion` differed from the store's current version.
    public var remeasured: Bool
    /// Source-time segments `video.mov` holds (`entry.trimmedVideo`), nil when the video is a full clone or absent.
    public var savedSegments: [Range<TimeInterval>]? { entry.trimmedVideo?.ranges }
}

public enum HistoryStoreError: Error, Equatable, Sendable {
    case notFound
    case unreadable
}
