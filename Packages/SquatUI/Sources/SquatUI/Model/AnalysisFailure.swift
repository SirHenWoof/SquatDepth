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
        case .unexpected: Copy.failureUnexpected
        }
    }
    /// Title of the recovery action ("Choose another video"). Never empty.
    public var actionTitle: String { Copy.chooseAnotherVideo }

    /// The action that fits this failure. `hasRetainedCopy` is true when the working copy of the video is still kept.
    /// TODO(engineer): T1.7 (notEnoughSpace -> freeUpSpace; tryAgain only where a retained copy helps; else chooseAnotherVideo).
    public func recovery(hasRetainedCopy: Bool) -> FailureRecovery { .chooseAnotherVideo }
}

/// The recovery action offered on the failure screen.
public enum FailureRecovery: Sendable, Equatable, CaseIterable {
    case chooseAnotherVideo
    case freeUpSpace
    case tryAgain

    /// Button title from `Copy`. TODO(engineer): T1.7.
    public var title: String { Copy.chooseAnotherVideo }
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
    /// `VideoImportError.insufficientSpace` -> `.notEnoughSpace`; `.copyFailed` -> `.couldNotImport`; an `AnalysisFailure` passes through; anything else -> `.unexpected`.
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
