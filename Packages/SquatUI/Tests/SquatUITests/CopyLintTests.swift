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
        for name in ["ResultsFormatter.swift", "ResultsPresentation.swift", "OverlayFormatter.swift", "OverlayPresentation.swift",
                     "PersonPickerPresentation.swift", "FramingFormatter.swift", "HistoryListPresentation.swift"] {
            files.append(sources.appendingPathComponent("Presentation/\(name)"))
        }
        // Milestone 5: any further Presentation/PersonPicker*.swift (e.g. a P8 layout file placed here) is scanned too.
        // Views/PersonPicker*.swift (P9) are covered by the whole-directory Views scan above.
        let presentation = sources.appendingPathComponent("Presentation")
        if let items = try? fm.contentsOfDirectory(at: presentation, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "swift" && item.lastPathComponent.hasPrefix("PersonPicker")
                && !files.contains(where: { $0.lastPathComponent == item.lastPathComponent }) {
                files.append(item)
            }
        }
        // Milestone 4: the overlay model carries no wording at all (strings come from OverlayFormatter / Copy).
        let overlay = sources.appendingPathComponent("Overlay")
        if let items = try? fm.contentsOfDirectory(at: overlay, includingPropertiesForKeys: nil) {
            files += items.filter { $0.pathExtension == "swift" }
        }
        // Compare two videos: everything under Compare/ (strings come from Copy). The folder may not exist.
        let compare = sources.appendingPathComponent("Compare")
        if let items = fm.enumerator(at: compare, includingPropertiesForKeys: nil) {
            for case let item as URL in items where item.pathExtension == "swift"
                && !files.contains(where: { $0.standardizedFileURL.path == item.standardizedFileURL.path }) {
                files.append(item)
            }
        }
        return files
    }

    /// T3.4: the history presentation is linted and HistoryListView is covered by the Views scan.
    @Test func historyFilesAreScanned() {
        let paths = Set(Self.filesToScan().map(\.lastPathComponent))
        #expect(paths.contains("HistoryListPresentation.swift"))
        #expect(paths.contains("HistoryListView.swift"))
        for f in ["Presentation/HistoryListPresentation.swift", "Views/HistoryListView.swift"] {
            #expect(FileManager.default.fileExists(atPath: Self.sources.appendingPathComponent(f).path), "\(f)")
        }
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

    /// Milestone 5, P6: the picker presentation is scanned (and must exist), and so is every PersonPicker* file in
    /// Presentation/ and Views/ that exists now or is added later (P8/P9).
    @Test func personPickerFilesAreScanned() throws {
        let scanned = Self.filesToScan()
        let paths = Set(scanned.map(\.standardizedFileURL.path))
        let presentationFile = Self.sources.appendingPathComponent("Presentation/PersonPickerPresentation.swift")
        #expect(paths.contains(presentationFile.standardizedFileURL.path), "PersonPickerPresentation.swift must be scanned")
        #expect(FileManager.default.fileExists(atPath: presentationFile.path), "PersonPickerPresentation.swift must exist")
        let fm = FileManager.default
        for dir in ["Presentation", "Views"] {
            let url = Self.sources.appendingPathComponent(dir)
            let items = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            for item in items where item.pathExtension == "swift" && item.lastPathComponent.hasPrefix("PersonPicker") {
                #expect(paths.contains(item.standardizedFileURL.path), "\(dir)/\(item.lastPathComponent) must be in the lint scan")
            }
        }
        // Each file once (a duplicated entry would double-report offences).
        #expect(scanned.count == paths.count, "duplicate entries in the scan list")
    }

    /// Milestone 5, C10: FramingFormatter.swift is scanned (and must exist); the recorder views (C12) are covered by
    /// the whole-directory Views scan, whatever exists now or later.
    @Test func recorderFilesAreScanned() throws {
        let scanned = Self.filesToScan()
        let paths = Set(scanned.map(\.standardizedFileURL.path))
        let formatter = Self.sources.appendingPathComponent("Presentation/FramingFormatter.swift")
        #expect(paths.contains(formatter.standardizedFileURL.path), "FramingFormatter.swift must be scanned")
        #expect(FileManager.default.fileExists(atPath: formatter.path), "FramingFormatter.swift must exist")
        let views = Self.sources.appendingPathComponent("Views")
        let items = try FileManager.default.contentsOfDirectory(at: views, includingPropertiesForKeys: nil)
        let recorderViews = ["CameraPreview.swift", "FramingBanner.swift", "PermissionDeniedView.swift"]
        for item in items where item.pathExtension == "swift"
            && (item.lastPathComponent.hasPrefix("Recorder") || recorderViews.contains(item.lastPathComponent)) {
            #expect(paths.contains(item.standardizedFileURL.path), "Views/\(item.lastPathComponent) must be in the lint scan")
        }
        // Planted future files would be picked up: the Views scan is a directory listing, not a name list.
        #expect(scanned.filter { $0.pathComponents.contains("Views") }.count
            == items.filter { $0.pathExtension == "swift" }.count)
        #expect(scanned.count == paths.count, "duplicate entries in the scan list")
    }

    @Test func scannerFlagsProseAndIgnoresNonProse() {
        #expect(Self.proseLiterals(in: #"Text("Depth met")"#) == ["Depth met"])
        #expect(Self.proseLiterals(in: #"let s = "Hello""#) == ["Hello"])
        #expect(Self.proseLiterals(in: #"let s = "not measurable""#) == ["not measurable"])
        #expect(Self.proseLiterals(in: #"String(format: "%d:%02d", a, b)"#).isEmpty)
        #expect(Self.proseLiterals(in: #"let s = """#).isEmpty)
        #expect(Self.proseLiterals(in: #"let s = "\u{00B0}""#).isEmpty)
        #expect(Self.proseLiterals(in: #"Text("Hi there") // copy-ok"#).isEmpty)
        // Curly quotes inside a literal neither end it nor hide it (M5 P6: the ambiguous banner quotes the button).
        #expect(Self.proseLiterals(in: "Text(\"Tap \u{201C}Change person\u{201D} to choose\")")
            == ["Tap \u{201C}Change person\u{201D} to choose"])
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
