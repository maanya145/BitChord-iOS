import BitChordCore
import Foundation
import Observation
import UIKit

/// This launch's news of a newer release. It comes up by itself once, and Home's arrow reopens it
/// for as long as the app runs. Nothing is remembered between launches: closing the sheet, however
/// it is closed, only means "not now".
@MainActor @Observable
final class AppUpdateNotice {
    static let shared = AppUpdateNotice()

    private(set) var available: AppUpdate?
    private var wasShown = false
    private var started = false

    var isWaitingToShow: Bool { available != nil && !wasShown }

    /// The delay lets the shell render and queue restoration start before optional network work.
    func checkOnce(after delay: Duration = .seconds(3), session: URLSession = BitChordHTTP.session,
                   launch: AppLaunchOptions = .current) {
        // A UI test launch checks nothing, so a release can't cover what the test drives.
        guard !started, !launch.isUITest else { return }
        started = true
        // The process owns this task so replacing the shell cannot cancel the launch's check.
        Task(priority: .background) { await check(after: delay, session: session) }
    }

    private func check(after delay: Duration, session: URLSession) async {
        do {
            try await Task.sleep(for: delay)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            available = try await AppUpdate.fetch(currentVersion: version, currentBuild: build, session: session)
        } catch {
            DiagnosticLog.shared.record(.warning, category: "AppUpdate", track: nil,
                                        message: "Update check failed (\(type(of: error)))")
        }
    }

    /// Opens the sheet by itself, once nothing else is on screen: a screen's own sheet or alert is
    /// known only to UIKit.
    func showOnce(in router: AppRouter, over screen: @MainActor () -> UIViewController? = CrashReports.screen,
                  checkingEvery interval: Duration = .seconds(1)) async {
        while isWaitingToShow, !Task.isCancelled {
            if router.sheet == nil, let screen = screen(), screen.presentedViewController == nil {
                return present(in: router)
            }
            try? await Task.sleep(for: interval)
        }
    }

    func present(in router: AppRouter) {
        guard let available else { return }
        wasShown = true
        router.present(.update(available))
    }

    /// Android's Download without an APK to fetch: the page opens outside the app and the sheet closes.
    static func download(in router: AppRouter) {
        router.openExternalURL(AppUpdate.downloadURL)
        router.dismissSheet()
    }
}
