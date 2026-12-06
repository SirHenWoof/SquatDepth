import Foundation
import SquatCore

// M5 C10: pure mapping from the live framing guide's status to what the framing banner shows.
// Contract: FramingFormatterTests. Advice only (D4): nothing here blocks or implies blocking recording.

/// What the framing banner shows for one `FramingStatus`. Views read only this.
public struct FramingPresentation: Sendable, Equatable {
    public enum Tone: Sendable, Equatable, CaseIterable {
        /// `.ready`: whole body in view.
        case ready
        /// Any `FramingIssue`: advice, never a block.
        case advisory
        /// `.waiting`: the guide has not settled yet.
        case waiting
    }

    /// Short headline readable at about 3 m.
    public let title: String
    /// One short sentence of advice.
    public let detail: String
    /// SF Symbol, distinct per status.
    public let symbolName: String
    public let tone: Tone

    public init(title: String, detail: String, symbolName: String, tone: Tone) {
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.tone = tone
    }

    /// `Copy.framingAccessibilityLabel(title:detail:)`.
    public var accessibilityLabel: String {
        Copy.framingAccessibilityLabel(title: title, detail: detail)
    }
}

public enum FramingFormatter {
    /// Maps every status to its own title, detail, symbol and tone (all wording and symbols from `Copy`).
    public static func present(_ status: FramingStatus) -> FramingPresentation {
        switch status {
        case .waiting:
            FramingPresentation(title: Copy.framingWaitingTitle, detail: Copy.framingWaitingDetail,
                                symbolName: Copy.framingSymbolWaiting, tone: .waiting)
        case .ready:
            FramingPresentation(title: Copy.framingReadyTitle, detail: Copy.framingReadyDetail,
                                symbolName: Copy.framingSymbolReady, tone: .ready)
        case .issue(let issue):
            advisory(issue)
        }
    }

    private static func advisory(_ issue: FramingIssue) -> FramingPresentation {
        let (title, detail, symbol): (String, String, String) = switch issue {
        case .noPerson: (Copy.framingNoPersonTitle, Copy.framingNoPersonDetail, Copy.framingSymbolNoPerson)
        case .headOrFeetCutOff: (Copy.framingCutOffTitle, Copy.framingCutOffDetail, Copy.framingSymbolCutOff)
        case .tooFar: (Copy.framingTooFarTitle, Copy.framingTooFarDetail, Copy.framingSymbolTooFar)
        case .tooClose: (Copy.framingTooCloseTitle, Copy.framingTooCloseDetail, Copy.framingSymbolTooClose)
        case .facingCamera:
            (Copy.framingFacingCameraTitle, Copy.framingFacingCameraDetail, Copy.framingSymbolFacingCamera)
        case .otherPerson:
            (Copy.framingOtherPersonTitle, Copy.framingOtherPersonDetail, Copy.framingSymbolOtherPerson)
        case .poorVisibility:
            (Copy.framingPoorVisibilityTitle, Copy.framingPoorVisibilityDetail, Copy.framingSymbolPoorVisibility)
        case .phoneTilted:
            (Copy.framingPhoneTiltedTitle, Copy.framingPhoneTiltedDetail, Copy.framingSymbolPhoneTilted)
        }
        return FramingPresentation(title: title, detail: detail, symbolName: symbol, tone: .advisory)
    }

    /// Recording elapsed time, "m:ss", whole seconds rounded DOWN (59.9 -> "0:59"); minutes are not capped
    /// (600 -> "10:00"); negative, NaN or infinite -> "0:00".
    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite && seconds > 0 ? Int(min(seconds, 1e9).rounded(.down)) : 0
        let rest = whole % 60
        return "\(whole / 60):" + (rest < 10 ? "0" : "") + "\(rest)"
    }
}
