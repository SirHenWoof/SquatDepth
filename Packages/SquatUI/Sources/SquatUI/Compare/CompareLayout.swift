import Foundation

/// Sizes of the side-by-side screen (C11). Aspect = width / height; unusable = 9/16.
public struct CompareLayout: Sendable, Equatable {
    public static let spacing: CGFloat = 8
    public static let minimumTarget: CGFloat = 44

    public let columnWidth: CGFloat
    public let paneHeight: CGFloat
    public let stacksTable: Bool

    public init(containerSize: CGSize, aspectA: Double, aspectB: Double, isAccessibilitySize: Bool) {
        columnWidth = 0  // TEST STUB
        paneHeight = 0
        stacksTable = false
    }
}
