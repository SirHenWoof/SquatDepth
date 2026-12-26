import Foundation
import Testing

/// Photos picks must hand over the ORIGINAL file. With the default `.automatic` encoding, Photos may transcode an
/// iPhone HDR (HLG, 10-bit HEVC) clip to a "compatible" SDR copy, so the phone analyzes different pixels than
/// the original the Mac sees (IMG_7510 2: the phone lost the lifter that the Mac tracks). Source check: the
/// PhotosPicker modifier cannot be executed in a test.
@Suite("Photos import encoding")
struct PhotosImportEncodingTests {
    @Test(arguments: ["Views/ImportView.swift", "Compare/CompareSlotView.swift"])
    func photosPickerRequestsTheCurrentEncoding(file: String) throws {
        let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SquatUI/\(file)"), encoding: .utf8)
        let pickers = src.components(separatedBy: "PhotosPicker(").count - 1
        let current = src.components(separatedBy: "matching: .videos, preferredItemEncoding: .current").count - 1
        #expect(pickers >= 1, "setup: found the Photos picker")
        #expect(current == pickers, "every PhotosPicker must request the current encoding (no transcode)")
    }
}
