import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// MARK: Helpers

private enum CompareFixtures {
    static func session(
        _ reps: [RepResult], warnings: [AnalysisWarning] = [], choice: SubjectChoice = .automatic
    ) -> AnalysisSession {
        Fixtures.session(analysis: AnalysisResult(reps: reps, warnings: warnings, sideUsed: .left), choice: choice)
    }

    /// Typographic minus counts as a minus.
    static func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{2212}", with: "-") }

    /// Words that would rank one video or rep against the other.
    static let forbidden =
        #"\b(better|worse|best|worst|winner|winning|wins?|won(?!['’])|loser|deeper|deepest|shallower|shallowest|improved?|improvement|stronger|weaker|beats?|superior|inferior)\b"#

    static func ranks(_ text: String) -> Bool {
        text.range(of: forbidden, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Every fixed compare string plus samples of every function.
    static var copy: [String] {
        var all = [
            Copy.compareVideoA, Copy.compareVideoB, Copy.compareButton, Copy.compareButtonHint, Copy.compareTitle,
            Copy.compareClose, Copy.compareCloseConfirmTitle, Copy.compareCloseConfirmMessage, Copy.compareKeepGoing,
            Copy.compareSwap, Copy.compareReplace, Copy.compareChoosePerson, Copy.compareWaiting, Copy.compareReady,
            Copy.compareEmpty, Copy.compareHoldingFirst, Copy.compareHoldingLast, Copy.compareAlignLabel,
            Copy.compareAlignStarts, Copy.compareNudgeEarlier, Copy.compareNudgeLater, Copy.compareNotAvailable,
            Copy.compareRepCountsDiffer,
        ]
        all += [-2, -1, 0, 1, 2].map { Copy.compareNudgeValue($0) }
        all += [Copy.compareRepPair(1, 2), Copy.compareRepPair(1, nil), Copy.compareRepPair(nil, 2)]
        for (a, b) in [(true, false), (false, true), (true, true)] {
            all += [
                Copy.compareViewNote(a: a, b: b), Copy.compareLowConfidenceNote(a: a, b: b),
                Copy.compareNoRepsNote(a: a, b: b),
            ]
        }
        return all
    }
}

// MARK: Copy

@Suite("Compare copy")
struct CompareCopyTests {
    @Test func sideNames() {
        #expect(Copy.compareVideoA == "Video A")
        #expect(Copy.compareVideoB == "Video B")
        #expect(Copy.compareButton == "Compare two videos")
        #expect(Copy.compareNotAvailable == "n/a")
    }

    @Test func everyStringIsNonEmptyAndRanksNothing() {
        for (index, text) in CompareFixtures.copy.enumerated() {
            #expect(!text.isEmpty, "string \(index)")
            #expect(!CompareFixtures.ranks(text), "\(text)")
        }
    }

    @Test func theRankingScannerCatchesPlantedWords() {
        for text in ["Video B is better", "A deeper squat", "Winner: Video A", "Your best rep"] {
            #expect(CompareFixtures.ranks(text), "\(text)")
        }
        for text in ["Try filming from further back.", "Video A", Copy.hipCreaseNote] {
            #expect(!CompareFixtures.ranks(text), "\(text)")
        }
    }

    @Test func pairsOfStatesAreDistinct() {
        #expect(Set([Copy.compareWaiting, Copy.compareReady, Copy.compareEmpty]).count == 3)
        #expect(Copy.compareHoldingFirst != Copy.compareHoldingLast)
        #expect(Copy.compareNudgeEarlier != Copy.compareNudgeLater)
    }

    @Test func nudgeControlsNameTheSideTheyMove() {
        #expect(Copy.compareNudgeEarlier.contains("Video B"))
        #expect(Copy.compareNudgeLater.contains("Video B"))
    }

    @Test(arguments: [(1, "1 frame"), (-1, "1 frame"), (0, "0 frames"), (2, "2 frames"), (-12, "12 frames")])
    func nudgeValueIsSingularOrPlural(frames: Int, expected: String) {
        let text = Copy.compareNudgeValue(frames)
        #expect(text.contains(expected), "\(text)")
        if abs(frames) == 1 { #expect(!text.contains("frames"), "\(text)") }
    }

    @Test func nudgeValueTellsTheDirectionApart() {
        #expect(Copy.compareNudgeValue(3) != Copy.compareNudgeValue(-3))
    }

    @Test func repPairNamesBothSidesAndTheirReps() {
        let both = Copy.compareRepPair(3, 5)
        #expect(both.contains("Video A") && both.contains("Video B"), "\(both)")
        #expect(both.contains("3") && both.contains("5"), "\(both)")
        let onlyA = Copy.compareRepPair(3, nil)
        #expect(onlyA.contains("Video A") && onlyA.contains("3"), "\(onlyA)")
        let onlyB = Copy.compareRepPair(nil, 5)
        #expect(onlyB.contains("Video B") && onlyB.contains("5"), "\(onlyB)")
        #expect(Copy.compareRepPair(1, 2) != Copy.compareRepPair(2, 1))
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func notesNameExactlyTheSidesTheyAreAbout(a: Bool, b: Bool) {
        let notes = [
            Copy.compareViewNote(a: a, b: b), Copy.compareLowConfidenceNote(a: a, b: b),
            Copy.compareNoRepsNote(a: a, b: b),
        ]
        for note in notes {
            #expect(note.contains("Video A") == a, "\(note)")
            #expect(note.contains("Video B") == b, "\(note)")
        }
        #expect(Set(notes).count == 3)
        #expect(notes[0].lowercased().contains("front"), "\(notes[0])")
    }

    @Test func compareSourcesAreLinted() {
        let names = Set(CopyLintTests.filesToScan().map(\.lastPathComponent))
        for name in ["CompareMetricsFormatter.swift", "CompareSummaryFormatter.swift",
                     "CompareAccessibilityFormatter.swift", "CompareLayout.swift"] {
            #expect(names.contains(name), "Compare/\(name) must be in the lint scan")
        }
        let paths = CopyLintTests.filesToScan().map(\.standardizedFileURL.path)
        #expect(Set(paths).count == paths.count, "duplicate entries in the scan list")
    }
}

// MARK: Rows

@Suite("CompareMetricsFormatter")
struct CompareMetricsFormatterTests {
    @Test func matchedRepsReuseTheSingleVideoRows() throws {
        let a = CompareFixtures.session([Fixtures.rep(.pass, angle: 92), Fixtures.rep(.fail, angle: 110)])
        let b = CompareFixtures.session([Fixtures.rep(.fail, angle: 100), Fixtures.rep(.pass, angle: 85)])
        let rows = CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 1, b: 2), (a: 2, b: 1)])
        try #require(rows.count == 2)
        let left = ResultsFormatter.present(a).rows
        let right = ResultsFormatter.present(b).rows
        #expect(rows.map(\.repA) == [1, 2])
        #expect(rows.map(\.repB) == [2, 1])
        #expect(rows[0].a == left[0] && rows[0].b == right[1])
        #expect(rows[1].a == left[1] && rows[1].b == right[0])
        #expect(rows[0].title == Copy.compareRepPair(1, 2))
        #expect(rows[1].title == Copy.compareRepPair(2, 1))
        #expect(!rows[0].title.isEmpty)
        #expect(Set(rows.map(\.id)).count == 2)
    }

    @Test func unpairedRepsKeepTheirRowWithoutDifferences() throws {
        let a = CompareFixtures.session([Fixtures.rep(), Fixtures.rep()])
        let b = CompareFixtures.session([Fixtures.rep()])
        let rows = CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 1, b: nil), (a: 2, b: 1), (a: nil, b: 1)])
        try #require(rows.count == 3)
        #expect(rows[0].a != nil && rows[0].b == nil && rows[0].repB == nil)
        #expect(rows[2].a == nil && rows[2].b != nil && rows[2].repA == nil)
        for row in [rows[0], rows[2]] {
            #expect(row.angleDifference == nil)
            #expect(row.durationDifference == nil)
            #expect(row.accessibilityLabel.contains("n/a"), "\(row.accessibilityLabel)")
        }
        #expect(Set(rows.map(\.id)).count == 3)
    }

    @Test func aRepNumberThatDoesNotExistIsAMissingCell() throws {
        let a = CompareFixtures.session([Fixtures.rep()])
        let b = CompareFixtures.session([Fixtures.rep()])
        let rows = CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 5, b: 1), (a: 1, b: 0)])
        try #require(rows.count == 2)
        #expect(rows[0].a == nil && rows[0].b != nil && rows[0].angleDifference == nil)
        #expect(rows[1].b == nil && rows[1].a != nil && rows[1].durationDifference == nil)
    }

    @Test func noPairsGiveNoRowsAndOnePairGivesOne() {
        let session = CompareFixtures.session([Fixtures.rep()])
        #expect(CompareMetricsFormatter.rows(a: session, b: session, pairs: []).isEmpty)
        #expect(CompareMetricsFormatter.rows(a: session, b: session, pairs: [(a: 1, b: 1)]).count == 1)
    }

    @Test func uncertainRepsKeepTheirVerdictReasonAndCaveatPerSide() throws {
        let a = CompareFixtures.session([Fixtures.rep(.uncertain, angle: 95, reason: .hipMayBeHidden)])
        let b = CompareFixtures.session([Fixtures.rep(.pass, angle: 90)], warnings: [.frontViewSuspected])
        let rows = CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 1, b: 1)])
        try #require(rows.count == 1)
        #expect(rows[0].a?.verdictLabel == Copy.verdictUncertain)
        #expect(rows[0].a?.uncertainReason == Copy.reasonHipMayBeHidden)
        #expect(rows[0].a?.viewCaveat == nil)
        #expect(rows[0].b?.viewCaveat == Copy.viewCaveat)
        #expect(!CompareFixtures.ranks(rows[0].title + rows[0].accessibilityLabel))
    }

    @Test(arguments: [(92.0, 100.0, "+8"), (100.0, 92.0, "-8")])
    func angleDifferenceIsBMinusASigned(angleA: Double, angleB: Double, expected: String) throws {
        let rows = CompareMetricsFormatter.rows(
            a: CompareFixtures.session([Fixtures.rep(angle: angleA)]),
            b: CompareFixtures.session([Fixtures.rep(angle: angleB)]), pairs: [(a: 1, b: 1)])
        let text = try #require(CompareFixtures.plain(rows.first?.angleDifference))
        #expect(text.hasPrefix(expected), "\(text)")
    }

    @Test(arguments: [(2.4, 3.0, "+0.6"), (3.0, 2.4, "-0.6")])
    func durationDifferenceIsBMinusASigned(durationA: Double, durationB: Double, expected: String) throws {
        let rows = CompareMetricsFormatter.rows(
            a: CompareFixtures.session([Fixtures.rep(duration: durationA)]),
            b: CompareFixtures.session([Fixtures.rep(duration: durationB)]), pairs: [(a: 1, b: 1)])
        let text = try #require(CompareFixtures.plain(rows.first?.durationDifference))
        #expect(text.hasPrefix(expected), "\(text)")
    }

    @Test func equalValuesGiveZeroWithoutAMinusSign() throws {
        let rows = CompareMetricsFormatter.rows(
            a: CompareFixtures.session([Fixtures.rep(angle: 92.2, duration: 2.44)]),
            b: CompareFixtures.session([Fixtures.rep(angle: 92.0, duration: 2.40)]), pairs: [(a: 1, b: 1)])
        let angle = try #require(CompareFixtures.plain(rows.first?.angleDifference))
        let duration = try #require(CompareFixtures.plain(rows.first?.durationDifference))
        #expect(angle.contains("0") && !angle.contains("-"), "\(angle)")
        #expect(duration.contains("0.0") && !duration.contains("-"), "\(duration)")
    }

    /// The cells read 92 and 93, 2.4 and 2.5: a raw difference would round to 0 and contradict them.
    @Test func differencesAgreeWithTheNumbersShownInTheCells() throws {
        let rows = CompareMetricsFormatter.rows(
            a: CompareFixtures.session([Fixtures.rep(angle: 92.4, duration: 2.44)]),
            b: CompareFixtures.session([Fixtures.rep(angle: 92.6, duration: 2.46)]), pairs: [(a: 1, b: 1)])
        let row = try #require(rows.first)
        #expect(row.a?.angleText == Copy.kneeAngle(92) && row.b?.angleText == Copy.kneeAngle(93))
        #expect(row.a?.durationText == Copy.duration("2.4") && row.b?.durationText == Copy.duration("2.5"))
        #expect(row.angleDifference == "+1\u{00B0}")
        #expect(row.durationDifference == "+0.1 s")
    }

    @Test(arguments: [Double?.none, Double.nan, Double.infinity])
    func aMissingAngleGivesNoAngleDifference(angle: Double?) throws {
        let good = CompareFixtures.session([Fixtures.rep(angle: 92, duration: 2.0)])
        let bad = CompareFixtures.session([Fixtures.rep(.uncertain, angle: angle, duration: 3.0)])
        for (a, b) in [(good, bad), (bad, good)] {
            let rows = CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 1, b: 1)])
            try #require(rows.count == 1)
            #expect(rows[0].angleDifference == nil)
            #expect(rows[0].durationDifference != nil)
        }
    }

    @Test func aNonFiniteDurationGivesNoDurationDifference() throws {
        let rows = CompareMetricsFormatter.rows(
            a: CompareFixtures.session([Fixtures.rep(duration: .nan)]),
            b: CompareFixtures.session([Fixtures.rep()]), pairs: [(a: 1, b: 1)])
        try #require(rows.count == 1)
        #expect(rows[0].durationDifference == nil)
        #expect(rows[0].angleDifference != nil)
    }

    @Test func rowLabelComesFromTheAccessibilityFormatter() throws {
        let a = CompareFixtures.session([Fixtures.rep(angle: 92)])
        let b = CompareFixtures.session([Fixtures.rep(angle: 100)])
        let row = try #require(CompareMetricsFormatter.rows(a: a, b: b, pairs: [(a: 1, b: 1)]).first)
        #expect(!row.accessibilityLabel.isEmpty)
        #expect(row.accessibilityLabel == CompareAccessibilityFormatter.row(
            title: row.title, a: row.a, b: row.b, angleDifference: row.angleDifference,
            durationDifference: row.durationDifference))
    }
}

