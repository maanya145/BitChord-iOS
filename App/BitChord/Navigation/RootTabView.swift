import BitChordCore
import SwiftUI
import Theming

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.

/// The app's tab shell.
struct RootTabView: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var searchAfterPlayer = false
    @State private var downloadsReady = false
    @State private var activeBrowseItem: BrowseItem?
    @State private var activeBrowseAnchor: CGRect?
    @State private var browseOverlayExpanded = false
    @State private var browseDismissTask: Task<Void, Never>?
    @State private var activeSongItem: Song?
    @State private var activeSongAnchor: CGRect?
    @State private var activeSongShowsPreview = true
    @State private var songOverlayExpanded = false
    @State private var songDismissTask: Task<Void, Never>?

    var body: some View {
        tabShell
        .modifier(PlayerShortcuts(
            enabled: !router.nowPlaying.isPresented && router.sheet == nil &&
                activeBrowseItem == nil && activeSongItem == nil,
            search: { router.select(.search) },
            lyrics: {
                settings.lastPlayerScreen = .lyrics
                router.nowPlaying.open()
            },
            escape: router.selectedTab == .search && router.path(for: .search).isEmpty
                ? { router.leaveSearch() } : nil
        ))
        .overlay(alignment: .bottom) {
            if #available(iOS 26.1, *), !router.nowPlaying.isPresented, router.sheet == nil {
                QueueNoticeOverlay(bottomPadding: player.currentSong != nil ? 132 : 82)
            }
        }
        .overlay {
            if let activeBrowseItem {
                FrostedBrowseMenuOverlay(
                    item: activeBrowseItem,
                    sourceFrame: activeBrowseAnchor,
                    isExpanded: browseOverlayExpanded,
                    onDismiss: { router.dismissSheet() }
                )
                .allowsHitTesting(browseOverlayExpanded)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityHidden(!browseOverlayExpanded)
            }
        }
        .overlay {
            if let activeSongItem {
                FrostedSongMenuOverlay(
                    song: activeSongItem,
                    sourceFrame: activeSongAnchor,
                    showsPreviewCard: activeSongShowsPreview,
                    isExpanded: songOverlayExpanded,
                    onDismiss: { router.dismissSheet() }
                )
                .allowsHitTesting(songOverlayExpanded)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityHidden(!songOverlayExpanded)
            }
        }
        .onChange(of: requestedBrowseItem, initial: true) { _, next in
            syncBrowseOverlay(for: next)
        }
        .onChange(of: requestedSongItem, initial: true) { _, next in
            syncSongOverlay(for: next)
        }
        .sheet(item: modalSheetBinding) { sheet in
            presented(SheetDestination(sheet: sheet))
        }
        .fullScreenCover(isPresented: router.nowPlaying.presentation, onDismiss: {
            // Search can only take keyboard focus once the player releases the window.
            guard searchAfterPlayer else { return }
            searchAfterPlayer = false
            router.select(.search)
        }) {
            // Not themed: the player is always dark, and a forced Light theme from here would
            // compete with its own `.preferredColorScheme(.dark)`.
            presented(NowPlayingScreen(onSearch: {
                searchAfterPlayer = true
                router.nowPlaying.close()
            }), themed: false)
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom }) {
            router.nowPlaying.travel = $0
        }
        .onChange(of: player.currentSong == nil) { _, nothingLoaded in
            // The queue was cleared under an open player.
            if nothingLoaded { router.nowPlaying.close() }
        }
        .environment(\.downloadsReady, downloadsReady)
        // The account menu's answer for the identity requests act as (MainViewModel's
        // `loadAccount` after every identity change): the top bar's photo and the account card.
        .task(id: model.accounts.listenerKey) {
            guard model.accounts.isSignedIn, model.accounts.account == nil else { return }
            await model.accounts.refreshAccount()
        }
        .task {
            // AppModel opens the download manager a moment after launch, off the first frame; the
            // top bar's batch indicator reads it only after that.
            try? await Task.sleep(for: .seconds(2.5))
            downloadsReady = true
            guard !Task.isCancelled else { return }
            let net = model.network.status
            if net.isOnline {
                _ = await DriveBackupManager.shared.syncIfDue(in: model)
            }
        }
        #if DEBUG
        .task { await openAccountDebugTarget() }
        .dockProbe()
        #endif
    }

    private var requestedBrowseItem: BrowseItem? {
        guard !router.nowPlaying.isPresented, case .browseActions(let item) = router.sheet,
              !SpotifyPage.isPage(item.browseId) else { return nil }
        return item
    }

    private var requestedSongItem: Song? {
        guard !router.nowPlaying.isPresented, case .songActions(let song, _) = router.sheet else { return nil }
        return song
    }

    private func syncBrowseOverlay(for next: BrowseItem?) {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        if let next {
            browseDismissTask?.cancel()
            browseDismissTask = nil
            activeBrowseAnchor = router.menuSourceFrame
            activeBrowseItem = next
            browseOverlayExpanded = false
            DispatchQueue.main.async {
                guard activeBrowseItem == next, requestedBrowseItem == next else { return }
                withAnimation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.36, dampingFraction: 0.65)) {
                    browseOverlayExpanded = true
                }
            }
            return
        }

        guard activeBrowseItem != nil else { return }
        if router.sheet != nil || router.nowPlaying.isPresented {
            browseDismissTask?.cancel()
            browseDismissTask = nil
            browseOverlayExpanded = false
            activeBrowseItem = nil
            activeBrowseAnchor = nil
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.11 : 0.22)) {
            browseOverlayExpanded = false
        }
        browseDismissTask?.cancel()
        browseDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 115 : 230))
            } catch {
                return
            }
            guard !Task.isCancelled, requestedBrowseItem == nil else { return }
            browseOverlayExpanded = false
            activeBrowseItem = nil
            activeBrowseAnchor = nil
            browseDismissTask = nil
        }
    }

    private func syncSongOverlay(for next: Song?) {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        if let next {
            songDismissTask?.cancel()
            songDismissTask = nil
            activeSongAnchor = router.menuSourceFrame
            activeSongShowsPreview = router.menuShowsPreviewCard
            activeSongItem = next
            songOverlayExpanded = false
            DispatchQueue.main.async {
                guard activeSongItem == next, requestedSongItem == next else { return }
                let anim: Animation = reduceMotion
                    ? .linear(duration: 0.14)
                    : .spring(response: 0.34, dampingFraction: 0.72)
                withAnimation(anim) { songOverlayExpanded = true }
            }
            return
        }

        guard activeSongItem != nil else { return }
        if router.sheet != nil || router.nowPlaying.isPresented {
            songDismissTask?.cancel()
            songDismissTask = nil
            songOverlayExpanded = false
            activeSongItem = nil
            activeSongAnchor = nil
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.10 : 0.19)) {
            songOverlayExpanded = false
        }
        songDismissTask?.cancel()
        songDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 110 : 200))
            } catch {
                return
            }
            guard !Task.isCancelled, requestedSongItem == nil else { return }
            songOverlayExpanded = false
            activeSongItem = nil
            activeSongAnchor = nil
            songDismissTask = nil
        }
    }

    private var modalSheetBinding: Binding<AppSheet?> {
        Binding(
            get: {
                guard !router.nowPlaying.isPresented else { return nil }
                if requestedBrowseItem != nil { return nil }
                if case .songActions = router.sheet { return nil }
                return router.sheet
            },
            set: { next in
                router.sheet = next
            }
        )
    }

    /// A sheet or cover hung from the TabView, given the environment this view reads. On a Mac
    /// (Catalyst) such a presentation does not inherit it, and its first view reading `AppModel`
    /// stops the app. Passed on from what is here rather than rebuilt from `AppModel`, so a host
    /// that wires its own player or settings keeps them.
    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .environment(model)
            .environment(router)
            .environment(player)
            .environment(settings)
            .environment(likeState)
            .environment(searchHistory)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            // Light and Dark force the theme on presented screens too (Theme.kt).
            .preferredColorScheme(themed ? settings.themeMode.colorScheme : nil)
    }

    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad

    /// On a wide iPad window the tabs are at the top and the system's accessory is stretched across
    /// the whole foot of the window, so the same bar is drawn by us there, centred and no wider
    /// than `floatingBarMaxWidth`. A narrow window has its tab bar at the foot again, and the
    /// accessory fits it.
    private var floatsMiniPlayer: Bool { Self.isPad && widthClass == .regular }

    @available(iOS 26.1, *)
    private func stack(_ tab: AppTab) -> some View {
        TabStack(tab: tab, hostsAccessory: Self.isPad, showsAccessory: floatsMiniPlayer,
                 modalSheetUp: modalSheetBinding.wrappedValue != nil)
    }

    /// Native Liquid Glass tab shell on iOS 26.1+ (scroll-collapsing pill bar, separated circular
    /// Search tab, and system-hosted `MiniPlayer` bottom accessory), falling back cleanly on earlier OS.
    @ViewBuilder
    private var tabShell: some View {
        if #available(iOS 26.1, *) {
            TabView(selection: tabSelection) {
                Tab(value: AppTab.home) {
                    stack(.home)
                } label: {
                    Label(AppTab.home.title, systemImage: AppTab.home.symbol)
                }
                Tab(value: AppTab.explore) {
                    stack(.explore)
                } label: {
                    Label(AppTab.explore.title, systemImage: AppTab.explore.symbol)
                }
                Tab(value: AppTab.radio) {
                    stack(.radio)
                } label: {
                    Label(AppTab.radio.title, systemImage: AppTab.radio.symbol)
                }
                Tab(value: AppTab.library) {
                    stack(.library)
                } label: {
                    Label(AppTab.library.title, systemImage: AppTab.library.symbol)
                }
                Tab(value: AppTab.search, role: .search) {
                    stack(.search)
                } label: {
                    Label(AppTab.search.title, systemImage: AppTab.search.symbol)
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // Gone while a sheet is up: the sheets are see-through and, on iPad, narrower than it.
            .tabViewBottomAccessory(isEnabled: !floatsMiniPlayer && player.currentSong != nil && modalSheetBinding.wrappedValue == nil) {
                MiniPlayerAccessoryHost(tab: router.selectedTab)
            }
        } else {
            TabView(selection: tabSelection) {
                ForEach(AppTab.allCases) { tab in
                    TabStack(tab: tab, hostsAccessory: true)
                        .tabItem { Label(tab.title, systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
        }
    }

    #if DEBUG
    /// `-accountOpen …` (AccountDebugLaunch): the account pages open on the Home tab, stacked the
    /// way they are reached (Settings → Account & integrations → Discord).
    private func openAccountDebugTarget() async {
        switch AccountDebugLaunch.target {
        case .account, .listenBrainzToken, .lastfmLogin:
            router.open(.settings)
            router.open(.account)
        case .discord, .discordToken, .discordStatus, .discordLogin:
            router.open(.settings)
            router.open(.account)
            router.open(.discord)
        case .signIn: router.present(.googleSignIn)
        case .library: router.selectedTab = .library
        case .spotify:
            router.selectedTab = .library
            router.open(.spotify)
        case .spotifyImport:
            router.selectedTab = .library
        case nil:
            if let settingsTarget = SettingsDebugLaunch.take() {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                router.open(.settings)
                if let cat = SettingsCategory(rawValue: settingsTarget) {
                    router.open(.settingsCategory(cat))
                }
            } else if let browseTarget = BrowseDebugLaunch.target {
                if ["search", "searchLibrary", "searchAddons", "searchAddonsDemo"].contains(browseTarget) {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    router.select(.search)
                } else if ["songMenu", "songPopover", "playlistPicker", "newPlaylist"].contains(browseTarget) {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    let sample = BrowseDebugLaunch.sampleRecents[0]
                    if browseTarget == "playlistPicker" {
                        router.present(.playlistPicker([sample]))
                    } else if browseTarget == "newPlaylist" {
                        router.present(.playlistPicker([]))
                    } else if browseTarget == "songPopover" {
                        let screenWidth = UIApplication.shared.connectedScenes
                            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow)?.bounds.width }
                            .first ?? 393
                        let buttonAnchor = CGRect(x: max(20, screenWidth - 56), y: 210, width: 36, height: 44)
                        router.present(.songActions(sample), sourceFrame: buttonAnchor, showsPreviewCard: false)
                    } else {
                        router.present(.songActions(sample), showsPreviewCard: true)
                    }
                }
            } else if DownloadsDemoService.isRequested, !DownloadsDemoService.openTargets.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                router.selectedTab = .library
                router.open(.downloads)
            }
        }
    }
    #endif

    /// Goes through the router so re-selecting a tab pops it to its root and the Search tab
    /// focuses its field.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { tab in
                if tab != router.selectedTab { Haptics.shared.play(.select) }
                router.select(tab)
            }
        )
    }
}

