import Foundation
import Testing
@testable import SquatPipeline

private func decode(_ json: String) throws -> FixtureLabel {
    try FixtureLabel.decode(from: Data(json.utf8))
}

private let full = """
{
  "schemaVersion": 1,
  "video": "back-squat-side-01.mov",
  "notes": "bright gym, phone on tripod",
  "cameraAngle": "side",
  "expectedWarnings": ["lowOverallConfidence"],
  "reps": [
    { "bottomTime": 2.4, "verdict": "pass", "notes": "clearly below parallel" },
    { "bottomTime": 6.1, "verdict": "fail" },
    { "bottomTime": 9.8, "verdict": "uncertain", "notes": "right at parallel" }
  ]
}
"""

@Suite("Fixture label schema v1")
struct FixtureLabelTests {
    @Test func decodesAFullLabel() throws {
        let l = try decode(full)
        #expect(l == FixtureLabel(
            schemaVersion: 1, video: "back-squat-side-01.mov", notes: "bright gym, phone on tripod",
            cameraAngle: .side, expectedWarnings: ["lowOverallConfidence"],
            reps: [
                FixtureRepLabel(bottomTime: 2.4, verdict: .pass, notes: "clearly below parallel"),
                FixtureRepLabel(bottomTime: 6.1, verdict: .fail),
                FixtureRepLabel(bottomTime: 9.8, verdict: .uncertain, notes: "right at parallel"),
            ]))
    }

    @Test func repNotesAreOptional() throws {
        let l = try decode(full)
        #expect(l.reps[1].notes == nil)
    }

    @Test(arguments: [("side", CameraAngle.side), ("45", CameraAngle.deg45), ("front", CameraAngle.front)])
    func cameraAnglesDecode(raw: String, expected: CameraAngle) throws {
        let json = full.replacingOccurrences(of: "\"side\"", with: "\"\(raw)\"")
        #expect(try decode(json).cameraAngle == expected)
    }

    @Test func emptyRepsAndWarningsAreValid() throws {
        let l = try decode(#"{"schemaVersion":1,"video":"a.mov","notes":"","cameraAngle":"45","expectedWarnings":[],"reps":[]}"#)
        #expect(l.reps.isEmpty && l.expectedWarnings.isEmpty)
    }

    @Test func unknownSchemaVersionIsAClearError() throws {
        let json = full.replacingOccurrences(of: "\"schemaVersion\": 1", with: "\"schemaVersion\": 2")
        let error = #expect(throws: FixtureLabelError.self) { try decode(json) }
        #expect(error == .unsupportedSchemaVersion(2))
        let text = error?.localizedDescription ?? ""
        #expect(text.contains("schemaVersion"), "message should name the field: \(text)")
        #expect(text.contains("2"), "message should name the version found: \(text)")
    }

    @Test func schemaVersionIsCheckedBeforeOtherFields() {
        // A future schema may rename fields; the user must see the version problem, not a field error.
        #expect(throws: FixtureLabelError.unsupportedSchemaVersion(7)) {
            try decode(#"{"schemaVersion":7,"somethingNew":true}"#)
        }
    }

    @Test func versionZeroIsUnsupported() {
        #expect(throws: FixtureLabelError.unsupportedSchemaVersion(0)) {
            try decode(full.replacingOccurrences(of: "\"schemaVersion\": 1", with: "\"schemaVersion\": 0"))
        }
    }

    @Test func missingSchemaVersionIsMalformed() {
        let error = #expect(throws: FixtureLabelError.self) {
            try decode(#"{"video":"a.mov","notes":"","cameraAngle":"side","expectedWarnings":[],"reps":[]}"#)
        }
        guard case .malformed? = error else { Issue.record("expected .malformed, got \(String(describing: error))"); return }
    }

    @Test func notJSONIsMalformed() {
        let error = #expect(throws: FixtureLabelError.self) { try decode("not json at all") }
        guard case .malformed? = error else { Issue.record("expected .malformed, got \(String(describing: error))"); return }
    }

    @Test(arguments: [
        ("\"verdict\": \"pass\"", "\"verdict\": \"maybe\""),
        ("\"cameraAngle\": \"side\"", "\"cameraAngle\": \"overhead\""),
        ("\"bottomTime\": 2.4", "\"bottomTime\": \"soon\""),
        ("\"video\": \"back-squat-side-01.mov\",", ""),
    ])
    func badFieldsAreMalformed(from: String, to: String) {
        let error = #expect(throws: FixtureLabelError.self) { try decode(full.replacingOccurrences(of: from, with: to)) }
        guard case .malformed? = error else { Issue.record("expected .malformed, got \(String(describing: error))"); return }
    }

    @Test func everyCommittedLabelDecodes() throws {
        let files = (try? FileManager.default.contentsOfDirectory(at: FixturePaths.labels, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            let label = try FixtureLabel.decode(from: Data(contentsOf: file))
            #expect(!label.video.isEmpty, "\(file.lastPathComponent): video must name the clip")
            #expect(file.deletingPathExtension().lastPathComponent == (label.video as NSString).deletingPathExtension,
                    "\(file.lastPathComponent): label file should be named after its video")
        }
    }

    @Test func committedManifestDecodes() throws {
        let data = try Data(contentsOf: FixturePaths.manifest)
        let manifest = try JSONDecoder().decode(FixtureManifest.self, from: data)
        #expect(manifest.schemaVersion == 1)
        for e in manifest.videos {
            #expect(e.sha256.count == 64 && e.sha256 == e.sha256.lowercased())
            #expect(e.size > 0)
        }
    }
}