// MARK: Summary

@Suite("CompareSummaryFormatter")
struct CompareSummaryFormatterTests {
    private func present(_ a: AnalysisSession, _ b: AnalysisSession) -> CompareSummaryPresentation {
        CompareSummaryFormatter.present(a: a, b: b)
    }

    private let plain = CompareFixtures.session([Fixtures.rep()])

    @Test func headersNameTheVideoAndCountRepsAndDepthMet() {
        let three = CompareFixtures.session([Fixtures.rep(.pass), Fixtures.rep(.pass), Fixtures.rep(.uncertain)])
        let one = CompareFixtures.session([Fixtures.rep(.fail)])
        let p = present(three, one)
        #expect(p.a.name == "Video A")
        #expect(p.b.name == "Video B")
        #expect(p.a.repsText.contains("3 reps"), "\(p.a.repsText)")
        #expect(p.b.repsText.contains("1 rep") && !p.b.repsText.contains("1 reps"), "\(p.b.repsText)")
        #expect(p.a.depthMetText.lowercased().contains("depth met"), "\(p.a.depthMetText)")
        #expect(p.a.depthMetText.contains("2"), "\(p.a.depthMetText)")
        #expect(p.b.depthMetText.contains("0"), "\(p.b.depthMetText)")
    }

    /// "Depth met: 2" of 3 reps would read as one miss when the third could not be measured.
    @Test func uncertainRepsAreNamedInTheHeader() {
        let unsure = CompareFixtures.session([Fixtures.rep(.pass), Fixtures.rep(.uncertain)])
        let p = present(unsure, plain)
        #expect(p.a.depthMetText.lowercased().contains("1 couldn't tell"), "\(p.a.depthMetText)")
        #expect(!p.b.depthMetText.lowercased().contains("couldn't tell"), "\(p.b.depthMetText)")
    }

