import Foundation
import SquatPipeline

/// A user-presentable reason a run failed. (Cancellation is a `Phase`, not a failure.)
public enum AnalysisFailure: Error, Sendable, Equatable, CaseIterable {
    /// `VideoProcessorError.fileNotFound`.
    case fileMissing
    /// `VideoProcessorError.unreadable`.
    case unreadable
    /// `VideoProcessorError.noVideoTrack`.
    case noVideoTrack
    /// `VideoImportError.copyFailed` (copy into the workspace failed).
    case couldNotImport
    /// `VideoImportError.insufficientSpace` (not enough free space to copy the video into the workspace).
    case notEnoughSpace
    /// Clip shorter than `VideoProbe.minDuration` (2 s); thrown by `LiveVideoAnalyzer` after the probe.
    case tooShort
    /// Clip longer than `VideoProbe.maxDuration` (10 min); thrown by `LiveVideoAnalyzer` after the probe.
    case tooLong
    /// Anything else.
    case unexpected

    /// Plain-language explanation (from `Copy`). Never empty.
    public var userMessage: String {
        switch self {
        case .fileMissing: Copy.failureFileMissing
        case .unreadable: Copy.failureUnreadable
        case .noVideoTrack: Copy.failureNoVideoTrack
        case .couldNotImport: Copy.failureCouldNotImport
        case .notEnoughSpace: Copy.failureNotEnoughSpace
        case .tooShort: Copy.failureTooShort
        case .tooLong: Copy.failureTooLong
        case .unexpected: Copy.failureUnexpected
        }
    }
    /// Title of the failure screen's one action (`recovery.title`). Never empty.
    public var actionTitle: String { recovery.title }

    /// The action that fits this failure (T1.7).
    /// - `notEnoughSpace` -> `.freeUpSpace`: the message names where to free space; the button returns to the start
    ///   screen (iOS has no public link to Storage settings).
    /// - Everything else -> `.chooseAnotherVideo`. A failure always discards the working copy
    ///   (`AnalysisViewModel`), so there is nothing to re-run: the retained-copy action ("Analyze again") lives on
    ///   the cancelled and interrupted screens only, where the copy is kept.
    ///   `tooShort` / `tooLong` included: the clip itself is the problem, so the user must pick a different one.
    /// Exhaustive on purpose: a new case must pick its action here.
    public var recovery: FailureRecovery {
        switch self {
        case .notEnoughSpace: .freeUpSpace
        case .fileMissing, .unreadable, .noVideoTrack, .couldNotImport, .tooShort, .tooLong, .unexpected:
            .chooseAnotherVideo
        }
    }
}

/// The recovery action offered on the failure screen. Both return to the start screen; only the wording differs.
public enum FailureRecovery: Sendable, Equatable, CaseIterable {
    case chooseAnotherVideo
    case freeUpSpace

    /// Button title from `Copy`.
    public var title: String {
        switch self {
        case .chooseAnotherVideo: Copy.chooseAnotherVideo
        case .freeUpSpace: Copy.freeUpSpace
        }
    }
}

/// What an error thrown by the services means for the phase machine.
public enum FailureOutcome: Sendable, Equatable {
    /// `CancellationError` -> `.cancelled` phase.
    case cancelled
    case failure(AnalysisFailure)
}

/// Maps service errors to outcomes.
public enum FailureMapping {
    /// `VideoProcessorError.fileNotFound` -> `.fileMissing`; `.unreadable` -> `.unreadable`;
    /// `.noVideoTrack` -> `.noVideoTrack`; `CancellationError` -> `.cancelled`;
    /// `VideoImportError.insufficientSpace` -> `.notEnoughSpace`; `.copyFailed` -> `.couldNotImport`; an `AnalysisFailure` (incl. `.tooShort`/`.tooLong`) passes through; anything else -> `.unexpected`.
    public static func outcome(for error: Error) -> FailureOutcome {
        if error is CancellationError { return .cancelled }
        if let failure = error as? AnalysisFailure { return .failure(failure) }
        if let importError = error as? VideoImportError {
            switch importError {
            case .insufficientSpace: return .failure(.notEnoughSpace)
            case .copyFailed: return .failure(.couldNotImport)
            }
        }
        if let processorError = error as? VideoProcessorError {
            switch processorError {
            case .fileNotFound: return .failure(.fileMissing)
            case .unreadable: return .failure(.unreadable)
            case .noVideoTrack: return .failure(.noVideoTrack)
            }
        }
        return .failure(.unexpected)
    }
}
