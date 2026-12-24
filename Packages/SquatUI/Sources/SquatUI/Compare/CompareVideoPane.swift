import SwiftUI

/// One side of the comparison (C17): a compact video with skeleton and depth line that fills the frame its
/// parent gives it. Contract: Tests/SquatUITests/CompareVideoPaneTests.swift.
struct CompareVideoPane: View {
    let playback: PlaybackModel
    /// Visible side name.
    let name: String
    /// Chip shown while this side holds its first or last frame; nil otherwise.
    let holdingText: String?
    /// The label of the pane's single accessibility element.
    let accessibilityLabel: String
    let topOfKneeOffset: Double
    let contentAspect: Double

    init(
        playback: PlaybackModel, name: String, holdingText: String?, accessibilityLabel: String,
        topOfKneeOffset: Double, contentAspect: Double
    ) {
        self.playback = playback
        self.name = name
        self.holdingText = holdingText
        self.accessibilityLabel = accessibilityLabel
        self.topOfKneeOffset = topOfKneeOffset
        self.contentAspect = contentAspect
    }

    var content: PlaybackSection.Content { .unavailable(message: name) }  // stub (E3)

    var body: some View { EmptyView() }  // stub (E3)
}
