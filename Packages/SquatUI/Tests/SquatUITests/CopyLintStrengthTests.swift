import Foundation
import Testing

/// Strengthens `CopyLintTests`: the Views directory must really be scanned, and the scanner must really
/// catch a planted literal (proved on COPIES in a temp directory; real Sources are never touched).
@Suite("Copy lint strength")
struct CopyLintStrengthTests {
    static var viewFiles: [URL] {
        CopyLintTests.filesToScan().filter { $0.pathComponents.contains("Views") }
    }

    static func offences(in text: String) -> [String] {
        text.components(separatedBy: "\n").flatMap { CopyLintTests.proseLiterals(in: $0) }
    }

    @Test func viewsDirectoryHasFilesAndAllAreScanned() throws {
        let dir = CopyLintTests.sources.appendingPathComponent("Views")
        let onDisk = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }.map(\.lastPathComponent).sorted()
        #expect(!onDisk.isEmpty)
        #expect(Self.viewFiles.map(\.lastPathComponent).sorted() == onDisk)
        for name in ["RootView", "ImportView", "ProcessingView", "ResultsView", "RepRowView", "FailureView", "CancelledView"] {
            #expect(onDisk.contains("\(name).swift"), "\(name) missing")
        }
    }

    @Test func noViewContainsProseOutsideCopy() throws {
        var found: [String] = []
        for file in Self.viewFiles {
            for literal in Self.offences(in: try String(contentsOf: file, encoding: .utf8)) {
                found.append("\(file.lastPathComponent): \(literal)")
            }
        }
        #expect(found.isEmpty, "\(found)")
    }

    @Test func scannerCatchesALiteralPlantedInACopyOfARealView() throws {
        let temp = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let real = CopyLintTests.sources.appendingPathComponent("Views/ResultsView.swift")
        let original = try String(contentsOf: real, encoding: .utf8)
        let copy = temp.appendingPathComponent("ResultsView.swift")

        // Clean copy: zero offences (so the planted one is the only difference).
        try original.write(to: copy, atomically: true, encoding: .utf8)
        #expect(Self.offences(in: try String(contentsOf: copy, encoding: .utf8)).isEmpty)

        // Planted: replace a Copy reference with a literal.
        let planted = original.replacingOccurrences(of: "Text(presentation.summary)", with: #"Text("Your squats look great")"#)
        #expect(planted != original, "anchor line not found; update the test")
        try planted.write(to: copy, atomically: true, encoding: .utf8)
        #expect(Self.offences(in: try String(contentsOf: copy, encoding: .utf8)) == ["Your squats look great"])

        // Planted via an accessibility label too.
        let planted2 = original.replacingOccurrences(of: ".padding()", with: ".padding().accessibilityLabel(\"Go back\")")
        try planted2.write(to: copy, atomically: true, encoding: .utf8)
        #expect(Self.offences(in: try String(contentsOf: copy, encoding: .utf8)).contains("Go back"))
    }
}
