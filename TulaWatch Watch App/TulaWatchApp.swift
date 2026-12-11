import SwiftUI

/// Tula on Apple Watch: glance at today's spending, log an expense in a
/// couple of taps. All data comes from the paired iPhone over
/// WatchConnectivity — see `WatchSessionStore`.
@main
struct TulaWatchApp: App {

    init() {
        WatchSessionStore.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(WatchSessionStore.shared)
                // App-level tint so toolbar buttons, navigation links and
                // list controls pick up the theme the iPhone sent (Saffron
                // until the phone has synced an `accentHex`).
                .tint(WatchSessionStore.shared.snapshot.accentColor)
        }
    }
}
