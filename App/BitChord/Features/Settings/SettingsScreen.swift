import BitChordCore
import Combine
import InnerTube
import Lyrics
import PlaybackPolicy
import Replay
import Sources
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Ports ui/screens/SettingsSheet.kt (SettingsScreen) and the callbacks MainActivity.kt hands it:
// Account & integrations → account screen, Listen Together, Source → Sources, Equalizer, Replay,
// Lyrics sources and Translation language (sheets), Spotify Canvas setup and the app language.
//
// Android's page title ("Settings", displayLarge) and search field under it are the navigation
// bar's large title and its always-visible search field here — the native form of the same
// layout. Rows are grouped in an inset grouped list, which is what Android drew by hand.

/// Grouped settings Hub & sub-pages (ports `SettingsScreen(section = ...)` in
/// `SettingsSheet.kt`). Opened from the account avatar or the account selector's "Settings"
/// (`AppRoute.settings`).
struct SettingsScreen: View {
    /// Nil for the main Settings Hub; non-nil for a dedicated category sub-page.
    var category: SettingsCategory? = nil

    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    @State private var query = ""
    @State private var editingNetworkProxy = false
    @State private var networkSummary = ProxyTarget.summary(nil, network: true)
    @State private var playerFillsWindow = true
    @State private var metered: Bool?
    @State private var picking: QualityTarget?
    @State private var pickingDownloadQuality = false
    @State private var pickingSyncedPlaylists = false
    @State private var pickingAutomixPerformance = false
    @State private var pickingYouTubeAudioCodec = false
    @State private var pickingDirectSourceStream = false
    @State private var pickingLanguage = false
    @State private var openingSpotifyCanvas = false
    @State private var editingSignatureAPI = false
    @State private var customizingHome = false
    @State private var openingWidgets = false
    @State private var openingDriveBackup = false
    @State private var openingCachedSongs = false
    @State private var cachedSongCount: Int?
    @State private var linkingLocalFolder = false
    @State private var showingLinkedFolderActions = false
    @State private var mediaLibraryDenied = false
    // What the last export or import did, shown on the row that did it rather than as a toast: a
    // backup is the one action here whose outcome nobody can check by looking at the app
    // afterwards. Held per direction, or an import's result reports itself under "Export".
    @State private var exportStatus: String?
    @State private var importStatus: String?
    @State private var confirmImport = false
    @State private var confirmClearSongCache = false
    @State private var exportDocument: SettingsBackupDocument?
    @State private var exportMonths = 0
    @State private var showExporter = false
    @State private var showImporter = false

