import Foundation
import Testing

// C11: iOS-only capture code is excluded cleanly from the macOS build (this suite running at all proves the package
// still builds and tests on macOS). Source-level rules for Sources/SquatPipeline/Capture/:
// - A file that uses AVCaptureSession/AVCaptureDevice/AVCaptureVideoDataOutput or imports UIKit (outside comments) is
//   wrapped whole: its first code line is `#if os(iOS)` and its last is `#endif`.
// - The pure helpers are compiled on both platforms: no `#if os(`, no UIKit import, no AVCapture* API.
// - The controller file exists and is iOS-only.

private let captureDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/SquatPipeline/Capture", isDirectory: true)

private let pureHelpers = ["CaptureFormatChooser.swift", "CaptureRotation.swift", "CaptureEvents.swift",
                           "ClipTimeline.swift", "StorageReader.swift", "RecordingLimits.swift"]
private let iOSOnly = ["CaptureSessionController.swift"]

/// Code lines: `//` comments and blank lines removed.
private func codeLines(_ url: URL) throws -> [String] {
    try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines).compactMap { line in
        var code = line
        if let r = code.range(of: "//") { code = String(code[..<r.lowerBound]) }
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private func usesIOSOnlyAPI(_ lines: [String]) -> Bool {
    lines.contains { line in
        line == "import UIKit" || line.contains("AVCaptureSession") || line.contains("AVCaptureDevice")
            || line.contains("AVCaptureVideoDataOutput") || line.contains("AVCaptureConnection")
    }
}

@Suite("Capture platform isolation")
struct CapturePlatformIsolationTests {

    @Test("the C11 files exist")
    func filesExist() {
        for name in pureHelpers + iOSOnly {
            #expect(FileManager.default.fileExists(atPath: captureDir.appendingPathComponent(name).path), "\(name)")
        }
    }

    @Test("every capture file using iOS-only API is wrapped whole in #if os(iOS)")
    func iOSOnlyFilesWrapped() throws {
        let files = try FileManager.default.contentsOfDirectory(at: captureDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let lines = try codeLines(file)
            guard usesIOSOnlyAPI(lines) else { continue }
            #expect(lines.first == "#if os(iOS)", "\(file.lastPathComponent) must start with #if os(iOS)")
            #expect(lines.last == "#endif", "\(file.lastPathComponent) must end with #endif")
        }
    }

    @Test("the controller is iOS-only", arguments: iOSOnly)
    func controllerIsIOSOnly(name: String) throws {
        let lines = try codeLines(captureDir.appendingPathComponent(name))
        #expect(lines.first == "#if os(iOS)")
        #expect(lines.last == "#endif")
    }

    @Test("pure helpers compile on every platform", arguments: pureHelpers)
    func pureHelpersArePortable(name: String) throws {
        let lines = try codeLines(captureDir.appendingPathComponent(name))
        #expect(!lines.contains { $0.hasPrefix("#if os(") }, "\(name) must not be platform-conditional")
        #expect(!usesIOSOnlyAPI(lines), "\(name) must not touch AVCapture*/UIKit")
    }
}
