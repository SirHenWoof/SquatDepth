import CoreGraphics
import SwiftUI
#if os(iOS)
import AVFoundation
import SquatPipeline
import UIKit
#endif

// M5 C12: the live camera preview. iOS: a UIViewRepresentable hosting an AVCaptureVideoPreviewLayer on
// `CapturePreviewSource.session`, with the preview connection's `videoRotationAngle` set to
// `portraitRotationAngle` on BOTH cameras (C11 gives no preview layer to the RotationCoordinator). macOS and tests:
// a placeholder (`isPlaceholder == true`). Contract: RecorderViewTests.
//
// The preview connection is replaced when the controller swaps the camera input, so the angle is re-applied on
// layout, when the session's inputs change (KVO), when it starts running and when an input's format changes.
// When a connection cannot take 90 degrees, `AVCaptureDevice.RotationCoordinator` with this preview layer supplies
// the horizon-level preview angle instead. Device-only: neither path runs in `swift test` (macOS).
struct CameraPreview: View {
    /// AVCaptureConnection.videoRotationAngle for portrait (the app is portrait-only, D2).
    static let portraitRotationAngle: CGFloat = 90

    #if os(iOS)
    let source: CapturePreviewSource?

    init(source: CapturePreviewSource) {
        self.source = source
    }
    #endif

    /// The placeholder (no camera).
    init() {
        #if os(iOS)
        source = nil
        #endif
    }

    /// True when there is no camera to show (always on macOS).
    var isPlaceholder: Bool {
        #if os(iOS)
        source == nil
        #else
        true
        #endif
    }

    var body: some View {
        #if os(iOS)
        if let source {
            CapturePreviewRepresentable(session: source.session)
                .accessibilityHidden(true)
        } else {
            placeholder
        }
        #else
        placeholder
        #endif
    }

    private var placeholder: some View {
        Color.black.accessibilityHidden(true)
    }
}

#if os(iOS)
/// Hosts the preview layer for one capture session.
private struct CapturePreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.attach(session)
        return view
    }

    func updateUIView(_ view: PreviewLayerView, context: Context) {
        view.attach(session)
    }

    static func dismantleUIView(_ view: PreviewLayerView, coordinator: ()) {
        view.detach()
    }
}

/// A view whose backing layer is an `AVCaptureVideoPreviewLayer`, kept at the portrait rotation.
private final class PreviewLayerView: UIView {
    override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    private var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer  // layerClass guarantees the type
    }

    private var inputsObservation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    /// Fallback only (a connection that cannot take `portraitRotationAngle`).
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var coordinatedDevice: AVCaptureDevice?

    func attach(_ session: AVCaptureSession) {
        guard previewLayer.session !== session else { return }
        detach()
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill

        // Inputs change on the controller's session queue: hop to the main actor to touch the layer.
        inputsObservation = session.observe(\.inputs, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.applyPortraitRotation() }
        }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            AVCaptureSession.didStartRunningNotification, AVCaptureInput.Port.formatDescriptionDidChangeNotification,
        ]
        for name in names {
            notificationTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyPortraitRotation() }
            })
        }
        applyPortraitRotation()
    }

    func detach() {
        inputsObservation?.invalidate()
        inputsObservation = nil
        notificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        notificationTokens = []
        rotationCoordinator = nil
        coordinatedDevice = nil
        previewLayer.session = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyPortraitRotation()
    }

    /// Portrait on both cameras: `videoRotationAngle = portraitRotationAngle` on the preview connection, else the
    /// RotationCoordinator's horizon-level preview angle.
    private func applyPortraitRotation() {
        guard let connection = previewLayer.connection else { return }
        let angle = CameraPreview.portraitRotationAngle
        if connection.isVideoRotationAngleSupported(angle) {
            if connection.videoRotationAngle != angle { connection.videoRotationAngle = angle }
            return
        }
        guard let device = currentVideoDevice() else { return }
        if coordinatedDevice !== device {
            rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            coordinatedDevice = device
        }
        guard let coordinatorAngle = rotationCoordinator?.videoRotationAngleForHorizonLevelPreview,
              connection.isVideoRotationAngleSupported(coordinatorAngle) else { return }
        if connection.videoRotationAngle != coordinatorAngle { connection.videoRotationAngle = coordinatorAngle }
    }

    private func currentVideoDevice() -> AVCaptureDevice? {
        previewLayer.session?.inputs
            .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first { $0.hasMediaType(.video) }
    }
    // No deinit: `dismantleUIView` detaches; NSKeyValueObservation invalidates itself when released, and the
    // notification blocks hold the view weakly.
}
#endif