    var body: some View {
        let search = SettingsSearch(category == nil ? query : "")
        let isHub = category == nil && search.isBlank
        let groups: [SettingsGroupSpec] = if let category {
            SettingsCatalog.groups(for: category, visibility: visibility)
        } else if search.isBlank {
            SettingsCatalog.hubGroups(visibility: visibility)
        } else {
            SettingsCatalog.groups(visibility: visibility, search: search)
        }
        let appInfo = SettingsCatalog.appInfoGroup(visibility: visibility)

        ScrollViewReader { proxy in
            List {
                ForEach(groups) { group in
                    groupSection(group, topSpacing: category != nil ? 12 : 26)
                }

                if isHub {
                    SettingsGroup(header: nil, topSpacing: 26) {
                        ForEach(SettingsCategory.allCases) { item in
                            SettingsRow(symbol: item.symbol, title: item.title) {
                                router.open(.settingsCategory(item))
                            }
                            .accessibilityIdentifier("settings.category.\(item.rawValue)")
                        }
                    }

                    groupSection(appInfo, topSpacing: 26)
                }

                // Read after every group has had its turn at the query, which is what makes this
                // an accurate "nothing here" rather than a guess.
                if category == nil, !search.isBlank, groups.isEmpty {
                    Section {
                        Text(L10n.settingsSearchEmpty(query))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 24)
                            .listRowBackground(Color.clear)
                    }
                }

                // The version line is the page's colophon, not a setting: it goes when searching or
                // inside a sub-page.
                if isHub {
                    Section {
                        SettingsColophon()
                            .padding(.top, 8)
                            .padding(.bottom, 16)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .settingsGroupList()
            .collectionsListBottomInset()
            // What is left after a keystroke is a different list, and the offset the last one was
            // scrolled to means nothing in it.
            .onChange(of: query) { _, _ in
                if let first = groups.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
        .modifier(SettingsHubSearchableModifier(enabled: category == nil, query: $query))
        .onGeometryChange(for: Bool.self, of: { NowPlayingLayout.fillsWindow(width: $0.size.width) }) {
            playerFillsWindow = $0
        }
        .onAppear {
            #if DEBUG
            if category == nil, SettingsDebugLaunch.takeNetworkProxy() {
                editingNetworkProxy = true
            } else if category == nil, let presetQuery = SettingsDebugLaunch.takeSearchQuery() {
                query = presetQuery
            } else if category == nil, SettingsDebugLaunch.takeCachedSongs() {
                openingCachedSongs = true
            } else if category == nil, SettingsDebugLaunch.takeDriveBackup() {
                openingDriveBackup = true
            }
            #endif
        }
        .navigationTitle(category?.title ?? L10n.settings)
        // The advanced page's name is cut off at the large size.
        .navigationBarTitleDisplayMode(category == .advanced ? .inline : .large)
        .navigationDestination(isPresented: $openingSpotifyCanvas) { SpotifyCanvasSetupScreen() }
        .navigationDestination(isPresented: $openingWidgets) { WidgetsScreen() }
        .navigationDestination(isPresented: $openingDriveBackup) { DriveBackupScreen() }
        .navigationDestination(isPresented: $openingCachedSongs) { OfflineBackupScreen() }
        .task {
            for await status in app.network.statusUpdates() {
                metered = status.isMetered
            }
        }
        .sheet(isPresented: $editingNetworkProxy) {
            AddonProxyEditor(target: ProxyTarget(source: nil, destination: InnerTubeClient.musicOrigin, network: true)) {
                networkSummary = ProxyTarget.summary(nil, network: true)
                app.networkProxyChanged()
            }
        }
        .sheet(item: $picking) { target in qualitySheet(target) }
        .sheet(isPresented: $pickingDownloadQuality) { downloadQualitySheet }
        .sheet(isPresented: $pickingSyncedPlaylists) { SyncedPlaylistsSheet() }
        .sheet(isPresented: $customizingHome) { HomeLayoutSheet() }
        .sheet(isPresented: $editingSignatureAPI) { SignatureAPIEditor(address: settings.signatureAPIURL) }
        .sheet(isPresented: $pickingAutomixPerformance) { automixPerformanceSheet }
        .sheet(isPresented: $pickingYouTubeAudioCodec) { youtubeAudioCodecSheet }
        .sheet(isPresented: $pickingDirectSourceStream) { directSourceStreamSheet }
        .sheet(isPresented: $pickingLanguage) {
            AppLanguagePicker(selected: AppLanguage.current()) { language in
                app.setLanguage(language.code)
            }
        }
        // Asked before the picker opens rather than after a file is chosen: what is being
        // confirmed is that this device's own history is about to be replaced, whichever file.
        .alert(L10n.importBackupTitle, isPresented: $confirmImport) {
            Button(L10n.chooseFile) { showImporter = true }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.importBackupWarning)
        }
        .alert(L10n.clearSongCacheTitle, isPresented: $confirmClearSongCache) {
            Button(L10n.clear, role: .destructive) {
                Task {
                    await SettingsStorage.clearSongCache(app.audioCache)
                    cachedSongCount = 0
                    player.notice = QueueNotice(message: L10n.songCacheCleared, symbol: "trash")
                }
            }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.clearSongCacheWarning)
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json,
                      defaultFilename: ReplayBackup.suggestedName()) { result in
            switch result {
            case .success: exportStatus = SettingsBackup.exportStatus(.success(exportMonths))
            case .failure(let error):
                if !SettingsBackup.isPickerCancellation(error) {
                    exportStatus = SettingsBackup.exportStatus(.failure(error))
                }
            }
            exportDocument = nil
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: SettingsBackupDocument.readableContentTypes,
                      onCompletion: finishImport)
        .sheet(isPresented: $linkingLocalFolder) {
            LocalMusicPicker(mode: .linkFolder, downloads: DownloadsContext.shared(for: app))
        }
        .mediaLibraryPermissionAlert(isPresented: $mediaLibraryDenied)
        .confirmationDialog(
            DownloadsText.linkedFolderTitle(settings.localMusicFolderName),
            isPresented: $showingLinkedFolderActions,
            titleVisibility: .visible
        ) {
            Button(DownloadsText.syncLinkedFolder) {
                let context = DownloadsContext.shared(for: app)
                Task { await context.syncLocalMusic(force: true, notifyWhenEmpty: true) }
            }
            Button(DownloadsText.changeLinkedFolder) {
                linkingLocalFolder = true
            }
            Button(DownloadsText.unlinkFolder, role: .destructive) {
                DownloadsContext.shared(for: app).unlinkLocalFolder()
            }
            Button(L10n.cancel, role: .cancel) {}
        }
    }

    // MARK: - State

    private var visibility: SettingsVisibility {
        SettingsVisibility(automix: settings.smartFadeEnabled,
                           fullScreenCoverArt: UIDevice.current.userInterfaceIdiom != .pad || playerFillsWindow,
                           fullBleedArtwork: settings.fullBleedArtwork,
                           animatedCanvas: settings.animatedCanvas,
                           artistSignatures: settings.signatureAPIEnabled,
                           syncedLyrics: settings.syncedLyrics,
                           alternateIcons: UIApplication.shared.supportsAlternateIcons,
                           diagnosticLog: settings.keepDiagnosticLog,
                           crashReports: CrashReports.isAvailable,
                           offlineSyncEnabled: settings.keepLikedDownloaded || (settings.autoSyncPlaylists && !settings.syncedPlaylistIds.isEmpty))
    }

    private var backup: SettingsBackup {
        SettingsBackup(settings: settings, stats: app.replayStats, searchHistory: app.searchHistory)
    }

    private func finishImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            guard !SettingsBackup.isPickerCancellation(error) else { return }
            importStatus = SettingsBackup.importStatus(.failure(error))
        case .success(let url):
            importStatus = SettingsBackup.importStatus(Result { try backup.restore(from: Self.read(url)) })
        }
    }