/// One tab: its root screen in a NavigationStack over the router's path for it, with an eased
/// bottom fade scrim under the floating dock (and our own mini player where the system's
/// accessory is not used: before iOS 26.1, and on a wide iPad window).
struct TabStack: View {
    let tab: AppTab
    var hostsAccessory: Bool = false
    /// Changes as an iPad window is resized; `hostsAccessory` never does.
    var showsAccessory: Bool = true
    var modalSheetUp: Bool = false
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    var body: some View {
        let path = router.path(for: tab)
        let usesArtworkWash: Bool = switch path.last {
        case .album, .playlist, .artist: true
        default: false
        }

        NavigationStack(path: pathBinding) {
            root
                .appTopBar(TopBarPlacement(tab: tab, route: nil, path: path))
                .navigationDestination(for: AppRoute.self) { route in
                    RouteDestination(route: route)
                        .appTopBar(TopBarPlacement(tab: tab, route: route, path: path))
                }
        }
        .overlay(alignment: .bottom) {
            if !usesArtworkWash {
                BottomFadeScrim(withMiniPlayer: player.currentSong != nil)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .modifier(BottomAccessoryModifier(tab: tab, hosted: hostsAccessory, shown: showsAccessory,
                                          modalSheetUp: modalSheetUp))
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(get: { router.path(for: tab) }, set: { router.setPath($0, for: tab) })
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .radio: MixesScreen()
        case .library: LibraryScreen()
        case .search: SearchScreen()
        }
    }
}

private struct BottomAccessoryModifier: ViewModifier {
    let tab: AppTab
    let hosted: Bool
    let shown: Bool
    let modalSheetUp: Bool
    @State private var barHeight: CGFloat = 0

