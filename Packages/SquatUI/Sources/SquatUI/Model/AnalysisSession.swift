import Foundation
import SquatCore
import SquatPipeline

/// Everything one finished analysis produced. Views never read this directly; they read
/// `ResultsPresentation`. Later milestones use `candidates`/`selection`/`choice` to re-select the
/// subject without re-running Vision and `selection.poseFrames(for:in:)` for playback overlays.
public struct AnalysisSession: Sendable, Equatable {
    /// The app-owned working copy of the video (inside the import workspace).
    public var videoURL: URL
    /// Stage-1 output (cheap, pixel-free).
    public var candidates: CandidateSet
    /// Subject tracks/scores and the automatic outcome (`.chosen` / `.ambiguous` / `.none`).
    public var selection: SubjectSelection
    /// The subject choice the report was computed for.
    public var choice: SubjectChoice
    /// Analysis plus diagnostics (`diagnostics.originalStartTime` keeps the timeline offset).
    public var report: PipelineReport
    /// Thresholds the report was computed with (formatter uses `minRepConfidence`).
    public var analyzerConfiguration: SquatAnalyzer.Configuration

    public init(
        videoURL: URL, candidates: CandidateSet, selection: SubjectSelection, choice: SubjectChoice,
        report: PipelineReport, analyzerConfiguration: SquatAnalyzer.Configuration
    ) {
        self.videoURL = videoURL
        self.candidates = candidates
        self.selection = selection
        self.choice = choice
        self.report = report
        self.analyzerConfiguration = analyzerConfiguration
    }

    /// The display<->source map of the analysed part (T3): `PlaybackTimeMap.make` over
    /// `report.diagnostics.analysisWindows`, `candidates.times` and `candidates.originalStartTime`. The identity
    /// when nothing was trimmed (no windows).
    var playbackTimeMap: PlaybackTimeMap {
        PlaybackTimeMap.make(
            windows: report.diagnostics.analysisWindows, times: candidates.times,
            timeOffset: candidates.originalStartTime)
    }
}