    private static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    @ViewBuilder
    private func groupSection(_ group: SettingsGroupSpec, topSpacing: CGFloat) -> some View {
        SettingsGroup(header: group.header, topSpacing: topSpacing) {
            ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, spec in
                let nextIsSub = index + 1 < group.rows.count && group.rows[index + 1].isSubRow
                let bypassed = settings.pureAudio && Self.audioEffects.contains(spec.id)
                rowView(spec.id)
                    .disabled(bypassed)
                    .opacity(bypassed ? 0.55 : 1)
                    .id(spec.id)
                    .listRowSeparator(nextIsSub ? .hidden : .automatic, edges: .bottom)
                    .listRowSeparator(spec.isSubRow && index > 0 ? .hidden : .automatic, edges: .top)
            }
        }
        .id(group.id)
    }

    // MARK: - Rows

    private static let audioEffects: Set<SettingsRowID> = [
        .loudnessNormalization, .loudnessOffOnSpeaker, .crossfade, .automix,
        .automixSameAlbum, .automixArtTransition, .automixMiniArtTransition, .automixPerformance, .skipSilence, .spatialAudio, .equalizer
    ]

    private func hiddenSection(_ key: String, setting: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { setting.wrappedValue || !settings.homeLayout.isVisible(key) },
            set: { hidden in
                if hidden { setting.wrappedValue = true }
                else { settings.showHomeSection(key) }
            }
        )
    }

    @ViewBuilder
    private func rowView(_ id: SettingsRowID) -> some View {
        @Bindable var settings = settings
        switch id {
        case .account:
            let account = app.accounts.account
            SettingsRow(
                symbol: "person.fill",
                avatarURL: app.accounts.isSignedIn ? account?.thumbnailUrl : nil,
                title: L10n.accountIntegrations,
                subtitle: account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (app.accounts.isSignedIn ? L10n.signedIn : L10n.notSignedIn)
            ) {
                router.open(.account)
            }
        case .listenTogether:
            let party = app.listenTogether.state
            SettingsRow(symbol: "person.3.fill", title: L10n.listenTogether,
                        subtitle: party.code.map { L10n.listenTogetherInParty($0) } ?? L10n.listenTogetherSubtitle,
                        badge: party.inParty && party.members.count > 1 ? "\(party.members.count)" : nil) {
                router.open(.listenTogether)
            }

        case .source:
            SettingsRow(symbol: "puzzlepiece.extension.fill", title: L10n.source, subtitle: L10n.sourcesSubtitle) {
                router.open(.sources)
            }
        case .networkProxy:
            SettingsRow(symbol: "network", title: L10n.tr("network_proxy"), value: networkSummary) {
                editingNetworkProxy = true
            }
        case .onWifi:
            SettingsRow(symbol: "wifi", title: L10n.onWifi, value: settings.audioQualityWifi.settingsLabel,
                        badge: metered == false ? L10n.inUse : nil) { picking = .wifi }
        case .onMobileData:
            SettingsRow(symbol: "antenna.radiowaves.left.and.right", title: L10n.onMobileData,
                        value: settings.audioQualityCellular.settingsLabel,
                        badge: metered == true ? L10n.inUse : nil) { picking = .cellular }
        case .dolbyAtmos:
            // Greyed rather than hidden where the device can't decode E-AC-3: a missing row reads as
            // a feature the app doesn't have; a disabled one says the phone has no decoder. The
            // stored preference is left untouched either way.
            let supported = DeviceCodecs.shared.playsDolbyAtmos
            SettingsToggleRow(symbol: SettingsIcon.assetPrefix + "DolbyAtmosFramed", title: L10n.dolbyAtmos,
                              subtitle: supported ? L10n.dolbyAtmosSubtitle : L10n.dolbyAtmosUnavailable,
                              enabled: supported,
                              isOn: Binding(get: { settings.dolbyAtmos && supported }, set: { settings.dolbyAtmos = $0 }))
        case .youtubeAudioCodec:
            SettingsRow(symbol: "waveform", title: L10n.youtubeAudioCodec,
                        subtitle: youtubeAudioCodecSubtitle,
                        value: settings.youtubeAudioCodec.settingsLabel) { pickingYouTubeAudioCodec = true }
        case .directSourceStream:
            SettingsRow(symbol: "arrow.triangle.branch", title: L10n.directSourceStream,
                        subtitle: L10n.directSourceStreamSubtitle,
                        value: settings.directSourceStream.settingsLabel) { pickingDirectSourceStream = true }

        case .downloadQuality:
            SettingsRow(symbol: "arrow.down.circle", title: L10n.downloadQuality,
                        subtitle: L10n.downloadQualitySubtitle(settings.downloadQuality.perTrack),
                        value: settings.downloadQuality.settingsLabel) { pickingDownloadQuality = true }
        case .downloadWifiOnly:
            SettingsSubToggleRow(title: L10n.downloadWifiOnly,
                                 badge: settings.wifiOnlyDownloads && metered == true ? L10n.blocking : nil,
                                 isOn: $settings.wifiOnlyDownloads)
        case .exportCompatibleDownloads:
            SettingsToggleRow(symbol: "square.and.arrow.up", title: L10n.exportCompatibleDownloads,
                              subtitle: L10n.exportCompatibleDownloadsSubtitle, titleLineLimit: 2,
                              isOn: $settings.exportCompatibleDownloads)
        case .downloadCanvas:
            SettingsToggleRow(symbol: "play.square.stack", title: L10n.downloadCanvas,
                              subtitle: settings.animatedCanvas ? L10n.downloadCanvasSubtitle : "\(L10n.animatedCoverArt) · \(L10n.off)",
                              isOn: $settings.downloadCanvas)
                .disabled(!settings.animatedCanvas)
        case .keepLikedDownloaded:
            SettingsToggleRow(symbol: "heart.fill",
                              title: L10n.keepLikedDownloaded,
                              subtitle: app.accounts.isSignedIn ? L10n.keepLikedDownloadedSubtitle : L10n.keepLikedDownloadedSignedOut,
                              enabled: app.accounts.isSignedIn,
                              isOn: $settings.keepLikedDownloaded)
        case .autoSyncPlaylists:
            SettingsToggleRow(symbol: "arrow.triangle.2.circlepath",
                              title: L10n.autoSyncPlaylists,
                              subtitle: L10n.playlistSyncBackground,
                              enabled: app.accounts.isSignedIn,
                              isOn: $settings.autoSyncPlaylists)
        case .syncedPlaylists:
            SettingsRow(title: L10n.syncedPlaylists,
                        subtitle: settings.syncedPlaylistIds.isEmpty ? L10n.syncedPlaylistsSubtitle : nil,
                        value: settings.syncedPlaylistIds.isEmpty ? L10n.syncedPlaylistsNone : "\(settings.syncedPlaylistIds.count)",
                        enabled: app.accounts.isSignedIn) {
                pickingSyncedPlaylists = true
            }
            .padding(.leading, SettingsMetrics.textInset)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))
        case .syncNow:
            SettingsRow(title: L10n.syncDownloadsNow,
                        subtitle: app.offlineSync.isSyncing ? L10n.syncDownloadsChecking : L10n.syncDownloadsSubtitle,
                        value: app.offlineSync.isSyncing ? L10n.checking : nil,
                        enabled: app.accounts.isSignedIn && !app.offlineSync.isSyncing) {
                Task { await app.offlineSync.syncNow() }
            }
            .padding(.leading, SettingsMetrics.textInset)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))

        case .pureAudio:
            VStack(alignment: .leading, spacing: 12) {
                SettingsToggleRow(symbol: "waveform", title: L10n.pureAudioMode,
                                  subtitle: L10n.pureAudioModeSubtitle,
                                  isOn: $settings.pureAudio)
                if settings.pureAudio {
                    PureAudioReadout()
                        .padding(.leading, SettingsMetrics.textInset)
                }
            }
        case .preferMusicOnly:
            SettingsToggleRow(symbol: "play.rectangle", title: L10n.preferMusicOnly,
                              subtitle: L10n.preferMusicOnlySubtitle, isOn: $settings.preferMusicOnly)
        case .loudnessNormalization:
            SettingsToggleRow(symbol: "speaker.wave.2.fill", title: L10n.loudnessNormalization,
                              subtitle: L10n.loudnessNormalizationSubtitle, isOn: $settings.loudnessNormalization)
        case .loudnessOffOnSpeaker:
            SettingsSubToggleRow(title: L10n.loudnessOffOnSpeaker, isOn: $settings.loudnessOffOnSpeaker)
                .disabled(!settings.loudnessNormalization)
        case .crossfade:
            SettingsSliderRow(symbol: "water.waves", title: L10n.crossfade, subtitle: L10n.crossfadeSubtitle,
                              value: settings.crossfadeSeconds == 0 ? L10n.off : L10n.secondsShort(settings.crossfadeSeconds),
                              sliderValue: Binding(get: { Double(settings.crossfadeSeconds) },
                                                   set: { settings.crossfadeSeconds = Int($0.rounded()) }),
                              range: Double(AppSettings.crossfadeRange.lowerBound)...Double(AppSettings.crossfadeRange.upperBound),
                              step: 1)
        case .automix:
            SettingsToggleRow(symbol: "sparkles", title: L10n.automix,
                              subtitle: settings.smartFadeEnabled ? L10n.automixEnabledSubtitle : L10n.automixDisabledSubtitle,
                              isOn: $settings.smartFadeEnabled)
        case .automixSameAlbum:
            SettingsSubToggleRow(title: L10n.automixSameAlbum, subtitle: L10n.automixSameAlbumSubtitle,
                                 isOn: $settings.automixSameAlbum)
        case .automixArtTransition:
            SettingsSubToggleRow(title: L10n.automixArtTransition, subtitle: L10n.automixArtTransitionSubtitle,
                                 isOn: $settings.automixArtTransition)
        case .automixMiniArtTransition:
            SettingsSubToggleRow(title: L10n.automixMiniArtTransition, subtitle: L10n.automixMiniArtTransitionSubtitle,
                                 isOn: $settings.automixMiniArtTransition)
        case .automixPerformance:
            SettingsRow(symbol: "slider.horizontal.3", title: L10n.automixPerformance,
                        subtitle: L10n.automixPerformanceSubtitle,
                        value: settings.automixPerformanceMode.settingsLabel) { pickingAutomixPerformance = true }
        case .karaoke:
            KaraokeSetting()
        case .skipSilence:
            // Android explains that silence skipping does nothing on its float output branch; on
            // iOS the detector runs in the app's own tap, so the plain subtitle is always true.
            SettingsToggleRow(symbol: "speaker.slash.fill", title: L10n.skipSilence,
                              subtitle: L10n.skipSilenceSubtitle, isOn: $settings.skipSilence)
        case .hapticFeedback:
            SettingsToggleRow(symbol: "iphone.radiowaves.left.and.right", title: L10n.hapticFeedback,
                              subtitle: L10n.hapticFeedbackSubtitle, titleLineLimit: 2, isOn: $settings.hapticFeedbackEnabled)
        case .sleepTimerFadeOut:
            SettingsToggleRow(symbol: AppSymbol.sleepTimer, title: L10n.sleepTimerFadeOut,
                              subtitle: L10n.sleepTimerFadeOutSubtitle, isOn: $settings.sleepTimerFadeOut)
        case .bluetoothAutoPlay:
            SettingsToggleRow(symbol: SettingsIcon.bluetoothBroadcast, title: L10n.bluetoothAutoPlay,
                              subtitle: L10n.bluetoothAutoPlaySubtitle, titleLineLimit: 2, isOn: $settings.bluetoothAutoPlay)
        case .spatialAudio:
            // Held off for the length of an Atmos track (the object mix is spatialized already);
            // said on the row because the switch stays where the listener left it.
            SettingsToggleRow(symbol: "dot.radiowaves.left.and.right", title: L10n.spatialAudio,
                              subtitle: player.signalPath == .spatialPassthrough ? L10n.spatialAudioAtmosSubtitle : L10n.spatialAudioSubtitle,
                              isOn: $settings.spatialAudio)
        case .equalizer:
            SettingsRow(symbol: "slider.vertical.3", title: L10n.equalizer, subtitle: L10n.equalizerSubtitle) {
                router.open(.equalizer)
            }

        case .theme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.lefthalf.filled")
                    Text(L10n.theme)
                        .font(.body)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                PillSegmentedControl(
                    options: ThemeMode.allCases.map { mode in
                        PillSegmentedOption(
                            value: mode,
                            title: mode.settingsLabel,
                            accessibilityIdentifier: "settings.theme.\(mode.rawValue)"
                        )
                    },
                    selection: settings.themeMode
                ) { mode in
                    settings.themeMode = mode
                }
                .padding(.leading, SettingsMetrics.textInset)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        case .playerTheme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.hexagongrid.fill")
                    SettingsRowText(title: L10n.playerTheme, subtitle: settings.playerTheme.settingsDetail)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                PillSegmentedControl(
                    options: PlayerTheme.allCases.map { theme in
                        PillSegmentedOption(value: theme, title: theme.settingsLabel,
                                            accessibilityIdentifier: "settings.playerTheme.\(theme.rawValue)")
                    },
                    selection: settings.playerTheme
                ) { settings.playerTheme = $0 }
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        case .showListenTogetherButton:
            SettingsToggleRow(symbol: "person.2", title: L10n.showListenTogetherButton,
                              subtitle: L10n.showListenTogetherButtonSubtitle, titleLineLimit: 2, isOn: $settings.showListenTogetherButton)
        case .reduceAnimation:
            SettingsToggleRow(symbol: "circle.dashed", title: L10n.reduceAnimation,
                              subtitle: L10n.reduceAnimationSubtitle, isOn: $settings.reduceAnimation)
        case .reduceDynamicBlur:
            SettingsToggleRow(symbol: "drop.halffull", title: L10n.reduceDynamicBlur,
                              subtitle: L10n.reduceDynamicBlurSubtitle, isOn: $settings.reduceDynamicBlur)
        case .fullScreenCoverArt:
            SettingsToggleRow(symbol: "arrow.up.left.and.arrow.down.right", title: L10n.fullScreenCoverArt,
                              subtitle: L10n.fullScreenCoverArtSubtitle, isOn: $settings.fullBleedArtwork)
        case .portraitCoverArt:
            SettingsToggleRow(symbol: "rectangle.portrait", title: L10n.portraitCoverArt,
                              titleLineLimit: 2, isOn: $settings.portraitCoverArt)
        case .fullScreenDetailCover:
            SettingsToggleRow(symbol: "arrow.up.left.and.arrow.down.right", title: L10n.fullScreenDetailCover,
                              subtitle: L10n.fullScreenDetailCoverSubtitle, titleLineLimit: 2, isOn: $settings.fullBleedDetailArtwork)
        case .showTotalDuration:
            SettingsToggleRow(symbol: "clock", title: L10n.showTotalDuration,
                              subtitle: L10n.showTotalDurationSubtitle, isOn: $settings.showTotalDuration)
        case .customizeHome:
            SettingsRow(symbol: "rectangle.3.group", title: L10n.customizeHome, subtitle: L10n.customizeHomeSubtitle) {
                customizingHome = true
            }
        case .homeSpeedDial:
            SettingsToggleRow(symbol: "square.grid.3x3.fill", title: L10n.speedDial,
                              subtitle: L10n.speedDialSubtitle, titleLineLimit: 2, isOn: $settings.homeSpeedDial)
        case .hideHomeChips:
            SettingsToggleRow(symbol: "line.3.horizontal.decrease", title: L10n.hideHomeChips,
                              titleLineLimit: 2, isOn: $settings.hideHomeChips)
        case .hideRecents:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.hideRecents, titleLineLimit: 2,
                              isOn: hiddenSection(HomeLayout.recents, setting: $settings.hideRecents))
        case .hideHomeVideos:
            SettingsToggleRow(symbol: "video.slash", title: L10n.hideHomeVideos,
                              subtitle: L10n.hideHomeVideosSubtitle, titleLineLimit: 2, isOn: $settings.hideHomeVideos)
        case .hideHomeMoods:
            SettingsToggleRow(symbol: "face.smiling", title: L10n.hideHomeMoods, titleLineLimit: 2,
                              isOn: hiddenSection(HomeLayout.moods, setting: $settings.hideHomeMoods))
        case .squareVideoThumbnails:
            SettingsToggleRow(symbol: "square", title: L10n.squareVideoThumbnails,
                              subtitle: L10n.squareVideoThumbnailsSubtitle, titleLineLimit: 2, isOn: $settings.squareVideoThumbnails)
        case .hideTopPicks:
            SettingsToggleRow(symbol: "sparkles.rectangle.stack", title: BrowseStrings.hideTopPicks,
                              subtitle: BrowseStrings.hideTopPicksSubtitle,
                              isOn: hiddenSection(HomeLayout.topPicks, setting: $settings.hideTopPicks))
        case .animatedCoverArt:
            SettingsToggleRow(symbol: "play.square.stack", title: L10n.animatedCoverArt,
                              subtitle: L10n.animatedCoverArtSubtitle, isOn: $settings.animatedCanvas)
        case .animatedCoverCellular:
            SettingsSubToggleRow(title: L10n.animatedCoverCellular, isOn: $settings.canvasOverCellular)
        case .disableArtistVideo:
            SettingsToggleRow(symbol: "video.slash", title: L10n.disableArtistVideo,
                              subtitle: L10n.disableArtistVideoSubtitle, titleLineLimit: 2, isOn: $settings.disableArtistVideo)
        case .artistSignatures:
            SettingsToggleRow(symbol: "signature", title: L10n.tr("artist_signatures"),
                              subtitle: L10n.tr("artist_signatures_subtitle"), isOn: $settings.signatureAPIEnabled)
        case .signatureAPIURL:
            SettingsRow(title: L10n.tr("artist_signatures_url"),
                        subtitle: settings.signatureAPIURL.isEmpty ? L10n.tr("artist_signatures_unconfigured") : settings.signatureAPIURL) {
                editingSignatureAPI = true
            }
            .padding(.leading, SettingsMetrics.textInset)
        case .spotifyCanvas:
            Button { openingSpotifyCanvas = true } label: {
                HStack {
                    Text(L10n.integrateSpotifyCanvas).foregroundStyle(.primary).lineLimit(1)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer()
                    SettingsChevron()
                }
                .padding(.leading, SettingsMetrics.textInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsRowButtonStyle())
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
        case .lyricsCanvasBlur:
            SettingsSliderRow(
                symbol: "sparkles.tv",
                title: L10n.lyricsCanvasBlur,
                subtitle: L10n.lyricsCanvasBlurSubtitle,
                value: settings.lyricsCanvasBlurRadius == 0 ? L10n.off : "\(settings.lyricsCanvasBlurRadius) pt",
                sliderValue: Binding(
                    get: { Double(settings.lyricsCanvasBlurRadius) },
                    set: { settings.lyricsCanvasBlurRadius = Int($0.rounded()) }
                ),
                range: Double(AppSettings.lyricsCanvasBlurRange.lowerBound)...Double(AppSettings.lyricsCanvasBlurRange.upperBound),
                step: 4
            )
        case .syncedLyrics:
            SettingsToggleRow(symbol: "text.alignleft", title: L10n.syncedLyrics,
                              subtitle: L10n.syncedLyricsSubtitle, isOn: $settings.syncedLyrics)
        case .hideLyricsPreview:
            SettingsSubToggleRow(title: L10n.hideLyricsPreview, subtitle: L10n.hideLyricsPreviewSubtitle,
                                 isOn: $settings.hideLyricsPreview)
        case .lyricsBlur:
            SettingsToggleRow(symbol: "aqi.medium", title: L10n.blurUnfocusedLyrics,
                              subtitle: L10n.blurUnfocusedLyricsSubtitle, isOn: $settings.lyricsBlur)
        case .lyricsSources:
            let names = LyricsSource.offered.filter { settings.lyricsSources.contains($0) }.map(\.label)
            SettingsRow(symbol: "globe", title: L10n.lyricsSources,
                        subtitle: names.isEmpty ? L10n.noLyricsSourcesEnabled : names.joined(separator: ", ")) {
                router.present(.lyricsSources)
            }
        case .translationLanguage:
            SettingsRow(symbol: "character.bubble", title: L10n.translationLanguage,
                        subtitle: settings.translationLanguage.isEmpty
                            ? L10n.translationLanguageSubtitle
                            : TranslationLanguage.displayName(for: settings.translationLanguage, in: LanguageBundle.locale)) {
                router.present(.translationLanguage)
            }

        case .cachedSongs:
            let subtitle: String = if let count = cachedSongCount {
                count == 0 ? DownloadsText.offlineBackupSubtitle : "\(L10n.songCountPlural(count)) · \(DownloadsText.offlineBackupSubtitle)"
            } else {
                DownloadsText.offlineBackupSubtitle
            }
            SettingsRow(symbol: "internaldrive.fill", title: DownloadsText.offlineBackup,
                        subtitle: subtitle) {
                openingCachedSongs = true
            }
            .task {
                for await _ in app.offlineBackup.changes.values {
                    let count = await app.offlineBackup.cachedSongs().count
                    guard !Task.isCancelled else { return }
                    cachedSongCount = count
                }
            }
        case .showCacheFolder:
            SettingsToggleRow(symbol: "folder.fill", title: DownloadsText.showCacheFolder,
                              subtitle: DownloadsText.showCacheFolderSubtitle,
                              isOn: $settings.showCacheFolder)
        case .localMusicFolder:
            let folderSubtitle = settings.isLocalMusicFolderLinked
                ? "\(DownloadsText.linkedFolderTitle(settings.localMusicFolderName)) · \(DownloadsText.localFolderSubtitle)"
                : DownloadsText.localFolderSubtitle
            SettingsRow(symbol: "folder.badge.plus", title: L10n.localMusicFolder, subtitle: folderSubtitle) {
                if settings.isLocalMusicFolderLinked {
                    showingLinkedFolderActions = true
                } else {
                    linkingLocalFolder = true
                }
            }
        case .filterNonMusicAudio:
            SettingsToggleRow(symbol: "line.3.horizontal.decrease.circle", title: L10n.filterNonMusicAudio,
                              subtitle: L10n.filterNonMusicAudioSubtitle, isOn: $settings.filterNonMusicAudio)
                .onChange(of: settings.filterNonMusicAudio) { _, enabled in
                    guard !enabled, settings.isLocalMusicFolderLinked else { return }
                    let context = DownloadsContext.shared(for: app)
                    Task { await context.syncLocalMusic(force: true, notifyWhenEmpty: true, filterDisabled: true) }
                }
        case .appleMusicLibrary:
            SettingsToggleRow(
                symbol: "music.note.house",
                title: DownloadsText.appleMusicLibrary,
                subtitle: DownloadsText.appleMusicLibrarySubtitle,
                isOn: Binding(
                    get: { settings.localMusicMediaLibraryEnabled },
                    set: { enabled in
                        let context = DownloadsContext.shared(for: app)
                        Task {
                            let status = await context.setMediaLibrarySync(enabled: enabled)
                            if enabled, status == .denied {
                                mediaLibraryDenied = true
                            }
                        }
                    }
                )
            )
        case .songCacheLimit:
            // Read straight off the setting (as Android's slider is), so a restored backup or any
            // other writer moves the slider too.
            let mb = SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)
            SettingsSliderRow(symbol: "internaldrive", title: L10n.songCacheLimit,
                              subtitle: SongCacheLimit.subtitle(megabytes: mb),
                              value: SongCacheLimit.label(megabytes: mb),
                              sliderValue: Binding(get: { Double(SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)) },
                                                   set: { settings.audioCacheLimitBytes = SongCacheLimit.bytes(ofMegabytes: Int($0.rounded())) }),
                              range: Double(SongCacheLimit.minMB)...Double(SongCacheLimit.unlimitedStopMB),
                              step: Double(SongCacheLimit.stepMB))
        case .clearSongCache:
            SettingsRow(symbol: "trash", title: L10n.clearSongCache, subtitle: L10n.clearSongCacheSubtitle) {
                confirmClearSongCache = true
            }
        case .clearImageCache:
            SettingsRow(symbol: "trash", title: L10n.clearImageCache, subtitle: L10n.clearImageCacheSubtitle) {
                Task {
                    await SettingsStorage.clearImageCache(ArtworkImageCache.shared)
                    player.notice = QueueNotice(message: L10n.imageCacheCleared, symbol: "trash")
                }
            }

        case .googleDriveBackup:
            SettingsRow(symbol: "icloud.and.arrow.up", title: L10n.driveBackupTitle,
                        subtitle: DriveBackupManager.shared.accountEmail ?? L10n.driveBackupSubtitle) {
                openingDriveBackup = true
            }
        case .replay:
            SettingsRow(symbol: "chart.bar.fill", title: L10n.replay, subtitle: L10n.replaySubtitle) {
                router.open(.replay)
            }
        case .workOutGenres:
            SettingsToggleRow(symbol: "tag.fill", title: L10n.workOutGenres,
                              subtitle: settings.replayGenres ? L10n.replayGenresEnabledSubtitle : L10n.replayGenresDisabledSubtitle,
                              isOn: $settings.replayGenres)
        case .exportData:
            SettingsRow(symbol: "square.and.arrow.up", title: L10n.exportData,
                        subtitle: exportStatus ?? L10n.exportDataSubtitle) { startExport() }
        case .importData:
            SettingsRow(symbol: "square.and.arrow.down", title: L10n.importData,
                        subtitle: importStatus ?? L10n.importDataSubtitle) { confirmImport = true }

        case .playNextOnSwipe:
            SettingsToggleRow(symbol: "text.line.first.and.arrowtriangle.forward", title: L10n.playNextOnSwipe,
                              subtitle: settings.swipeToPlayNext ? L10n.swipePlaysNext : L10n.swipeAddsToQueue,
                              isOn: $settings.swipeToPlayNext)
        case .dontRepeatSongs:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.dontRepeatSongs,
                              subtitle: L10n.dontRepeatSongsSubtitle, isOn: $settings.dontRepeatSuggestions)
        case .hideVolumeBar:
            SettingsToggleRow(symbol: "speaker.slash", title: L10n.hideVolumeBar,
                              subtitle: L10n.hideVolumeBarSubtitle, isOn: $settings.hideVolumeBar)
        case .hidePlayerHandle:
            SettingsToggleRow(symbol: "minus", title: L10n.hidePlayerHandle,
                              subtitle: L10n.hidePlayerHandleSubtitle, isOn: $settings.hidePlayerHandle)
        case .keepScreenOn:
            SettingsToggleRow(symbol: "sun.max", title: L10n.keepScreenOn,
                              subtitle: L10n.keepScreenOnSubtitle, isOn: $settings.keepScreenOn)
        case .hideStatusBarInPlayer:
            SettingsToggleRow(symbol: "rectangle.topthird.inset.filled", title: L10n.hideStatusBarInPlayer,
                              subtitle: L10n.hideStatusBarInPlayerSubtitle, isOn: $settings.hideStatusBarInPlayer)
        case .showQueueHistory:
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: L10n.showQueueHistory,
                              subtitle: L10n.showQueueHistorySubtitle, isOn: $settings.showQueueHistory)
        case .hideSongStatus:
            SettingsToggleRow(symbol: "eye.slash", title: L10n.hideSongStatus,
                              subtitle: L10n.hideSongStatusSubtitle, isOn: $settings.hideSongStatus)

        case .appLanguage:
            SettingsRow(symbol: "globe", title: L10n.appLanguage, subtitle: AppLanguage.current().name()) {
                pickingLanguage = true
            }

        case .smartVersionAlignment:
            SettingsToggleRow(symbol: "waveform", title: L10n.smartVersionAlignment,
                              subtitle: L10n.smartVersionAlignmentSubtitle, isOn: $settings.smartVersionAlignment)
        case .showBestPart:
            SettingsToggleRow(symbol: AppSymbol.musicNote, title: L10n.showBestPart,
                              subtitle: L10n.showBestPartSubtitle, isOn: $settings.showBestPart)
        case .showNerdStats:
            SettingsToggleRow(symbol: "chart.bar.xaxis", title: L10n.showNerdStats,
                              subtitle: L10n.showNerdStatsSubtitle, isOn: $settings.showNerdStats)
        case .sendCrashReports:
            SettingsToggleRow(symbol: "ladybug", title: L10n.sendCrashReports,
                              subtitle: L10n.sendCrashReportsSubtitle, isOn: $settings.sendCrashReports)
        case .keepDiagnosticLog:
            SettingsToggleRow(symbol: "doc.text", title: L10n.keepDiagnosticLog,
                              subtitle: L10n.keepDiagnosticLogSubtitle, isOn: $settings.keepDiagnosticLog)
        case .shareDiagnosticLog:
            // Both files once the log has rotated. Turning the log on writes its first line at
            // once, so the current file is there to share even when this row was drawn before it.
            let files = DiagnosticLog.shared.existingFileURLs
            ShareLink(items: files.isEmpty ? [DiagnosticLog.shared.fileURL] : files) {
                SettingsRow(symbol: "square.and.arrow.up", title: L10n.shareDiagnosticLog,
                            subtitle: L10n.shareDiagnosticLogSubtitle)
            }
            .buttonStyle(SettingsRowButtonStyle())
        case .appIcon:
            AppIconPickerRow()
        case .widgets:
            SettingsRow(symbol: "rectangle.3.group.fill", title: L10n.widgets,
                        subtitle: L10n.widgetsSubtitle) {
                openingWidgets = true
            }
        }
    }

    private func startExport() {
        do {
            let (data, months) = try backup.export()
            exportDocument = SettingsBackupDocument(data: data)
            exportMonths = months
            showExporter = true
        } catch {
            exportStatus = SettingsBackup.exportStatus(.failure(error))
        }
    }

    // MARK: - Sheets

    private func qualitySheet(_ target: QualityTarget) -> some View {
        let selected = target == .wifi ? settings.audioQualityWifi : settings.audioQualityCellular
        // Best first — the option most people want shouldn't be last.
        return SettingsChoiceSheet(
            symbol: target.symbol,
            title: L10n.audioQuality,
            subtitle: L10n.audioQualityConnection(target.title.lowercased(with: LanguageBundle.locale)),
            options: AudioQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: L10n.qualityHourly($0.detail, $0.hourly))
            },
            selected: selected
        ) { quality in
            // Writes the one ceiling being edited and nothing else: which sources a rung consults
            // is read per stream off the connection in force (AudioQuality.permits).
            switch target {
            case .wifi: settings.audioQualityWifi = quality
            case .cellular: settings.audioQualityCellular = quality
            }
        }
    }

    private var downloadQualitySheet: some View {
        // Priced per track rather than per hour: a download is paid for once.
        SettingsChoiceSheet(
            symbol: "arrow.down.circle",
            title: L10n.downloadQuality,
            subtitle: L10n.downloadQualityDialogSubtitle,
            options: DownloadQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: L10n.qualityPerTrack($0.detail, $0.perTrack))
            },
            selected: settings.downloadQuality
        ) { settings.downloadQuality = $0 }
    }

    private var youtubeAudioCodecSubtitle: String {
        settings.exportCompatibleDownloads ? L10n.youtubeAudioCodecStreamingOnly : L10n.youtubeAudioCodecSubtitle
    }

    private var youtubeAudioCodecSheet: some View {
        SettingsChoiceSheet(
            symbol: "waveform",
            title: L10n.youtubeAudioCodec,
            subtitle: youtubeAudioCodecSubtitle,
            options: YouTubeAudioCodec.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.youtubeAudioCodec
        ) { settings.youtubeAudioCodec = $0 }
    }

    private var directSourceStreamSheet: some View {
        SettingsChoiceSheet(
            symbol: "arrow.triangle.branch",
            title: L10n.directSourceStream,
            subtitle: L10n.directSourceStreamSubtitle,
            options: DirectSourceStream.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.directSourceStream
        ) { settings.directSourceStream = $0 }
    }

    private var automixPerformanceSheet: some View {
        SettingsChoiceSheet(
            symbol: "slider.horizontal.3",
            title: L10n.automixPerformance,
            subtitle: L10n.automixPerformanceWarning,
            options: AutomixPerformanceMode.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.automixPerformanceMode
        ) { settings.automixPerformanceMode = $0 }
    }
}

