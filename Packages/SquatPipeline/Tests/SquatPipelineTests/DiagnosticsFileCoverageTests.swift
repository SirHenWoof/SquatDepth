import SquatCore
import Testing
@testable import SquatPipeline

/// Guards the hand-written field tables in `DiagnosticsFileCodec.ConfigurationDTO`: a new
/// `SquatAnalyzer.Configuration` field must be added there or replays would silently use its default.
@Suite("DiagnosticsFile configuration coverage")
struct DiagnosticsFileCoverageTests {
    @Test func everyConfigurationFieldIsListed() {
        let fields = Set(Mirror(reflecting: SquatAnalyzer.Configuration()).children.compactMap(\.label))
        let listed = Set(DiagnosticsFileCodec.ConfigurationDTO.doubles.map(\.0) + DiagnosticsFileCodec.ConfigurationDTO.ints.map(\.0))
        #expect(fields == listed)
        #expect(DiagnosticsFileCodec.ConfigurationDTO.doubles.count + DiagnosticsFileCodec.ConfigurationDTO.ints.count == listed.count)
    }
}
