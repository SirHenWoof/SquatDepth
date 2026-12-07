import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

@Suite("FailureMapping")
struct FailureMappingTests {
    struct Boom: Error {}

    @Test(arguments: [
        (VideoProcessorError.fileNotFound, AnalysisFailure.fileMissing),
        (VideoProcessorError.unreadable, AnalysisFailure.unreadable),
        (VideoProcessorError.noVideoTrack, AnalysisFailure.noVideoTrack),
    ])
    func processorErrorsMap(error: VideoProcessorError, expected: AnalysisFailure) {
        #expect(FailureMapping.outcome(for: error) == .failure(expected))
    }

    @Test func cancellationIsAPhaseNotAFailure() {
        #expect(FailureMapping.outcome(for: CancellationError()) == .cancelled)
    }

    @Test func importErrorMapsToCouldNotImport() {
        #expect(FailureMapping.outcome(for: VideoImportError.copyFailed) == .failure(.couldNotImport))
    }

    @Test func anythingElseIsUnexpected() {
        #expect(FailureMapping.outcome(for: Boom()) == .failure(.unexpected))
        #expect(FailureMapping.outcome(for: URLError(.badURL)) == .failure(.unexpected))
    }

    @Test func analysisFailurePassesThrough() {
        #expect(FailureMapping.outcome(for: AnalysisFailure.noVideoTrack) == .failure(.noVideoTrack))
    }

    @Test(arguments: AnalysisFailure.allCases)
    func everyFailureHasMessageAndAction(failure: AnalysisFailure) {
        #expect(!failure.userMessage.isEmpty)
        #expect(failure.actionTitle == (failure == .notEnoughSpace ? "Free up space" : "Choose another video"))
    }

    @Test func messagesAreDistinctPerFailure() {
        let messages = AnalysisFailure.allCases.map(\.userMessage)
        #expect(Set(messages).count == messages.count)
    }

    @Test func messagesMatchCopy() {
        #expect(AnalysisFailure.fileMissing.userMessage == Copy.failureFileMissing)
        #expect(AnalysisFailure.unreadable.userMessage == Copy.failureUnreadable)
        #expect(AnalysisFailure.noVideoTrack.userMessage == Copy.failureNoVideoTrack)
        #expect(AnalysisFailure.couldNotImport.userMessage == Copy.failureCouldNotImport)
        #expect(AnalysisFailure.unexpected.userMessage == Copy.failureUnexpected)
    }
}

@Suite("FailureMapping not enough space (T1.1)")
struct NotEnoughSpaceMappingTests {
    @Test func insufficientSpaceMapsToNotEnoughSpace() {
        #expect(FailureMapping.outcome(for: VideoImportError.insufficientSpace) == .failure(.notEnoughSpace))
    }

    @Test func copyFailedStillMapsToCouldNotImport() {
        #expect(FailureMapping.outcome(for: VideoImportError.copyFailed) == .failure(.couldNotImport))
    }

    @Test func notEnoughSpaceMessageIsRealAndMentionsSpace() {
        let message = AnalysisFailure.notEnoughSpace.userMessage
        #expect(message == Copy.failureNotEnoughSpace)
        #expect(!message.isEmpty)
        #expect(message.lowercased().contains("space"))
        #expect(message != AnalysisFailure.couldNotImport.userMessage)
    }
}

@Suite("FailureMapping tooShort/tooLong (T1.4b)")
struct TooShortTooLongMappingTests {
    @Test func passThrough() {
        #expect(FailureMapping.outcome(for: AnalysisFailure.tooShort) == .failure(.tooShort))
        #expect(FailureMapping.outcome(for: AnalysisFailure.tooLong) == .failure(.tooLong))
    }

    @Test func messagesMatchCopyAndNameTheLimit() {
        #expect(AnalysisFailure.tooShort.userMessage == Copy.failureTooShort)
        #expect(AnalysisFailure.tooLong.userMessage == Copy.failureTooLong)
        #expect(Copy.failureTooShort.contains("2 seconds"))
        #expect(Copy.failureTooLong.contains("10 minutes"))
        #expect(AnalysisFailure.tooShort.actionTitle == "Choose another video")
        #expect(AnalysisFailure.tooLong.actionTitle == "Choose another video")
    }
}