    // `shown` is read inside, so resizing the window does not rebuild the tab's pages.
    @ViewBuilder
    func body(content: Content) -> some View {
        if hosted, #available(iOS 26.1, *) {
            // Like the system's accessory, the bar stays behind the keyboard. In the inset itself
            // it would ride up on top of it, so the inset only keeps the bar's space free.
            content
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: shown ? barHeight : 0).allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    if shown {
                        BottomAccessory(tab: tab, modalSheetUp: modalSheetUp)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { barHeight = $0 }
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                    }
                }
        } else if hosted {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if shown { BottomAccessory(tab: tab, modalSheetUp: modalSheetUp) }
            }
        } else {
            content
        }
    }
}

/// The queue notice and the mini player, stacked above the tab bar. Faded out while a sheet is
/// up: the root's sheets are see-through and narrower than the mini player on iPad, so it would
/// show through and beside them. Its space stays, so the page behind does not move.
private struct BottomAccessory: View {
    let tab: AppTab
    let modalSheetUp: Bool
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        // The song and cover menus are not sheets: like the system's accessory, stay under them.
        let covered = accessoryLayout ? modalSheetUp : router.sheet != nil
        stack
            .opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .animation(.easeInOut(duration: 0.2), value: covered)
    }

    /// From iOS 26.1 this only stands in for the system's accessory, so it looks like it and
    /// leaves the notice to `QueueNoticeOverlay`.
    private var accessoryLayout: Bool {
        if #available(iOS 26.1, *) { true } else { false }
    }

    private var notice: QueueNotice? { accessoryLayout ? nil : player.notice }

    private var stack: some View {
        VStack(spacing: 8) {
            if let notice {
                QueueNoticeView(notice: notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        // Every tab has this view: one off screen is cancelled, and must not clear the
                        // notice the visible one has just put up.
                        guard !Task.isCancelled, player.notice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
            if player.currentSong != nil {
                MiniPlayer(tab: tab, accessoryLayout: accessoryLayout)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, accessoryLayout || (player.currentSong == nil && notice == nil) ? 0 : 8)
        .animation(.spring(duration: 0.3), value: notice?.id)
        .animation(.spring(duration: 0.3), value: player.currentSong == nil)
    }
}

/// The screen for a pushed route.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .album(let browseId, let seed), .playlist(let browseId, let seed):
            AlbumPlaylistScreen(browseId: browseId, seed: seed)
        case .artist(let browseId, let seed):
            ArtistScreen(browseId: browseId, seed: seed)
        case .moodGenre(let moodGenre):
            MoodGenreScreen(moodGenre: moodGenre)
        case .moodGrid:
            MoodGridScreen()
        case .history:
            HistoryScreen()
        case .offlineBackup:
            OfflineBackupScreen()
        case .folder(let folder):
            DownloadsScreen(folder: folder)
        case .downloadQueue:
            DownloadManagerScreen()
        case .networkLibrary(let kind):
            NetworkLibraryScreen(kind: kind)
        case .settings:
            SettingsScreen()
        case .settingsCategory(let category):
            SettingsScreen(category: category)
        case .widgets:
            WidgetsScreen()
        case .equalizer:
            EqualizerScreen()
        case .sources:
            SourcesScreen()
        case .account:
            AccountScreen()
        case .discord:
            DiscordScreen()
        case .spotify:
            SpotifyLibraryScreen()
        case .listenTogether:
            ListenTogetherScreen()
        case .replay:
            ReplayScreen()
        case .libraryShowAll(let browseId, let title):
            LibraryShowAllScreen(browseId: browseId, title: title)
        }
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    private var artworkWash: Color? {
        PlayerArtworkLoader.url(for: player.currentSong)
            .flatMap { ArtworkPaletteCache.shared.cachedSeed(for: $0) }?
            .palette(dark: true).wash.color
    }

    var body: some View {
        switch sheet {
        case .songActions(let song, _):
            SongActionsSheet(song: song).id(song)
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .songInfo(let song):
            SongInfoSheet(song: song)
                .presentationDetents([.medium, .large])
        case .editPlaylist(let playlist, let listener):
            EditPlaylistSheet(playlist: playlist, listener: listener)
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        case .downloadManager:
            DownloadManagerSheet()
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet(tintWash: artworkWash)
        case .translationLanguage:
            TranslationLanguageSheet()
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .audioOutput:
            let washTint = artworkWash
            AudioOutputSheet(
                accountName: model.accounts.activeProfile?.name,
                makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                isPlaying: player.isPlaying,
                tintWash: washTint
            )
            .presentationBackground { PlayerSheetGlassBackdrop(tintWash: washTint) }
            .preferredColorScheme(.dark)
        case .partyInvite:
            NavigationStack { ListenTogetherScreen() }
        case .update(let update):
            UpdateSheet(update: update)
        }
    }
}
