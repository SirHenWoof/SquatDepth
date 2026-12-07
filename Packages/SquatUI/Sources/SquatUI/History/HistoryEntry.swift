import Foundation
import SquatCore
import SquatPipeline

// TODO(engineer): T3.2 stubs. Tests in HistoryStoreTests.swift define the contract. Codable wrappers live
// here (SquatCore must not depend on anything).

/// Codable form of `SubjectChoice`.
public enum StoredChoice: Codable, Sendable, Equatable {
    case automatic
    case track(Int)
    case point(x: Double, y: Double, frameIndex: Int)

    public init(_ choice: SubjectChoice) { self = .automatic }  // TODO(engineer)
    public var choice: SubjectChoice { .automatic }  // TODO(engineer)
}

/// Median anchor of the chosen track (Vision-normalized, y up) plus a frame whose detection is nearest it,
/// so a `.point(x:y:frameIndex:)` fallback finds the same person if track ids change.
public struct StoredAnchor: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var frameIndex: Int
    public init(x: Double, y: Double, frameIndex: Int) { self.x = x; self.y = y; self.frameIndex = frameIndex }
}

/// Codable form of `SquatAnalyzer.Configuration` (every field).
public struct StoredAnalyzerConfiguration: Codable, Sendable, Equatable {
    public init(_ configuration: SquatAnalyzer.Configuration) {}  // TODO(engineer)
    public var configuration: SquatAnalyzer.Configuration { SquatAnalyzer.Configuration() }  // TODO(engineer)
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

    public init(
        formatVersion: Int = HistoryEntry.currentFormatVersion, id: UUID, createdAt: Date, updatedAt: Date,
        pipelineVersion: Int, hasVideo: Bool, choice: StoredChoice, anchor: StoredAnchor?,
        analyzerConfiguration: StoredAnalyzerConfiguration, summary: HistoryRepSummary
    ) {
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
}

public enum HistoryStoreError: Error, Equatable, Sendable {
    case notFound
    case unreadable
    case notImplemented  // TODO(engineer): remove with the stubs
}
