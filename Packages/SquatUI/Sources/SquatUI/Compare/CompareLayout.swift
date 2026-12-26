import Foundation

/// Sizes of the side-by-side screen (C11). Aspect = width / height; unusable = 9/16.
public struct CompareLayout: Sendable, Equatable {
    public static let spacing: CGFloat = 8
    /// Smallest side of anything tappable.
    public static let minimumTarget: CGFloat = 44
    /// The panes never take more than this share of the container's height.
    static let maximumPaneShare: CGFloat = 0.55
    static let fallbackAspect = 9.0 / 16.0

    /// Width of each of the two equal columns.
    public let columnWidth: CGFloat
    /// One height for both panes: what the taller video needs at `columnWidth`, capped.
    public let paneHeight: CGFloat
    /// The table goes one side under the other at accessibility text sizes; the videos stay side by side.
    public let stacksTable: Bool

    /// Zero, negative or non-finite sizes give 0, never a negative or NaN size.
    public init(containerSize: CGSize, aspectA: Double, aspectB: Double, isAccessibilitySize: Bool) {
        let column = Self.usable((containerSize.width - Self.spacing) / 2)
        let tallest = CGFloat(min(Self.aspect(aspectA), Self.aspect(aspectB)))
        columnWidth = column
        paneHeight = Self.usable(min(column / tallest, Self.usable(containerSize.height) * Self.maximumPaneShare))
        stacksTable = isAccessibilitySize
    }

    private static func usable(_ length: CGFloat) -> CGFloat { length.isFinite ? max(length, 0) : 0 }

    private static func aspect(_ value: Double) -> Double { value.isFinite && value > 0 ? value : fallbackAspect }
}
