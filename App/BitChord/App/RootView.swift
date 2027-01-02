import BitChordCore
import SwiftUI

/// The window's root: builds the app once and hands it to every view through the environment.
///
/// In the unit-test host no app is built (tests construct what they exercise), so a test run
/// never starts the engine, restores a queue or talks to the network.
struct RootView: View {
    // `AppModel.current` first: a widget button, Siri or CarPlay may have started the app in the
    // background before any window existed (SystemAppAccess), and there must be one app, not two.
    @State private var model: AppModel? = RootView.isUnitTestHost ? nil : (AppModel.current ?? AppModel.live())

    /// XCTest injects its configuration into the host app's environment; UI tests don't (their
    /// runner is a separate process), so they get the real app.
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some View {
        if let model {
            AppShell(model: model)
        } else {
            Color(.systemBackground)
        }
    }
}

/// The running app: the tab shell with every environment value it reads, the theme and language,
/// deep links, and the scene lifecycle.
struct AppShell: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var updateNotice = AppUpdateNotice.shared
    @State private var crashReports = CrashReports.shared
    @State private var showsWelcome = false
    @State private var playlistApproval: OfflineSyncController.Approval?

    private var nextPlaylistApproval: OfflineSyncController.Approval? {
        guard scenePhase == .active, !showsWelcome, !crashReports.isAsking,
              model.router.sheet == nil,
              !model.router.nowPlaying.isPresented else { return nil }
        return model.offlineSync.approvals.first
    }

    var body: some View {
        RootTabView()
            .id(model.languageRevision)
            .environment(model)
            .environment(model.router)
            .environment(model.player)
            .environment(model.settings)
            .environment(model.likeState)
            .environment(model.searchHistory)
            // Theme.kt: System follows the device; Light and Dark force it on every screen,
            // presented sheets included.
            .preferredColorScheme(model.settings.themeMode.colorScheme)
            // The in-app language (LanguageBundle): number formats and right-to-left mirroring.
            .environment(\.locale, LanguageBundle.locale)
            .environment(\.layoutDirection, LanguageBundle.layoutDirection)
            .onOpenURL { url in model.open(url) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { model.open(url) }
            }
            .onChange(of: scenePhase) { _, phase in
                model.scenePhaseChanged(phase)
            }
            .task(id: nextPlaylistApproval?.id) {
                playlistApproval = nil
                guard let next = nextPlaylistApproval else { return }
                do {
                    // Settings also presents sheets locally, outside the router.
                    repeat {
                        try await Task.sleep(for: .milliseconds(400))
                    } while AppRouter.hasActiveModalPresentation()
                    if nextPlaylistApproval?.id == next.id { playlistApproval = next }
                } catch is CancellationError {
                    return
                } catch {
                    DebugLog.d("Downloads", "Playlist confirmation interrupted")
                }
            }
            .alert(item: $playlistApproval) { approval in
                Alert(title: Text(approval.title),
                      message: Text(L10n.playlistSyncConfirm(approval.count)),
                      primaryButton: .default(Text(L10n.download)) {
                          model.offlineSync.respond(to: approval, download: true)
                      },
                      secondaryButton: .cancel(Text(L10n.later)) {
                          model.offlineSync.respond(to: approval, download: false)
                      })
            }
            .task { model.start() }
            // There from the first frame, so no way in; on the way out it drops onto the app like any
            // other cover. Left to animate, Home showed for half a second before it.
            .onAppear {
                guard Welcome.isDue() else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showsWelcome = true }
            }
            .fullScreenCover(isPresented: $showsWelcome) {
                OnboardingScreen { showsWelcome = false }
                    .environment(model)
                    .environment(model.router)
                    .preferredColorScheme(model.settings.themeMode.colorScheme)
                    .environment(\.locale, LanguageBundle.locale)
                    .environment(\.layoutDirection, LanguageBundle.layoutDirection)
            }
            .task(id: crashReports.isAsking && !showsWelcome) {
                if !showsWelcome { await crashReports.ask() }
            }
            .task { updateNotice.checkOnce() }
            .task(id: updateIsDue) {
                if updateIsDue { await updateNotice.showOnce(in: model.router) }
            }
    }

    /// The update comes up by itself only after the welcome, a crash question, and whatever the
    /// router has open. Not in the background, where music can keep the app running for hours.
    private var updateIsDue: Bool {
        updateNotice.isWaitingToShow && scenePhase == .active && !showsWelcome && !crashReports.isAsking
            && model.router.sheet == nil && !model.router.nowPlaying.isPresented
    }
}