    @Test func nothingToSayLeavesOnlyTheHipCreaseNote() {
        #expect(present(plain, plain).notes == [Copy.hipCreaseNote])
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func frontViewNoteNamesTheSides(a: Bool, b: Bool) {
        let front = CompareFixtures.session([Fixtures.rep()], warnings: [.frontViewSuspected])
        #expect(present(a ? front : plain, b ? front : plain).notes
            == [Copy.compareViewNote(a: a, b: b), Copy.hipCreaseNote])
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func lowConfidenceNoteNamesTheSides(a: Bool, b: Bool) {
        let low = CompareFixtures.session([Fixtures.rep()], warnings: [.lowOverallConfidence])
        #expect(present(a ? low : plain, b ? low : plain).notes
            == [Copy.compareLowConfidenceNote(a: a, b: b), Copy.hipCreaseNote])
    }

    @Test(arguments: [(true, false), (false, true)])
    func oneSideWithoutRepsSaysSoAndThatTheCountsDiffer(a: Bool, b: Bool) {
        let none = CompareFixtures.session([])
        #expect(present(a ? none : plain, b ? none : plain).notes
            == [Copy.compareNoRepsNote(a: a, b: b), Copy.compareRepCountsDiffer, Copy.hipCreaseNote])
    }

    @Test func neitherSideHavingRepsIsOneNote() {
        let none = CompareFixtures.session([])
        #expect(present(none, none).notes == [Copy.compareNoRepsNote(a: true, b: true), Copy.hipCreaseNote])
    }

    @Test func differentRepCounts() {
        let two = CompareFixtures.session([Fixtures.rep(), Fixtures.rep()])
        #expect(present(plain, two).notes == [Copy.compareRepCountsDiffer, Copy.hipCreaseNote])
    }

    @Test func notesComeInAFixedOrder() {
        let a = CompareFixtures.session([], warnings: [.lowOverallConfidence])
        let b = CompareFixtures.session([Fixtures.rep()], warnings: [.frontViewSuspected])
        let notes = present(a, b).notes
        #expect(notes == [
            Copy.compareViewNote(a: false, b: true), Copy.compareLowConfidenceNote(a: true, b: false),
            Copy.compareNoRepsNote(a: true, b: false), Copy.compareRepCountsDiffer, Copy.hipCreaseNote,
        ])
        #expect(Set(notes).count == 5)
    }

    @Test func nothingRanksOneVideo() {
        let strong = CompareFixtures.session([Fixtures.rep(.pass), Fixtures.rep(.pass)])
        let weak = CompareFixtures.session([Fixtures.rep(.fail)], warnings: [.frontViewSuspected])
        let p = present(strong, weak)
        let texts = [p.a.name, p.a.repsText, p.a.depthMetText, p.b.name, p.b.repsText, p.b.depthMetText] + p.notes
        for text in texts {
            #expect(!text.isEmpty)
            #expect(!CompareFixtures.ranks(text), "\(text)")
        }
        #expect(!p.notes.isEmpty)
    }
}

