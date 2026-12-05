import SquatUI
import SwiftUI
import UIKit

@main
struct SquatDepthApp: App {
    @State private var isBusy = false

    var body: some Scene {
        WindowGroup {
            RootView(isBusy: $isBusy)
                .onChange(of: isBusy) { _, busy in
                    // Keep the screen awake while a video is being copied or analysed.
                    UIApplication.shared.isIdleTimerDisabled = busy
                }
        }
    }
}
