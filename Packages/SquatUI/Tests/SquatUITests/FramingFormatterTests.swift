import Foundation
import SquatCore
import Testing
@testable import SquatUI
#if canImport(AppKit)
import AppKit
#endif

/// M5 C10: `FramingFormatter` maps every `FramingStatus` to distinct text, a distinct symbol and a tone (colour is
/// never the only signal), advice only (D4). Also the recorder copy: countdown, elapsed time, warnings, buttons,
/// permission and interruption prompts.
@Suite("FramingFormatter")
struct FramingFormatterTests {
    static let allStatuses: [FramingStatus] = [.waiting, .ready] + FramingIssue.allCases.map { .issue($0) }

    // MARK: Every status

    @Test func everyIssueMapsToANonEmptyDistinctTitleAndSymbol() {
        let entries = FramingIssue.allCases.map { FramingFormatter.present(.issue($0)) }
        #expect(entries.count == 8)
        for (issue, entry) in zip(FramingIssue.allCases, entries) {
            #expect(!entry.title.isEmpty, "\(issue) title")
            #expect(!entry.detail.isEmpty, "\(issue) detail")
            #expect(!entry.symbolName.isEmpty, "\(issue) symbol")
        }
        #expect(Set(entries.map(\.title)).count == entries.count, "titles must be distinct")
        #expect(Set(entries.map(\.detail)).count == entries.count, "details must be distinct")
        #expect(Set(entries.map(\.symbolName)).count == entries.count, "symbols must be distinct")
    }

    /// Distinct across ALL statuses, including ready and waiting.
    @Test func everyStatusHasDistinctTitleDetailSymbolAndAccessibilityLabel() {
        let entries = Self.allStatuses.map(FramingFormatter.present)
        #expect(entries.count == 10)
        #expect(Set(entries.map(\.title)).count == 10)
        #expect(Set(entries.map(\.detail)).count == 10)
        #expect(Set(entries.map(\.symbolName)).count == 10)
        #expect(Set(entries.map(\.accessibilityLabel)).count == 10)
        #expect(!entries.map(\.symbolName).contains(""))
    }

    @Test(arguments: [
        (FramingIssue.noPerson, "No one in view", "Step into the frame."),
        (.headOrFeetCutOff, "Body cut off", "Get your whole body in the frame."),
        (.tooFar, "Too far", "Move closer to the camera."),
        (.tooClose, "Too close", "Step back from the camera."),
        (.facingCamera, "Turn sideways", "Side-on or 45\u{00B0} gives the best depth reading."),
        (.otherPerson, "Someone else in view", "Ask others to step out of view."),
        (.poorVisibility, "Hard to see you", "Add light or move out of shadow."),
        (.phoneTilted, "Phone tilted", "Level the phone."),
    ])
    func issueWording(issue: FramingIssue, title: String, detail: String) {
        let p = FramingFormatter.present(.issue(issue))
        #expect(p.title == title)
        #expect(p.detail == detail)
    }

    @Test func issuesUseCopyConstants() {
        let expected: [FramingIssue: (String, String, String)] = [
            .noPerson: (Copy.framingNoPersonTitle, Copy.framingNoPersonDetail, Copy.framingSymbolNoPerson),
            .headOrFeetCutOff: (Copy.framingCutOffTitle, Copy.framingCutOffDetail, Copy.framingSymbolCutOff),
            .tooFar: (Copy.framingTooFarTitle, Copy.framingTooFarDetail, Copy.framingSymbolTooFar),
            .tooClose: (Copy.framingTooCloseTitle, Copy.framingTooCloseDetail, Copy.framingSymbolTooClose),
            .facingCamera: (Copy.framingFacingCameraTitle, Copy.framingFacingCameraDetail, Copy.framingSymbolFacingCamera),
            .otherPerson: (Copy.framingOtherPersonTitle, Copy.framingOtherPersonDetail, Copy.framingSymbolOtherPerson),
            .poorVisibility: (Copy.framingPoorVisibilityTitle, Copy.framingPoorVisibilityDetail,
                              Copy.framingSymbolPoorVisibility),
            .phoneTilted: (Copy.framingPhoneTiltedTitle, Copy.framingPhoneTiltedDetail, Copy.framingSymbolPhoneTilted),
        ]
        #expect(expected.count == FramingIssue.allCases.count)
        for issue in FramingIssue.allCases {
            let p = FramingFormatter.present(.issue(issue))
            let e = expected[issue]
            #expect(p.title == e?.0, "\(issue)")
            #expect(p.detail == e?.1, "\(issue)")
            #expect(p.symbolName == e?.2, "\(issue)")
        }
    }