// MARK: Accessibility

@Suite("CompareAccessibilityFormatter")
struct CompareAccessibilityFormatterTests {
    private func cell(_ rep: RepResult, warnings: [AnalysisWarning] = []) throws -> ResultsPresentation.RepRow {
        try #require(ResultsFormatter.present(CompareFixtures.session([rep], warnings: warnings)).rows.first)
    }

    private func parts(_ row: ResultsPresentation.RepRow) -> [String] {
        [row.verdictLabel, row.viewCaveat, row.uncertainReason, row.angleText, row.bottomTimeText,
         row.durationText, row.confidenceText].compactMap { $0 }
    }

    @Test func rowReadsTitleThenEachVideoThenTheDifferences() throws {
        let a = try cell(Fixtures.rep(.pass, angle: 92, bottom: 1.5))
        let b = try cell(
            Fixtures.rep(.uncertain, angle: 101, bottom: 7.0, reason: .hipMayBeHidden),
            warnings: [.frontViewSuspected])
        let text = CompareAccessibilityFormatter.row(
            title: "TITLE", a: a, b: b, angleDifference: "+9\u{00B0}", durationDifference: "-0.3 s")
        #expect(text.hasPrefix("TITLE"), "\(text)")
        for part in parts(a) + parts(b) + ["+9\u{00B0}", "-0.3 s"] {
            #expect(text.contains(part), "missing \(part) in \(text)")
        }
        let nameA = try #require(text.range(of: "Video A"))
        let angleA = try #require(text.range(of: a.angleText))
        let nameB = try #require(text.range(of: "Video B", range: angleA.upperBound..<text.endIndex))
        let angleB = try #require(text.range(of: b.angleText))
        #expect(nameA.upperBound <= angleA.lowerBound)
        #expect(nameB.upperBound <= angleB.lowerBound)
        #expect(!CompareFixtures.ranks(text), "\(text)")
    }

