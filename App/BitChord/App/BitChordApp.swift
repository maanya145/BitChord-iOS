import SwiftUI
import UIKit
import WidgetKit

// Ports MainActivity.kt's entry point and BitChordApplication.kt's process start.

@main
struct BitChordApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// UIKit callbacks SwiftUI has no modifier for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Finished background downloads wake the app here; the download queue takes them over. A wake
    /// that launched the process has no window and so no model yet, which ``SystemAppAccess`` builds.
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated {
            guard let model = SystemAppAccess.model() else {
                completionHandler()
                return
            }
            let done = UncheckedSendableBox(completionHandler)
            model.downloads.handleBackgroundEvents(identifier: identifier) { done.value() }
        }
    }

    /// Stops playback and resets widgets to idle when the user removes the app from the App Switcher.
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        MainActor.assumeIsolated {
            guard sceneSessions.contains(where: { $0.role == .windowApplication }) else { return }
            if let model = AppModel.current {
                model.handleWindowSceneRemoved(excludingSessions: sceneSessions, disconnectedScene: nil)
            } else {
                NowPlayingSnapshot.clear()
                NowPlayingSnapshot.clearArtwork()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}

/// Carries a non-Sendable closure UIKit hands over across an isolation boundary it doesn't cross.
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
