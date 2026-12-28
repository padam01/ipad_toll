import SwiftUI
import UIKit

@main
struct iPadTollNativeApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }
}