/// Which ceiling the open quality sheet is editing.
enum QualityTarget: String, Identifiable {
    case wifi, cellular
    var id: String { rawValue }

    var symbol: String { self == .wifi ? "wifi" : "antenna.radiowaves.left.and.right" }
    var title: String { self == .wifi ? L10n.wifi : L10n.mobileData }
}

// MARK: - Localized labels

extension AudioQuality {
    var settingsLabel: String {
        switch self {
        case .low: return L10n.low
        case .medium: return L10n.medium
        case .high: return L10n.high
        case .lossless: return L10n.lossless
        }
    }
}

extension DownloadQuality {
    var settingsLabel: String {
        switch self {
        case .standard: return L10n.standard
        case .high: return L10n.high
        case .lossless: return L10n.lossless
        }
    }
}

extension ThemeMode {
    var settingsLabel: String {
        switch self {
        case .system: return L10n.system
        case .light: return L10n.light
        case .dark: return L10n.dark
        }
    }
}

extension DirectSourceStream {
    var settingsLabel: String {
        switch self {
        case .off: return L10n.off
        case .queueOnly: return L10n.directSourceStreamQueueOnly
        case .always: return L10n.directSourceStreamAlways
        }
    }

    var settingsDetail: String {
        switch self {
        case .off: return L10n.directSourceStreamOffSubtitle
        case .queueOnly: return L10n.directSourceStreamQueueOnlySubtitle
        case .always: return L10n.directSourceStreamAlwaysSubtitle
        }
    }
}

