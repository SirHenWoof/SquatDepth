import CoreGraphics
import Testing
@testable import SquatUI

// NEW (review FAIL): the "Show in video" button's hit target is at least 44 pt tall (HIG). Only the constant
// is testable on macOS; that the button actually applies it (`.frame(minHeight:)`) is a device/UI check.

@Suite("Rep row: target size")
struct RepRowTargetSizeTests {
    @Test func theShowInVideoButtonHasAMinimumTargetHeightOf44Points() {
        #expect(RepRowView.minimumTargetHeight == 44, "got \(RepRowView.minimumTargetHeight)")
    }

    @Test func theRepRowSourceAppliesTheMinimumTargetHeight() throws {
        let url = CopyLintTests.sources.appendingPathComponent("Views/RepRowView.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("minHeight: Self.minimumTargetHeight") || text.contains("minHeight: RepRowView.minimumTargetHeight"),
                "the Show in video button must use .frame(minHeight: Self.minimumTargetHeight)")
    }
}
