import Foundation
import SquatCore
import SquatPipeline
import Testing
@testable import SquatUI

// Milestone 5, task P6: results presentation once the user can choose who to analyze.
//
// CONTRACT
//  * `ResultsFormatter.present(analysis:selection:choice:minRepConfidence:)` gains `choice` (default `.automatic`);
//    the session overload passes `session.choice`.
//  * Manual choice = any `choice != .automatic` (`.track`, and `.point` too).
//  * insufficientData banner:
//      - manual choice -> `.untrackable` / `Copy.untrackableBanner`, whatever `selection.status` says (the status
//        always describes the AUTOMATIC outcome).
//      - automatic -> by status as before: `.chosen` -> untrackable, `.none` -> noSubject, `.ambiguous` ->
//        ambiguousSubject with `Copy.ambiguousBanner` when "Change person" is offered, else
//        `Copy.ambiguousBannerNoChoice` (never points at a button that is not there).
//  * `choiceNote`: `Copy.manualChoiceNote` for a manual choice, nil for `.automatic`. Not a footnote.
//  * `canChangePerson`: `selection.pickableTracks().count >= 2`, regardless of status and choice (D14); equal to
//    `AnalysisViewModel.canChangePerson` in `.results` of the same session.
//  * Copy: the ambiguous banner no longer promises a later version.
// FAILING FIRST: the stub ignores `choice`, never sets `choiceNote`/`canChangePerson`, and the new Copy is empty.

@Suite("ResultsFormatter person choice")
struct ResultsFormatterPersonChoiceTests {
    static let newAmbiguousBanner =
        "Several people were in view and the app couldn't tell who was lifting. Tap \u{201C}Change person\u{201D} to choose who to analyze."
    static let noChoiceBanner =
        "Several people were in view and the app couldn't tell who was lifting. Try a clip with only the lifter in view."

    // MARK: Scenes

    /// The ambiguous two-person scene (2 pickable), with `analysis` and `choice` substituted.
    func ambiguousScene(
        analysis: AnalysisResult? = nil, choice: SubjectChoice = .automatic,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (AnalysisSession, [TrackID]) {
        var s = PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/imports/a.mov"))
        try #require(s.selection.status == .ambiguous, "setup: ambiguous", sourceLocation: sourceLocation)
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == 2, "setup: 2 pickable; got \(pickable)", sourceLocation: sourceLocation)
        if let analysis { s.report.analysis = analysis }
        s.choice = choice
        return (s, pickable)
    }

