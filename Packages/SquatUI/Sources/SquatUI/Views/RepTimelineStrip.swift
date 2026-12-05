import SwiftUI

/// The rep markers under the player (D10): one SEPARATE accessible button per marker, placed horizontally by
/// its bottom time over the clip duration. Tapping (or activating with VoiceOver) calls `onSelect(repNumber)`
/// (the section wires it to `PlaybackModel.jump(toRep:)`).
///
/// Contract (pinned by PlaybackViewContractTests / AccessibilityContractTests):
/// - `items`: one `Item` per marker, same order, copying `symbol`, `label` and `accessibilityLabel`
///   VERBATIM from the formatter's marker (no wording of its own; front view: the formatter already
///   appended the caveat to each accessibility label), `fraction = Self.fraction(forPlayerTime: marker.bottomTime, duration:)`.
/// - `fraction(forPlayerTime:duration:)`: `t / duration` clamped to 0...1; 0 when `duration` is not finite or
///   <= 0 or `t` is not finite (the markers stay listed so VoiceOver can still reach them).
/// - Each marker is a `Button` showing `Image(systemName: item.symbol)` (shape differs per kind, not only
///   colour) with `.accessibilityLabel(item.accessibilityLabel)`; the markers are NOT combined into one
///   element. Marker x = fraction * strip width (the 44 pt hit target is kept inside the strip at the ends).
/// - The strip itself is an accessibility container (`Copy.repMarkersLabel`); the markers stay separate buttons
///   in time order. Colour only reinforces the symbol.
struct RepTimelineStrip: View {
    struct Item: Sendable, Equatable, Identifiable {
        var repNumber: Int
        var id: Int { repNumber }
        var symbol: String
        var label: String
        var accessibilityLabel: String
        /// Horizontal position over the strip, 0...1.
        var fraction: Double
    }

    let markers: [OverlayPresentation.Marker]
    /// Clip duration in seconds on the PLAYER timeline (the same timeline as `Marker.bottomTime`).
    let duration: TimeInterval
    var onSelect: (Int) -> Void

    init(markers: [OverlayPresentation.Marker], duration: TimeInterval, onSelect: @escaping (Int) -> Void = { _ in }) {
        self.markers = markers
        self.duration = duration
        self.onSelect = onSelect
    }

    var items: [Item] {
        markers.map { marker in
            Item(repNumber: marker.repNumber, symbol: marker.symbol, label: marker.label,
                 accessibilityLabel: marker.accessibilityLabel,
                 fraction: Self.fraction(forPlayerTime: marker.bottomTime, duration: duration))
        }
    }

    static func fraction(forPlayerTime t: TimeInterval, duration: TimeInterval) -> Double {
        guard duration.isFinite, duration > 0, t.isFinite else { return 0 }
        return min(max(t / duration, 0), 1)
    }

    /// Minimum hit target (Apple HIG).
    private static let markerSize: CGFloat = 44

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.secondary.opacity(0.3))
                    .frame(height: 4)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                ForEach(items) { item in
                    Button { onSelect(item.repNumber) } label: {
                        Image(systemName: item.symbol)
                            .font(.title3)
                            .foregroundStyle(Self.tint(forSymbol: item.symbol))
                            .frame(width: Self.markerSize, height: Self.markerSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.accessibilityLabel)
                    .accessibilityInputLabels([item.label])
                    .position(x: Self.markerX(fraction: item.fraction, width: width), y: geometry.size.height / 2)
                }
            }
        }
        .frame(height: Self.markerSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Copy.repMarkersLabel)
    }

    /// `fraction * width`, nudged so the whole hit target stays inside the strip.
    private static func markerX(fraction: Double, width: CGFloat) -> CGFloat {
        let half = markerSize / 2
        guard width > markerSize else { return width / 2 }
        return min(max(CGFloat(fraction) * width, half), width - half)
    }

    /// Reinforcing colour only; the symbol shape already differs per kind (same mapping as `RepRowView`).
    private static func tint(forSymbol symbol: String) -> Color {
        switch symbol {
        case Copy.symbolPass: .green
        case Copy.symbolFail: .red
        case Copy.symbolUncertain: .orange
        default: .secondary
        }
    }
}
