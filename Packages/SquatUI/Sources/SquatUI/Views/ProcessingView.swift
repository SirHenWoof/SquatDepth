import SwiftUI

/// Progress screen.
///
/// `.analysis` (default): `progress == nil` means the video is still being copied ("Preparing video...").
/// At 1.0 stage 1 is done but later stages report no progress, so the bar becomes indeterminate ("Analyzing...").
///
/// `.photosExport` (T1.3): Photos is handing over the video (possibly downloading it from iCloud). `progress` is
/// the system's fraction when known (0...1, shown as a bar and percent, including 100% while the file is being
/// staged), else nil ("Preparing video..."). Cancel stops the export, not an analysis, so its hint differs.
struct ProcessingView: View {
    enum Stage: Equatable, Sendable { case analysis, photosExport }

    /// What the screen shows: a determinate bar (percent text, VoiceOver label, caption) or a spinner with a message.
    enum Display: Equatable {
        case determinate(fraction: Double, percentText: String, accessibilityLabel: String, caption: String?)
        case indeterminate(message: String)
    }

    var progress: Double?
    var stage: Stage = .analysis
    var onCancel: () -> Void

    static func percentText(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Pure: the display for `progress` in `stage`.
    static func display(progress: Double?, stage: Stage) -> Display {
        switch stage {
        case .analysis:
            guard let progress, progress < 1 else {
                return .indeterminate(message: progress == nil ? Copy.preparingVideo : Copy.analyzing)
            }
            let fraction = max(progress, 0)
            return .determinate(
                fraction: fraction, percentText: percentText(fraction),
                accessibilityLabel: Copy.progressLabel, caption: nil)
        case .photosExport:
            guard let progress, progress.isFinite else { return .indeterminate(message: Copy.preparingVideo) }
            let fraction = min(max(progress, 0), 1)
            return .determinate(
                fraction: fraction, percentText: percentText(fraction),
                accessibilityLabel: Copy.photosDownloadProgressLabel, caption: Copy.gettingVideoFromPhotos)
        }
    }

    static func cancelHint(for stage: Stage) -> String {
        stage == .photosExport ? Copy.cancelPhotosExportHint : Copy.cancelHint
    }

    var display: Display { Self.display(progress: progress, stage: stage) }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            switch display {
            case let .determinate(fraction, percentText, label, caption):
                VStack(spacing: 12) {
                    if let caption {
                        Text(caption)
                            .font(.title3)
                            .multilineTextAlignment(.center)
                            .accessibilityHidden(true)
                    }
                    ProgressView(value: fraction)
                        .accessibilityLabel(label)
                        .accessibilityValue(percentText)
                    Text(percentText)
                        .font(.title2.monospacedDigit())
                        .accessibilityHidden(true)
                }
            case let .indeterminate(message):
                VStack(spacing: 12) {
                    ProgressView()
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            Button(Copy.cancel, action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(Copy.cancel)
                .accessibilityHint(Self.cancelHint(for: stage))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