    func chosenScene(
        analysis: AnalysisResult? = nil, choice: SubjectChoice = .automatic,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (AnalysisSession, [TrackID]) {
        var s = PersonScenes.session(PersonScenes.chosenCandidates, url: URL(fileURLWithPath: "/fake/imports/c.mov"))
        try #require(s.selection.status == .chosen, "setup: chosen", sourceLocation: sourceLocation)
        let pickable = s.selection.pickableTracks()
        try #require(pickable.count == 2, "setup: 2 pickable; got \(pickable)", sourceLocation: sourceLocation)
        if let analysis { s.report.analysis = analysis }
        s.choice = choice
        return (s, pickable)
    }

    static let insufficient = AnalysisResult(reps: [], warnings: [.insufficientData], sideUsed: nil)

    // MARK: Ambiguous banner wording

    @Test func ambiguousBannerInvitesChangePersonAndPromisesNoLaterVersion() {
        #expect(Copy.ambiguousBanner == Self.newAmbiguousBanner)
        #expect(!Copy.changePersonButton.isEmpty)
        #expect(Copy.ambiguousBanner.contains(Copy.changePersonButton), "the banner names the button it points at")
        #expect(Copy.ambiguousBanner.contains("\u{201C}\(Copy.changePersonButton)\u{201D}"), "the button name is in curly quotes")
        #expect(CopySource.containsLiteral(Copy.ambiguousBanner), "written as one literal in Copy.swift")
        #expect(!CopySource.text.localizedCaseInsensitiveContains("later version"), "Copy.swift still promises a later version")
        #expect(!CopySource.text.contains("Choosing a person will come"))
    }

    @Test func ambiguousBannerWithoutAChoiceDoesNotPointAtAMissingButton() {
        let text = Copy.ambiguousBannerNoChoice
        #expect(!text.isEmpty)
        #expect(text != Copy.ambiguousBanner)
        #expect(!text.contains("Change person"), "no 'Change person' button exists in this case: \(text)")
        #expect(!text.localizedCaseInsensitiveContains("later version"))
        #expect(text.contains("Several people"), "still explains the cause: \(text)")
        #expect(text == Self.noChoiceBanner)
    }

    @Test func ambiguousAutomaticRunWithTwoPickableShowsTheChangePersonBanner() throws {
        let (s, _) = try ambiguousScene(analysis: Self.insufficient)
        let p = ResultsFormatter.present(s)
        #expect(p.banners.map(\.kind) == [.ambiguousSubject])
        #expect(p.banners.first?.message == Self.newAmbiguousBanner)
        #expect(p.canChangePerson)
        #expect(p.choiceNote == nil)
    }

    @Test func ambiguousAutomaticRunWithoutPickablePeopleShowsTheNoChoiceBanner() {
        let p = ResultsFormatter.present(Fixtures.session(analysis: Self.insufficient, status: .ambiguous))
        #expect(p.banners.map(\.kind) == [.ambiguousSubject])
        #expect(p.banners.first?.message == Copy.ambiguousBannerNoChoice)
        #expect(!p.canChangePerson)
    }

    // MARK: Manual choice -> untrackable

    @Test func manualPickWithInsufficientDataIsUntrackableNotAmbiguous() throws {
        let (auto, pickable) = try ambiguousScene()
        for id in pickable {
            let (s, _) = try ambiguousScene(analysis: Self.insufficient, choice: .track(id))
            let p = ResultsFormatter.present(s)
            #expect(p.banners.map(\.kind) == [.untrackable], "picked \(id) on an ambiguous clip")
            #expect(p.banners.first?.message == Copy.untrackableBanner)
            #expect(!p.banners.contains { $0.message == Copy.ambiguousBanner || $0.message == Copy.ambiguousBannerNoChoice })
        }
        #expect(auto.selection.status == .ambiguous, "the status still describes the automatic outcome")
    }

    @Test(arguments: [SubjectSelection.Status.ambiguous, .none, .chosen])
    func manualChoiceIsUntrackableWhateverTheAutomaticStatus(status: SubjectSelection.Status) {
        for choice in [SubjectChoice.track(3), .point(x: 0.4, y: 0.5, frameIndex: 1)] {
            let p = ResultsFormatter.present(
                analysis: Self.insufficient, selection: Fixtures.selection(status), choice: choice)
            #expect(p.banners.map(\.kind) == [.untrackable], "\(status), \(choice)")
            #expect(p.banners.first?.message == Copy.untrackableBanner, "\(status), \(choice)")
        }
    }

    @Test func automaticChoiceKeepsTheStatusBanners() {
        func kinds(_ status: SubjectSelection.Status) -> [ResultsPresentation.Banner.Kind] {
            ResultsFormatter.present(analysis: Self.insufficient, selection: Fixtures.selection(status), choice: .automatic)
                .banners.map(\.kind)
        }
        #expect(kinds(.ambiguous) == [.ambiguousSubject])
        #expect(kinds(.none) == [.noSubject])
        #expect(kinds(.chosen) == [.untrackable])
    }

    @Test func manualChoiceKeepsBannerOrderFrontViewLowConfidenceThenSelection() {
        let analysis = AnalysisResult(
            reps: [], warnings: [.insufficientData, .lowOverallConfidence, .frontViewSuspected], sideUsed: nil)
        let p = ResultsFormatter.present(analysis: analysis, selection: Fixtures.selection(.ambiguous), choice: .track(1))
        #expect(p.banners.map(\.kind) == [.frontView, .lowConfidence, .untrackable])
    }

    @Test func manualPickWithRepsHasNoSelectionBanner() throws {
        let (auto, pickable) = try ambiguousScene()
        var s = auto
        s.choice = .track(pickable[0])
        s.report = AnalysisViewModel.reanalyze(auto, choice: .track(pickable[0]))
        try #require(!s.report.analysis.reps.isEmpty, "setup: the left lifter has reps")
        try #require(!s.report.analysis.warnings.contains(.insufficientData), "setup: enough data")
        let p = ResultsFormatter.present(s)
        #expect(!p.banners.contains { [.ambiguousSubject, .noSubject, .untrackable].contains($0.kind) }, "\(p.banners)")
        #expect(p.choiceNote == Copy.manualChoiceNote)
        #expect(p.canChangePerson)
    }

    // MARK: Manual-choice note

    @Test func manualChoiceNoteWording() {
        #expect(Copy.manualChoiceNote == "You chose who to analyze.")
    }

    @Test func manualChoiceCarriesTheNoteAutomaticDoesNot() {
        let analysis = AnalysisResult(reps: [Fixtures.rep()], warnings: [], sideUsed: .left)
        for status in [SubjectSelection.Status.chosen, .ambiguous, .none] {
            let auto = ResultsFormatter.present(analysis: analysis, selection: Fixtures.selection(status), choice: .automatic)
            #expect(auto.choiceNote == nil, "\(status)")
            for choice in [SubjectChoice.track(0), .point(x: 0.5, y: 0.5, frameIndex: 0)] {
                let manual = ResultsFormatter.present(analysis: analysis, selection: Fixtures.selection(status), choice: choice)
                #expect(manual.choiceNote == "You chose who to analyze.", "\(status), \(choice)")
                #expect(!manual.footnotes.contains(Copy.manualChoiceNote), "the note is not a footnote")
                #expect(manual.footnotes == auto.footnotes, "footnotes unchanged by the choice")
                #expect(manual.rows == auto.rows && manual.summary == auto.summary, "rows and summary unchanged")
            }
        }
    }

    @Test func defaultChoiceIsAutomatic() {
        let analysis = AnalysisResult(reps: [], warnings: [.insufficientData], sideUsed: nil)
        let implicit = ResultsFormatter.present(analysis: analysis, selection: Fixtures.selection(.ambiguous))
        let explicit = ResultsFormatter.present(analysis: analysis, selection: Fixtures.selection(.ambiguous), choice: .automatic)
        #expect(implicit == explicit)
        #expect(implicit.choiceNote == nil)
    }

    @Test func sessionOverloadUsesTheSessionsChoice() throws {
        let (_, pickable) = try ambiguousScene()
        let (s, _) = try ambiguousScene(analysis: Self.insufficient, choice: .track(pickable[1]))
        let expected = ResultsFormatter.present(
            analysis: s.report.analysis, selection: s.selection, choice: s.choice,
            minRepConfidence: s.analyzerConfiguration.minRepConfidence)
        #expect(ResultsFormatter.present(s) == expected)
        #expect(expected.choiceNote == Copy.manualChoiceNote)
        #expect(expected.banners.map(\.kind) == [.untrackable])
    }

    // MARK: canChangePerson

    @Test func canChangePersonWithTwoPickableWhateverStatusAndChoice() throws {
        let (amb, ambIDs) = try ambiguousScene()
        let (chosen, chosenIDs) = try chosenScene()
        for (base, ids) in [(amb, ambIDs), (chosen, chosenIDs)] {
            for choice in [SubjectChoice.automatic] + ids.map(SubjectChoice.track) {
                var s = base
                s.choice = choice
                #expect(ResultsFormatter.present(s).canChangePerson, "\(base.selection.status), \(choice)")
            }
        }
    }

    @Test func noChangePersonWithFewerThanTwoPickable() {
        for status in [SubjectSelection.Status.chosen, .ambiguous, .none] {
            for choice in [SubjectChoice.automatic, .track(0)] {
                let s = Fixtures.session(status: status, choice: choice)
                #expect(s.selection.pickableTracks().count < 2, "setup")
                #expect(!ResultsFormatter.present(s).canChangePerson, "\(status), \(choice)")
            }
        }
    }

    @Test func noChangePersonWithASingleSquatter() {
        let set = SyntheticScene.candidates([SyntheticLifter()])
        let s = SyntheticScene.session(set)
        #expect(s.selection.pickableTracks().isEmpty, "setup: one person, nothing to choose")
        #expect(!ResultsFormatter.present(s).canChangePerson)
    }

    @Test func canChangePersonEqualsPickableCountRule() throws {
        let sessions = [
            try ambiguousScene().0, try chosenScene().0, Fixtures.session(), Fixtures.session(status: .ambiguous),
            SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter()])),
        ]
        for s in sessions {
            #expect(ResultsFormatter.present(s).canChangePerson == (s.selection.pickableTracks().count >= 2),
                    "\(s.selection.status)")
        }
    }
}

