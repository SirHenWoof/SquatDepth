import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// The pipeline-2 trim fields in the `.squatdiag` configuration JSON.
@Suite("DiagnosticsFile trim configuration")
struct DiagnosticsTrimConfigurationTests {
    private typealias DTO = DiagnosticsFileCodec.ConfigurationDTO

    @Test func trimFieldsRoundTrip() throws {
        for trim in [false, true] {
            var c = SquatAnalyzer.Configuration()
            c.trimToSquats = trim
            c.trimPadding = 2.5
            let back = try JSONDecoder().decode(DTO.self, from: JSONEncoder().encode(DTO(c))).value
            #expect(back == c)
        }
    }

    /// A pipeline-1 export has no trim keys: they decode to the defaults, the other fields as stored.
    @Test func olderPayloadWithoutTrimKeysDecodesToTheDefaults() throws {
        let old = Data(#"{"depthBand": 0.04, "minFrames": 6}"#.utf8)
        let c = try JSONDecoder().decode(DTO.self, from: old).value
        #expect(c.trimToSquats == true && c.trimPadding == 5)
        #expect(c.depthBand == 0.04 && c.minFrames == 6)
    }
}
