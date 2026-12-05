import Foundation
import Testing

/// Lint-style: user-facing text must live in `Presentation/Copy.swift`. Scans `Views/*.swift` and the
/// formatter/presentation files for string literals that look like prose. Heuristic (kept simple):
/// a literal is "prose" if it has a capitalised word or two+ words separated by spaces. Format specs,
/// symbols-only strings, empty strings and lines marked `// copy-ok` are ignored.
@Suite("Copy lint")
struct CopyLintTests {
    static let sources: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/SquatUI", isDirectory: true)

    /// Returns the prose-looking literals on a line (comments stripped).
    static func proseLiterals(in line: String) -> [String] {
        if line.contains("// copy-ok") { return [] }
        var code = line
        if let r = code.range(of: "//") { code = String(code[..<r.lowerBound]) }
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("import ") || trimmed.hasPrefix("///") || trimmed.hasPrefix("*") { return [] }
        guard let regex = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#) else { return [] }
        let ns = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let literal = ns.substring(with: m.range(at: 1))
            if literal.contains("%") { return nil }
            let looksLikeProse = literal.range(of: #"[A-Z][a-z]+|[A-Za-z]+ [A-Za-z]+"#, options: .regularExpression) != nil
            return looksLikeProse ? literal : nil
        }
    }

    static func filesToScan() -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        let views = sources.appendingPathComponent("Views")
        if let items = try? fm.contentsOfDirectory(at: views, includingPropertiesForKeys: nil) {
            files += items.filter { $0.pathExtension == "swift" }
        }
        for name in ["ResultsFormatter.swift", "ResultsPresentation.swift", "OverlayFormatter.swift", "OverlayPresentation.swift"] {
            files.append(sources.appendingPathComponent("Presentation/\(name)"))
        }
        // Milestone 4: the overlay model carries no wording at all (strings come from OverlayFormatter / Copy).
        let overlay = sources.appendingPathComponent("Overlay")
        if let items = try? fm.contentsOfDirectory(at: overlay, includingPropertiesForKeys: nil) {
            files += items.filter { $0.pathExtension == "swift" }
        }
        return files
    }

    @Test func overlayFilesAreScanned() {
        let names = Set(Self.filesToScan().map(\.lastPathComponent))
        for name in ["OverlayFormatter.swift", "OverlayPresentation.swift", "OverlayGeometry.swift", "OverlayTimeline.swift",
                     "OverlayTimelineBuilder.swift", "OverlayMarkerPolicy.swift"] {
            #expect(names.contains(name), "\(name) must be in the lint scan")
        }
        for file in Self.filesToScan() where file.lastPathComponent.hasPrefix("Overlay") {
            #expect(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)")
        }
    }

    @Test func playbackViewFilesAreScanned() {
        let scanned = Self.filesToScan()
        let names = Set(scanned.map(\.lastPathComponent))
        for name in ["PlayerSurface.swift", "OverlayCanvas.swift", "RepTimelineStrip.swift", "PlaybackControls.swift",
                     "PlaybackSection.swift", "RepRowView.swift", "ResultsView.swift", "RootView.swift"] {
            #expect(names.contains(name), "Views/\(name) must be in the lint scan")
        }
        for file in scanned where file.pathComponents.contains("Views") {
            #expect(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)")
        }
    }

    @Test func scannerFlagsProseAndIgnoresNonProse() {
        #expect(Self.proseLiterals(in: #"Text("Depth met")"#) == ["Depth met"])
        #expect(Self.proseLiterals(in: #"let s = "Hello""#) == ["Hello"])
        #expect(Self.proseLiterals(in: #"let s = "not measurable""#) == ["not measurable"])
        #expect(Self.proseLiterals(in: #"String(format: "%d:%02d", a, b)"#).isEmpty)
        #expect(Self.proseLiterals(in: #"let s = """#).isEmpty)
        #expect(Self.proseLiterals(in: #"let s = "\u{00B0}""#).isEmpty)
        #expect(Self.proseLiterals(in: #"Text("Hi there") // copy-ok"#).isEmpty)
        #expect(Self.proseLiterals(in: #"// "Depth met" in a comment"#).isEmpty)
    }

    @Test func copyFileExistsWhereTheLintExpectsIt() {
        let copy = Self.sources.appendingPathComponent("Presentation/Copy.swift")
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func presentationAndViewFilesContainNoHardCodedUserFacingText() throws {
        var offences: [String] = []
        for file in Self.filesToScan() {
            guard FileManager.default.fileExists(atPath: file.path) else {
                if file.pathComponents.contains("Views") { continue }
                Issue.record("Expected file is missing: \(file.lastPathComponent)")
                continue
            }
            let text = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                for literal in Self.proseLiterals(in: line) {
                    offences.append("\(file.lastPathComponent):\(index + 1): \"\(literal)\"")
                }
            }
        }
        #expect(offences.isEmpty, "Move to Copy.swift: \(offences)")
    }
}
