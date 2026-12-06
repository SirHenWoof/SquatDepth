import Foundation
import Testing

/// SquatCore stays pure Swift (CLAUDE.md): no UI, capture, media or motion frameworks. Scans every source file's
/// import lines (same #filePath approach as SquatUI's copy-lint test). Added with M5 C2/C3, whose live-framing
/// logic must not pull in Vision/AVFoundation/CoreMotion.
@Suite("SquatCore purity")
struct SquatCorePurityTests {
    static let sources: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/SquatCore", isDirectory: true)

    static let forbidden: Set<String> = ["UIKit", "AppKit", "SwiftUI", "AVFoundation", "AVKit", "Vision",
                                         "CoreMotion", "CoreImage", "CoreVideo", "CoreMedia", "Photos", "PhotosUI"]

    @Test func noPlatformFrameworkImports() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 14, "expected SquatCore sources at \(Self.sources.path)")
        #expect(files.contains { $0.lastPathComponent == "FramingAssessor.swift" })
        #expect(files.contains { $0.lastPathComponent == "FramingGuide.swift" })
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                let words = t.split(separator: " ").map(String.init)
                // `import X`, `@testable import X`, `import struct X.Y`, `@preconcurrency import X` ...
                guard let i = words.firstIndex(of: "import"), i + 1 < words.count, !t.hasPrefix("//") else { continue }
                let target = words[(i + 1)...].last ?? ""
                let module = String(target.split(separator: ".").first ?? "")
                #expect(!Self.forbidden.contains(module), "\(file.lastPathComponent): \(t)")
            }
        }
    }
}