extension YouTubeAudioCodec {
    var settingsLabel: String {
        switch self {
        case .auto: return L10n.youtubeAudioCodecAuto
        case .opus: return L10n.youtubeAudioCodecOpus
        case .aac: return L10n.youtubeAudioCodecAac
        }
    }

    var settingsDetail: String {
        switch self {
        case .auto: return L10n.youtubeAudioCodecAutoSubtitle
        case .opus: return L10n.youtubeAudioCodecOpusSubtitle
        case .aac: return L10n.youtubeAudioCodecAacSubtitle
        }
    }
}

extension AutomixPerformanceMode {
    var settingsLabel: String {
        switch self {
        case .efficient: return L10n.automixModeEfficient
        case .balanced: return L10n.automixModeBalanced
        case .performance: return L10n.automixModePerformance
        }
    }

    var settingsDetail: String {
        switch self {
        case .efficient: return L10n.automixModeEfficientSubtitle
        case .balanced: return L10n.automixModeBalancedSubtitle
        case .performance: return L10n.automixModePerformanceSubtitle
        }
    }
}

// MARK: - Searchable Hub Modifier

private struct SettingsHubSearchableModifier: ViewModifier {
    let enabled: Bool
    @Binding var query: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.settingsSearchHint)
                .background { SearchFieldRedraw() }
        } else {
            content
        }
    }
}

