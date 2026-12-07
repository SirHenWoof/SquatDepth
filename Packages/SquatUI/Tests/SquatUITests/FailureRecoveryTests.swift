import Foundation
import SquatPipeline
import Testing
@testable import SquatUI

/// T1.7: every failure has a fitting action and honest copy.
/// - `notEnoughSpace` -> "Free up space"; every other failure -> "Choose another video".
/// - No "Try again" on the failure screen: a failure always discards the working copy (pinned below at the
///   view-model level), so the kept-copy action is "Analyze again" on the cancelled / interrupted screens.
/// - `tooShort` / `tooLong` (T1.4b): the clip itself is the problem, so "Choose another video".
@Suite("Failure recovery (T1.7)")
struct FailureRecoveryTests {
    private func name(_ f: AnalysisFailure) -> String { String(describing: f) }

    @Test func titlesAreExact() {
        #expect(FailureRecovery.chooseAnotherVideo.title == "Choose another video")
        #expect(FailureRecovery.freeUpSpace.title == "Free up space")
        #expect(Copy.freeUpSpace == "Free up space")
    }

    @Test func notEnoughSpaceOffersFreeUpSpace() {
        #expect(AnalysisFailure.notEnoughSpace.recovery == .freeUpSpace)
        #expect(AnalysisFailure.notEnoughSpace.actionTitle == "Free up space")
    }

    @Test(arguments: [
        AnalysisFailure.fileMissing, .unreadable, .noVideoTrack, .couldNotImport, .tooShort, .tooLong, .unexpected,
    ])
    func everyOtherFailureChoosesAnotherVideo(failure: AnalysisFailure) {
        #expect(failure.recovery == .chooseAnotherVideo)
        #expect(failure.actionTitle == "Choose another video")
    }

    @Test func actionTitleIsTheRealRecovery() {
        for f in AnalysisFailure.allCases { #expect(f.actionTitle == f.recovery.title, "\(name(f))") }
    }

    @Test func everyRecoveryTitleIsNonEmpty() {
        for r in FailureRecovery.allCases { #expect(!r.title.isEmpty) }
    }

    // MARK: Copy review

    @Test func noMessagePromisesARetryTheScreenCannotOffer() {
        for f in AnalysisFailure.allCases {
            #expect(!f.userMessage.lowercased().contains("try again"), "\(name(f)) says try again; the action is \(f.recovery)")
        }
    }

    @Test func notEnoughSpaceNamesTheStoragePathAndTheNextStep() {
        let m = Copy.failureNotEnoughSpace
        #expect(AnalysisFailure.notEnoughSpace.userMessage == m)
        #expect(m.contains("Settings > General > iPhone Storage"))
        #expect(m.contains("iPad Storage"))
        #expect(m.contains("then choose the video again."))
    }

    @Test func couldNotImportAndUnexpectedSendTheUserBackToChoosing() {
        #expect(Copy.failureCouldNotImport.contains("choose it again"))
        #expect(Copy.failureUnexpected.contains("Choose the video again, or choose another one."))
    }

    @Test func badInputMessagesDescribeTheFileNotARetry() {
        #expect(Copy.failureFileMissing.contains("moved or deleted"))
        #expect(Copy.failureUnreadable.contains("damaged or in an unsupported format"))
        #expect(Copy.failureNoVideoTrack.contains("doesn't contain any video"))
    }

    @Test func durationFailuresChooseAnotherVideo() {
        #expect(AnalysisFailure.tooShort.recovery == .chooseAnotherVideo)
        #expect(AnalysisFailure.tooLong.recovery == .chooseAnotherVideo)
    }

    @Test func messagesAreCleanSentences() {
        for f in AnalysisFailure.allCases {
            let m = f.userMessage
            #expect(m.hasSuffix(".") || m.hasSuffix("?"), "\(name(f))")
            for jargon in ["error", "AVFoundation", "Vision", "nil", "exception", "code "] {
                #expect(!m.contains(jargon), "\(name(f)) contains \(jargon)")
            }
        }
    }

    // MARK: Views

    @Test func failureViewShowsFreeUpSpaceForNotEnoughSpace() {
        let view = FailureView(failure: .notEnoughSpace, onChooseAnother: {})
        #expect(view.recovery == .freeUpSpace)
        #expect(view.actionTitle == "Free up space")
    }

    @Test func failureViewShowsChooseAnotherVideoForEveryOtherFailure() {
        for f in AnalysisFailure.allCases where f != .notEnoughSpace {
            #expect(FailureView(failure: f, onChooseAnother: {}).actionTitle == "Choose another video", "\(name(f))")
        }
    }

    @Test func interruptedScreenOffersAnalyzeAgainOnTheKeptCopy() {
        let actions = InterruptedView(onAnalyzeAgain: {}, onChooseAnother: {}).actions
        #expect(actions.primaryTitle == "Analyze again")
        #expect(actions.secondaryTitle == "Choose another video")
        // The message promises the kept copy that "Analyze again" re-runs.
        #expect(Copy.interruptedMessage.contains("Your video is still here."))
        #expect(Copy.interruptedMessage.contains("background"))
    }

    @Test func interruptedScreenWithoutACopyOnlyChoosesAnotherVideo() {
        let actions = InterruptedView(onAnalyzeAgain: nil, onChooseAnother: {}).actions
        #expect(actions.primaryTitle == "Choose another video")
        #expect(actions.secondaryTitle == nil)
    }

    @Test func cancelledScreenActionsFollowTheKeptCopy() {
        #expect(CancelledView(onAnalyzeAgain: {}, onChooseAnother: {}).actions.primaryTitle == "Analyze again")
        #expect(CancelledView(onAnalyzeAgain: nil, onChooseAnother: {}).actions.primaryTitle == "Choose another video")
    }
}

/// Why the failure screen has no "Try again": after any failure the working copy is gone and `retry()` cannot run.
@MainActor
@Suite("Failure leaves no copy to retry (T1.7)", .timeLimit(.minutes(1)))
struct FailureLeavesNoCopyTests {
    @Test(arguments: [
        VideoProcessorError.fileNotFound, .unreadable, .noVideoTrack,
    ])
    func aFailedRunHasNoRetainedCopy(error: VideoProcessorError) async {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        vm.importVideo(from: URL(fileURLWithPath: "/fake/picked.mov"))
        await analyzer.waitForCalls(1)
        analyzer.fail(error)
        await waitForPhase(vm, "failed") { $0.failure != nil }
        #expect(importer.discarded == [importer.copyURL(1)])
        #expect(!vm.canRetry)
        vm.retry()
        #expect(vm.phase.failure != nil, "retry is a no-op after a failure")
        #expect(analyzer.callCount == 1)
    }
}
