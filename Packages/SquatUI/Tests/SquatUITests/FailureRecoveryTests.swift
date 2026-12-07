import Foundation
import Testing
@testable import SquatUI

/// T1.7: every failure has a fitting action and honest copy.
@Suite("Failure recovery (T1.7)")
struct FailureRecoveryTests {
    private func name(_ f: AnalysisFailure) -> String { String(describing: f) }

    @Test func titlesAreExact() {
        #expect(FailureRecovery.chooseAnotherVideo.title == "Choose another video")
        #expect(FailureRecovery.freeUpSpace.title == "Free up space")
        #expect(FailureRecovery.tryAgain.title == "Try again")
        #expect(Copy.freeUpSpace == "Free up space")
    }

    @Test func notEnoughSpaceAlwaysOffersFreeUpSpace() {
        #expect(AnalysisFailure.notEnoughSpace.recovery(hasRetainedCopy: false) == .freeUpSpace)
        #expect(AnalysisFailure.notEnoughSpace.recovery(hasRetainedCopy: true) == .freeUpSpace)
    }

    @Test func tryAgainOnlyWhereARetainedCopyExists() {
        for f in AnalysisFailure.allCases {
            #expect(f.recovery(hasRetainedCopy: false) != .tryAgain, "\(name(f)) cannot retry without a copy")
        }
        #expect(AnalysisFailure.unexpected.recovery(hasRetainedCopy: true) == .tryAgain)
    }

    @Test func withoutACopyEverythingElseChoosesAnotherVideo() {
        for f in AnalysisFailure.allCases where f != .notEnoughSpace {
            #expect(f.recovery(hasRetainedCopy: false) == .chooseAnotherVideo, "\(name(f))")
        }
    }

    @Test func badInputsNeverOfferRetry() {
        // Retrying the same bad file cannot help.
        let bad = AnalysisFailure.allCases.filter { ["fileMissing", "noVideoTrack", "tooShort", "tooLong"].contains(name($0)) }
        #expect(bad.contains(.fileMissing))
        for f in bad { #expect(f.recovery(hasRetainedCopy: true) == .chooseAnotherVideo, "\(name(f))") }
    }

    @Test func couldNotImportHasNoCopyToRetry() {
        #expect(AnalysisFailure.couldNotImport.recovery(hasRetainedCopy: false) == .chooseAnotherVideo)
    }

    @Test func everyRecoveryTitleIsNonEmpty() {
        for r in FailureRecovery.allCases { #expect(!r.title.isEmpty) }
    }

    @Test func messageNeverPromisesRetryTheActionCannotDeliver() {
        for f in AnalysisFailure.allCases {
            for copy in [false, true] {
                let r = f.recovery(hasRetainedCopy: copy)
                let msg = f.userMessage.lowercased()
                if msg.contains("try again") {
                    #expect(r == .tryAgain || r == .freeUpSpace, "\(name(f)) copy=\(copy) says try again but offers \(r)")
                }
            }
        }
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

    @Test func interruptedCopyIsRealAndOffersAnalyzeAgain() {
        #expect(!Copy.interruptedTitle.isEmpty)
        #expect(Copy.interruptedMessage.lowercased().contains("background"))
        #expect(Copy.analyzeAgain == "Analyze again")
        #expect(Copy.interruptedMessage != Copy.failureUnexpected)
    }
}