#if DEBUG
enum SettingsDebugLaunch {
    @MainActor private static var consumedOpen = false
    @MainActor private static var consumedQuery = false
    @MainActor private static var consumedNetworkProxy = false
    @MainActor private static var consumedCachedSongs = false
    @MainActor private static var consumedDriveBackup = false

    static var rawTarget: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-settingsOpen"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    @MainActor static func take() -> String? {
        guard !consumedOpen, let rawTarget else { return nil }
        consumedOpen = true
        return rawTarget
    }

    @MainActor static func takeSearchQuery() -> String? {
        guard !consumedQuery, let rawTarget, rawTarget.hasPrefix("search:") else { return nil }
        consumedQuery = true
        return String(rawTarget.dropFirst("search:".count)).replacingOccurrences(of: "+", with: " ")
    }

    @MainActor static func takeNetworkProxy() -> Bool {
        guard !consumedNetworkProxy, rawTarget == "networkProxy" else { return false }
        consumedNetworkProxy = true
        return true
    }

    @MainActor static func takeCachedSongs() -> Bool {
        guard !consumedCachedSongs, rawTarget == "cachedSongs" else { return false }
        consumedCachedSongs = true
        return true
    }

    @MainActor static func takeDriveBackup() -> Bool {
        guard !consumedDriveBackup, rawTarget == "driveBackup" || rawTarget == "driveDevices" else { return false }
        consumedDriveBackup = true
        return true
    }
}
#endif