    @Test func aMissingSideIsNamedAndReadAsNotAvailable() throws {
        let a = try cell(Fixtures.rep())
        let onlyA = CompareAccessibilityFormatter.row(
            title: "T", a: a, b: nil, angleDifference: nil, durationDifference: nil)
        #expect(onlyA.contains("Video A") && onlyA.contains("Video B") && onlyA.contains("n/a"), "\(onlyA)")
        let onlyB = CompareAccessibilityFormatter.row(
            title: "T", a: nil, b: a, angleDifference: nil, durationDifference: nil)
        #expect(onlyB.contains("Video A") && onlyB.contains("Video B") && onlyB.contains("n/a"), "\(onlyB)")
        #expect(onlyA != onlyB)
    }

    @Test(arguments: ["Video A", "Video B"])
    func slotPaneAndMarkerNameTheVideo(name: String) {
        let other = name == "Video A" ? "Video B" : "Video A"
        let slot = CompareAccessibilityFormatter.slot(videoName: name, status: "STATUS")
        let pane = CompareAccessibilityFormatter.pane(videoName: name, holding: nil, isUnavailable: false)
        let marker = CompareAccessibilityFormatter.marker(videoName: name, repNumber: 3, time: "0:07.0")
        for text in [slot, pane, marker] {
            #expect(text.contains(name), "\(text)")
            #expect(!text.contains(other), "\(text)")
        }
        #expect(slot.contains("STATUS"), "\(slot)")
        #expect(marker.contains(Copy.repLabel(3)) && marker.contains("0:07.0"), "\(marker)")
    }

    @Test func paneSaysWhenItHoldsOrHasNoVideo() {
        func pane(_ holding: String?, _ unavailable: Bool) -> String {
            CompareAccessibilityFormatter.pane(videoName: "Video A", holding: holding, isUnavailable: unavailable)
        }
        #expect(pane("HOLDING", false).contains("HOLDING"))
        #expect(!pane(nil, false).contains("HOLDING"))
        #expect(pane(nil, true).localizedCaseInsensitiveContains(Copy.videoUnavailable))
        #expect(!pane(nil, false).localizedCaseInsensitiveContains(Copy.videoUnavailable))
        #expect(pane(nil, true).contains("Video A"))
    }
}
