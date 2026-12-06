import SquatPipeline

extension SubjectSelection {
    /// The single "can change person" rule (D14): `pickableTracks().count >= 2`. Used by `ResultsFormatter`
    /// (`canChangePerson`) and `AnalysisViewModel` (`canChangePerson`, ambiguous routing).
    var offersPersonChoice: Bool { pickableTracks().count >= 2 }
}