// MARK: - Colophon

/// "bitchord 1.0  GitHub  Developer  Discord  Website" and the backend credit, centred under the
/// last group (not localized on Android either: names and links).
private struct SettingsColophon: View {
    var body: some View {
        Text(Self.text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .tint(Color.accentColor)
    }

    private static var text: AttributedString {
        let links: [(String, String)] = [
            ("GitHub", "https://github.com/kushagrasinghx/BitChord"),
            ("Developer", "https://github.com/kushagrasinghx"),
            ("Discord", "https://discord.gg/pDdKfrdHY6"),
            ("Website", "https://bitchord.kushagrasingh.in/"),
        ]
        var result = AttributedString("bitchord \(SettingsBackup.appVersion)")
        for (label, url) in links {
            result += AttributedString("  ")
            var link = AttributedString(label)
            link.link = URL(string: url)
            link.underlineStyle = .single
            result += link
        }
        result += AttributedString("\n~YouTube Music & Listen Together Backend")
        return result
    }
}

/// Only report an active session. A paused route can retain the last track's rate.
private struct PureAudioReadout: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let route = AudioOutputStatus.shared.current
        let source = PlayerQuality.snapshot(player: player)?.sampleRateHz
        let hardware = route.hardwareSampleRateHz
        VStack(alignment: .leading, spacing: 6) {
            Label(route.routeKind == .usb ? L10n.pureAudioUsbDevice(route.deviceName) : route.deviceName,
                  systemImage: PlayerOutputLabel.symbol(for: route.routeKind, idiom: UIDevice.current.userInterfaceIdiom))
                .font(.subheadline.weight(.medium))
            if player.isPlaying {
                LabeledContent(L10n.pipelineSource, value: rate(source))
                LabeledContent(L10n.pureAudioOutput, value: rate(hardware))
                if let source, let hardware, source > 0, hardware > 0 {
                    Text(source == hardware ? L10n.pureAudioRatesMatch : L10n.pureAudioRateConversion)
                }
                if player.signalPath?.isProcessed == false {
                    Text(L10n.pureAudioProcessingBypassed)
                }
            } else {
                Text(L10n.pureAudioNoTrack)
            }
        }
        .font(.footnote)
        .monospacedDigit()
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }

    private func rate(_ hz: Int?) -> String {
        guard let hz, hz > 0 else { return "—" }
        return "\((Double(hz) / 1000).formatted(.number.precision(.fractionLength(0...3)))) kHz"
    }
}