/// One shared "can change person" rule: `SubjectSelection.offersPersonChoice`, used by the formatter and the view model.
@Suite("Person choice rule")
struct PersonChoiceRuleTests {
    @Test func offersPersonChoiceIsTwoOrMorePickable() throws {
        let selections = [
            PersonScenes.session(PersonScenes.ambiguousCandidates, url: URL(fileURLWithPath: "/fake/a.mov")).selection,
            PersonScenes.session(PersonScenes.chosenCandidates, url: URL(fileURLWithPath: "/fake/c.mov")).selection,
            SyntheticScene.session(SyntheticScene.candidates([SyntheticLifter()])).selection,
            Fixtures.selection(.ambiguous), Fixtures.selection(.chosen), Fixtures.selection(.none),
        ]
        #expect(selections.contains { $0.pickableTracks().count >= 2 }, "setup: a positive case")
        #expect(selections.contains { $0.pickableTracks().count < 2 }, "setup: a negative case")
        for s in selections {
            #expect(s.offersPersonChoice == (s.pickableTracks().count >= 2), "\(s.status), pickable \(s.pickableTracks())")
        }
    }

    @Test func formatterUsesTheSharedRule() throws {
        for set in [PersonScenes.ambiguousCandidates, PersonScenes.chosenCandidates] {
            let s = PersonScenes.session(set, url: URL(fileURLWithPath: "/fake/a.mov"))
            #expect(ResultsFormatter.present(s).canChangePerson == s.selection.offersPersonChoice)
        }
        #expect(ResultsFormatter.present(Fixtures.session()).canChangePerson == Fixtures.session().selection.offersPersonChoice)
    }