    @Test func readyEntry() {
        let p = FramingFormatter.present(.ready)
        #expect(p == FramingPresentation(
            title: Copy.framingReadyTitle, detail: Copy.framingReadyDetail, symbolName: Copy.framingSymbolReady,
            tone: .ready))
        #expect(p.title == "Ready")
        #expect(p.detail == "Your whole body is in view.")
    }

    @Test func waitingEntry() {
        let p = FramingFormatter.present(.waiting)
        #expect(p == FramingPresentation(
            title: Copy.framingWaitingTitle, detail: Copy.framingWaitingDetail, symbolName: Copy.framingSymbolWaiting,
            tone: .waiting))
        #expect(p.title.hasPrefix("Getting ready"))
        #expect(p.detail == "Stand where the camera can see you.")
    }

    // MARK: Tone

    @Test func toneMapping() {
        #expect(FramingFormatter.present(.ready).tone == .ready)
        #expect(FramingFormatter.present(.waiting).tone == .waiting)
        for issue in FramingIssue.allCases {
            #expect(FramingFormatter.present(.issue(issue)).tone == .advisory, "\(issue)")
        }
        // Every tone is reachable.
        #expect(Set(Self.allStatuses.map { FramingFormatter.present($0).tone }) == Set(FramingPresentation.Tone.allCases))
    }

    // MARK: Advice only (D4) and shape

    @Test func noFramingWordingImpliesRecordingIsBlocked() {
        let banned = ["can't record", "can\u{2019}t record", "cannot record", "can not record", "unable to record",
                      "recording is blocked", "recording blocked"]
        for status in Self.allStatuses {
            let p = FramingFormatter.present(status)
            #expect(!p.title.isEmpty && !p.detail.isEmpty, "\(status)")
            for text in [p.title, p.detail, p.accessibilityLabel] {
                let lower = text.lowercased()
                for phrase in banned {
                    #expect(!lower.contains(phrase), "\(status): \"\(text)\" contains \"\(phrase)\"")
                }
            }
        }
    }

    /// Titles are glanceable headlines; details are one short sentence.
    @Test func titlesAreShortAndDetailsAreOneSentence() {
        for status in Self.allStatuses {
            let p = FramingFormatter.present(status)
            #expect(!p.title.isEmpty && p.title.count <= 22, "\(status): title \"\(p.title)\" too long")
            #expect(!p.detail.isEmpty && p.detail.count <= 60, "\(status): detail \"\(p.detail)\" too long")
            #expect(p.detail.hasSuffix("."), "\(status): detail must be a sentence")
            #expect(!p.detail.dropLast().contains(". "), "\(status): detail must be ONE sentence")
            #expect(p.detail.first?.isUppercase == true, "\(status)")
        }
    }

    // MARK: Accessibility label

    @Test func accessibilityLabelIsTitleThenDetail() {
        for status in Self.allStatuses {
            let p = FramingFormatter.present(status)
            #expect(p.accessibilityLabel == Copy.framingAccessibilityLabel(title: p.title, detail: p.detail), "\(status)")
            #expect(p.accessibilityLabel.hasPrefix(p.title), "\(status)")
            #expect(p.accessibilityLabel.hasSuffix(p.detail), "\(status)")
            #expect(p.accessibilityLabel.count > p.title.count + p.detail.count, "\(status): needs a separator")
        }
    }

    @Test func accessibilityLabelSeparator() {
        #expect(Copy.framingAccessibilityLabel(title: "Too far", detail: "Move closer to the camera.")
            == "Too far. Move closer to the camera.")
        // A title already ending in "." gets a single space, never a doubled period.
        #expect(Copy.framingAccessibilityLabel(title: "Getting ready...", detail: "Stand where the camera can see you.")
            == "Getting ready... Stand where the camera can see you.")
        let built = FramingPresentation(title: "Ready", detail: "Your whole body is in view.", symbolName: "x", tone: .ready)
        #expect(built.accessibilityLabel == "Ready. Your whole body is in view.")
    }

    // MARK: Symbols

    #if canImport(AppKit)
    /// Every framing symbol is a real SF Symbol (checked against the macOS symbol set the tests run on).
    @Test func framingSymbolsExist() {
        for status in Self.allStatuses {
            let name = FramingFormatter.present(status).symbolName
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(status): \"\(name)\"")
        }
    }
    #endif

    // MARK: Elapsed time

    @Test(arguments: [
        (0.0, "0:00"), (59.0, "0:59"), (60.0, "1:00"), (65.0, "1:05"), (299.0, "4:59"), (300.0, "5:00"),
    ])
    func elapsedFormatting(seconds: Double, expected: String) {
        #expect(FramingFormatter.formatElapsed(seconds) == expected)
    }

    @Test func elapsedRoundsDownToWholeSeconds() {
        #expect(FramingFormatter.formatElapsed(0.99) == "0:00")
        #expect(FramingFormatter.formatElapsed(59.9) == "0:59")
        #expect(FramingFormatter.formatElapsed(269.999) == "4:29")
        #expect(FramingFormatter.formatElapsed(270) == "4:30")
    }

    @Test func elapsedMinutesAreNotCapped() {
        #expect(FramingFormatter.formatElapsed(600) == "10:00")
        #expect(FramingFormatter.formatElapsed(3_601) == "60:01")
    }

    @Test func elapsedInvalidInputGivesZero() {
        #expect(FramingFormatter.formatElapsed(.nan) == "0:00")
        #expect(FramingFormatter.formatElapsed(-1) == "0:00")
        #expect(FramingFormatter.formatElapsed(-0.5) == "0:00")
        #expect(FramingFormatter.formatElapsed(-.infinity) == "0:00")
        #expect(FramingFormatter.formatElapsed(.infinity) == "0:00")
    }

    // MARK: Countdown and recorder copy

    @Test func countdownLabel() {
        #expect(Copy.countdownLabel(3) == "Starting in 3")
        #expect(Copy.countdownLabel(5) == "Starting in 5")
        #expect(Copy.countdownLabel(10) == "Starting in 10")
        #expect(Copy.countdownLabel(1) == "Starting in 1")
        // Every offered countdown length reads distinctly.
        let labels = CountdownLength.allCases.map { Copy.countdownLabel($0.seconds) }
        #expect(Set(labels).count == CountdownLength.allCases.count)
    }

    @Test func recorderCopy() {
        #expect(Copy.recordingTimeWarning == "30 seconds left")
        #expect(Copy.switchCamera == "Switch camera")
        #expect(Copy.openSettings == "Open Settings")
        #expect(Copy.importInstead == "Import a video instead")
        #expect(Copy.analyzeRecorded == "Analyze what was recorded")
        #expect(Copy.discardRecording == "Discard")
        #expect(Copy.recordingTooShortTitle == "Recording too short")
    }

    @Test func recorderCopyIsNonEmptyAndDistinct() {
        let all = [
            Copy.recordButton, Copy.recordHint, Copy.stopButton, Copy.stopHint, Copy.switchCamera,
            Copy.switchCameraHint, Copy.recordingElapsedLabel, Copy.recordingTimeWarning, Copy.recordingTooShortTitle,
            Copy.cameraDeniedTitle, Copy.cameraDeniedMessage, Copy.openSettings, Copy.importInstead,
            Copy.cameraRestrictedTitle, Copy.cameraRestrictedMessage, Copy.recordingInterruptedTitle,
            Copy.recordingInterruptedMessage, Copy.analyzeRecorded, Copy.discardRecording,
        ]
        #expect(all.allSatisfy { !$0.isEmpty })
        #expect(Set(all).count == all.count, "recorder strings must be distinct")
        #expect(Copy.recordButton != Copy.stopButton)
        #expect(Copy.recordHint != Copy.stopHint)
        #expect(Copy.cameraDeniedTitle != Copy.cameraRestrictedTitle)
        #expect(Copy.cameraDeniedMessage != Copy.cameraRestrictedMessage)
        // The too-short title differs from the C8 failure message it heads.
        #expect(Copy.recordingTooShortTitle != Copy.recordingFailureTooShort)
    }

    /// The denied screen points at both ways out: Settings and importing instead.
    @Test func deniedMessageMentionsSettingsAndImporting() {
        #expect(Copy.cameraDeniedMessage.contains("Settings"))
        #expect(Copy.cameraDeniedMessage.lowercased().contains("import"))
        #expect(Copy.cameraRestrictedMessage.lowercased().contains("import"))
    }
}