    /// Source check: both callers go through the helper, and neither re-derives the count rule itself.
    @Test func formatterAndViewModelBothCallTheHelper() throws {
        let root = CopyLintTests.sources
        for path in ["Presentation/ResultsFormatter.swift", "Model/AnalysisViewModel.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            #expect(text.contains("offersPersonChoice"), "\(path) must use SubjectSelection.offersPersonChoice")
            #expect(!text.contains("pickableTracks().count"), "\(path) must not re-derive the >= 2 rule")
        }
    }
}

/// `ResultsPresentation.canChangePerson` agrees with `AnalysisViewModel.canChangePerson` on the same results.
@MainActor
@Suite("Change person consistency", .timeLimit(.minutes(1)))
struct ChangePersonConsistencyTests {
    func results(of session: AnalysisSession, analyzer: FakeAnalyzer, vm: AnalysisViewModel) async throws -> AnalysisSession {
        vm.importVideo(from: URL(fileURLWithPath: "/fake/picked.mov"))
        await analyzer.waitForCalls(1)
        analyzer.complete(session)
        _ = await waitForPhase(vm, "results") { $0.resultsSession != nil || $0.isChoosingPerson }
        return try #require(vm.phase.resultsSession, "got \(vm.phase.brief)")
    }

    @Test func viewModelAndPresentationAgreeWithTwoPickable() async throws {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        let session = PersonScenes.session(PersonScenes.chosenCandidates, url: importer.copyURL(1))
        try #require(session.selection.pickableTracks().count == 2, "setup")
        let shown = try await results(of: session, analyzer: analyzer, vm: vm)
        #expect(vm.canChangePerson)
        #expect(ResultsFormatter.present(shown).canChangePerson == vm.canChangePerson)
        await vm.waitForInFlightWork()
    }

    @Test func viewModelAndPresentationAgreeWithoutAChoice() async throws {
        let analyzer = FakeAnalyzer()
        let importer = FakeImporter()
        let vm = AnalysisViewModel(analyzer: analyzer, importer: importer)
        let shown = try await results(of: Fixtures.session(url: importer.copyURL(1)), analyzer: analyzer, vm: vm)
        #expect(!vm.canChangePerson)
        #expect(ResultsFormatter.present(shown).canChangePerson == vm.canChangePerson)
        await vm.waitForInFlightWork()
    }
}
