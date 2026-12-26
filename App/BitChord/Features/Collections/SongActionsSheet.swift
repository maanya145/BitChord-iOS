import AudioCache
import BitChordCore
import Downloads
import InnerTube
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UniformTypeIdentifiers

private let songMenuQualityLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQuality")

/// Full-screen smoked frosted overlay for list/card song actions (`HeldContextMenu` on row/card
/// long-press, or `IosMenuPopover` hung directly off a tapped `•••` button) with zero background zoom.
struct FrostedSongMenuOverlay: View {
    let song: Song
    var sourceFrame: CGRect? = nil
    var showsPreviewCard: Bool = true
    var isExpanded: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var measuredCardSize: CGSize = .zero
    @State private var measuredMenuSize: CGSize = .zero

    var body: some View {
        let dark = settings.themeMode.colorScheme.map { $0 == .dark } ?? (systemColorScheme == .dark)
        let reduceBlur = settings.reduceDynamicBlur || reduceTransparency
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        let hasCard = showsPreviewCard || sourceFrame == nil

        GeometryReader { proxy in
            let isRegularWidth = proxy.size.width >= 680
            let overlayGlobal = proxy.frame(in: .global)
            let localAnchor = sourceFrame.flatMap { rect -> CGRect? in
                guard !rect.isEmpty else { return nil }
                return CGRect(
                    x: rect.minX - overlayGlobal.minX,
                    y: rect.minY - overlayGlobal.minY,
                    width: rect.width,
                    height: rect.height
                )
            }
            let layout = FrostedMenuPlacement.compute(
                containerSize: proxy.size,
                safeInsets: proxy.safeAreaInsets,
                anchor: localAnchor,
                hasCard: hasCard,
                isStation: false,
                measuredCard: measuredCardSize,
                measuredMenu: measuredMenuSize,
                preferredMenuWidth: isRegularWidth ? 290 : 272
            )

            ZStack(alignment: .topLeading) {
                Color.black.opacity(dark ? 0.30 : 0.14)
                    .opacity(isExpanded ? 1 : 0)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismissOverlay() }
                    .gesture(DragGesture(minimumDistance: 16))
                    .accessibilityAction(.escape) { dismissOverlay() }

                if hasCard {
                    let initialCardScale: CGFloat = localAnchor != nil ? 0.95 : 0.88
                    songPreviewCard(dark: dark, reduceBlur: reduceBlur, maxWidth: layout.menuWidth)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if size.width > 0, size.height > 0 { measuredCardSize = size }
                        }
                        .scaleEffect(isExpanded || reduceMotion ? 1.0 : initialCardScale, anchor: .center)
                        .opacity(isExpanded ? 1 : 0)
                        .offset(
                            x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                            y: isExpanded || reduceMotion ? 0 : layout.travelDy
                        )
                        .position(x: layout.cardCenterX, y: layout.cardCenterY)
                }

                menuPanel(dark: dark, reduceBlur: reduceBlur, width: layout.menuWidth, maxHeight: layout.maxMenuHeight)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.width > 0, size.height > 0 { measuredMenuSize = size }
                    }
                    .scaleEffect(
                        isExpanded || reduceMotion ? 1.0 : 0.84,
                        anchor: UnitPoint(x: layout.alignEnd ? 1 : 0, y: layout.menuBelow ? 0 : 1)
                    )
                    .opacity(isExpanded ? 1 : 0)
                    .position(x: layout.menuCenterX, y: layout.menuCenterY)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func songPreviewCard(dark: Bool, reduceBlur: Bool, maxWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        Button {
            guard let albumId = song.albumId, !albumId.isEmpty else { return }
            dismissOverlay()
            router.nowPlaying.close()
            router.open(
                .album(
                    browseId: albumId,
                    seed: BrowseItem(
                        browseId: albumId,
                        title: song.albumName ?? song.title,
                        subtitle: song.artist,
                        thumbnailUrl: song.thumbnailUrl,
                        type: .album
                    )
                )
            )
        } label: {
            HStack(spacing: 12) {
                ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 10)
                    .trackThumbnailFrame(isVideo: song.isVideo, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    ExplicitSongTitle(song: song, font: CollectionsType.title, color: .primary)
                    if !song.artist.isEmpty {
                        Text(song.artist)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(width: maxWidth, alignment: .leading)
            .background { FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
        }
        .buttonStyle(.plain)
        .compositingGroup()
        .shadow(color: .black.opacity(dark ? 0.44 : 0.18), radius: 22, y: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(song.title)
    }

    private func menuPanel(dark: Bool, reduceBlur: Bool, width: CGFloat, maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)

        return SongActionsSheet(song: song, embeddedInOverlay: true, onDismiss: dismissOverlay)
            .id(song)
            .frame(width: width)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
            .compositingGroup()
            .shadow(color: .black.opacity(dark ? 0.48 : 0.20), radius: 26, y: 14)
    }

    private func dismissOverlay() {
        if let onDismiss {
            onDismiss()
        } else {
            router.dismissSheet()
        }
    }
}

/// The song menu (ports ui/components/SongActionsSheet.kt, with the callbacks MainActivity.kt wires
/// into it).
///
/// Painted in the track's own colours. From the top: the track; the player's version rows (revert /
/// upgrade quality, song ↔ video — only for the playing track opened from the player); the account
/// rows (like, dislike, add to playlist, remove from this playlist on an editable playlist page) —
/// hidden signed out and for a file on the device, which has no YouTube identity to rate, except
/// remove from this playlist on a playlist kept on this device; the
/// download row carrying the download's whole life; start radio, play next, add to queue; open
/// album and open artist when the track knows them (resolved on the fly when the track lacks them); the
/// player's sleep timer and lyrics offset; share; and the player's copy-log row.
struct SongActionsSheet: View {
    let song: Song
    var embeddedInOverlay = false
    var onDismiss: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var pickingSleepTimer = false
    @State private var links: Song?
    @State private var resolvingLinks = false
    @State private var viewingSongInfo = false
    @State private var blockedQueueSong: Song?
    @State private var loader = SongActionsLoader()

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var activeQualityCeiling: AudioQuality {
        model.network.status.isMetered == true ? player.settings.audioQualityCellular : player.settings.audioQualityWifi
    }

    /// The ceiling that refused the row's tap refuses the queue commands too, with the same alert.
    private func queueUnlessAddonBlocked(_ queue: () -> Void) {
        if AddonSongQuality.isBlocked(song, registry: model.sourceRegistry, ceiling: activeQualityCeiling) {
            blockedQueueSong = song
        } else {
            queue()
        }
    }

    /// "Opened from the player": the player is up and this is its track. Only that copy of the menu
    /// carries the player's rows (sleep timer, lyrics offset, versions, the log).
    private var fromPlayer: Bool {
        model.router.nowPlaying.isPresented && player.currentSong?.videoId == song.videoId
    }

    /// A local file or a finished download has no YouTube identity to rate, save, fetch again or
    /// share a link for.
    private var isOffline: Bool { song.localUri != nil || LocalPlaylistStore.isDeviceSong(song) }

    private var albumId: String? { nonEmpty(song.albumId) ?? nonEmpty(links?.albumId) }
    private var artistId: String? { nonEmpty(song.artistId) ?? nonEmpty(links?.artistId) }

    var body: some View {
        ArtworkPaletteReader(artwork: song.thumbnailUrl, artPixels: ArtworkSize.row) { palette in
            ScrollView {
                VStack(spacing: 0) {
                    if viewingSongInfo {
                        SongInfoPanel(
                            song: song,
                            audioSpecs: loader.resolvedAudioSpecs(for: song, downloadLibrary: model.downloadLibrary)
                        ) {
                            viewingSongInfo = false
                        }
                    } else if pickingSleepTimer {
                        SleepTimerPicker(accent: palette.accentColor, divider: palette.dividerColor) { pickingSleepTimer = false }
                    } else {
                        rows(palette: palette)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationBackground { TintedSheetBackground(artwork: song.thumbnailUrl, palette: palette) }
            .presentationDragIndicator(.visible)
            .tint(palette.accentColor)
        }
        .task(id: song.videoId) {
            // The rating the menu shows is refreshed from YouTube as it opens.
            await store.loadSongMenu(song.videoId)
        }
        .task(id: song.videoId) { await resolveLinksIfNeeded() }
        .task(id: viewingSongInfo) {
            guard viewingSongInfo else { return }
            await loader.loadAudioQualityIfAvailable(for: song, downloadLibrary: model.downloadLibrary)
        }
        .task(id: song.videoId) {
            await loader.refreshCacheStatus(for: song, isOffline: isOffline, audioCache: model.audioCache)
        }
        .onDisappear {
            // A failure is worth stating once, not again next week.
            if case .failed = store.service.downloadState(song.videoId) { store.service.dismissDownloadFailure(song.videoId) }
        }
        .alert(
            L10n.addonBlockedTitle,
            isPresented: Binding(
                get: { blockedQueueSong != nil },
                set: { if !$0 { blockedQueueSong = nil } }
            ),
            presenting: blockedQueueSong
        ) { _ in
            Button(L10n.gotIt, role: .cancel) { blockedQueueSong = nil }
        } message: { song in
            Text(AddonSongQuality.blockedMessage(song, registry: model.sourceRegistry, ceiling: activeQualityCeiling,
                                                  metered: model.network.status.isMetered == true))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func rows(palette: ArtworkPalette) -> some View {
        if !embeddedInOverlay {
            SheetTrackHeader(song: song, subtitleColor: palette.onBackgroundVariantColor)
            SheetDivider(color: palette.dividerColor)
        }

        versionRows(palette: palette)

        if LocalPlaylistStore.isDeviceSong(song) {
            DeviceLikeRow(song: song)
            SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, accent: palette.accentColor,
                           identifier: "songActions.addToPlaylist") {
                model.router.present(.playlistPicker([song]))
            }
        }
        if !fromPlayer, model.router.path(for: model.router.selectedTab).last == .history, store.canRemoveFromHistory(song) {
            SheetActionRow(symbol: "trash", label: L10n.removeFromHistory, tint: .red, identifier: "songActions.removeFromHistory") {
                close()
                store.removeFromHistory(song)
            }
        }
        let account = store.service.isSignedIn && !isOffline
        let removal = deviceRemoval
        if account || removal != nil {
            if account {
                let status = player.likeStatus(of: song)
                let liked = status == .like
                let disliked = status == .dislike
                SheetActionRow(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart, label: liked ? L10n.removeFromLiked : L10n.like,
                               tint: liked ? palette.accentColor : nil, accent: palette.accentColor, identifier: "songActions.like") {
                    // The sheet stays up for a rating: it shows the new state in place.
                    Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                    let next = player.toggleLike(song)
                    Task { await store.ratingChanged(song.videoId, from: status, to: next) }
                }
                SheetActionRow(symbol: disliked ? AppSymbol.dislikeFilled : AppSymbol.dislike,
                               label: disliked ? L10n.undoDislike : L10n.dislike,
                               tint: disliked ? palette.accentColor : nil, accent: palette.accentColor, identifier: "songActions.dislike") {
                    Haptics.shared.play(disliked ? .toggleOff : .toggleOn)
                    // Disliking the song that is playing skips it (the player's DislikeSkipPolicy).
                    let next = player.toggleDislike(song)
                    Task { await store.ratingChanged(song.videoId, from: status, to: next) }
                }
                SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, accent: palette.accentColor,
                               identifier: "songActions.addToPlaylist") {
                    // The picker is the next step, replacing this sheet rather than stacking on it.
                    model.router.present(.playlistPicker([song]))
                }
            }
            if account, let editable = editablePlaylist {
                SheetActionRow(symbol: "text.badge.minus", label: L10n.removeFromPlaylist, accent: palette.accentColor,
                               identifier: "songActions.removeFromPlaylist") {
                    close()
                    Task { await store.removeFromPlaylist(editable.browseId, song: song) }
                }
            } else if let removal {
                SheetActionRow(symbol: "text.badge.minus", label: L10n.removeFromPlaylist, accent: palette.accentColor,
                               identifier: "songActions.removeFromPlaylist") {
                    close()
                    store.removeFromDevicePlaylist(removal, song: song)
                }
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }

        SongDownloadRow(song: song, isOffline: isOffline, accent: palette.accentColor, sheetStyle: true)
        if loader.inCache {
            SheetActionRow(symbol: "trash", label: L10n.tr("remove_from_cache"), identifier: "songActions.removeFromCache") {
                Task { await loader.removeFromCache(song: song, audioCache: model.audioCache, player: player) }
            }
        }
        SheetActionRow(symbol: AppSymbol.radio, label: L10n.startRadio, accent: palette.accentColor, identifier: "songActions.radio") {
            queueUnlessAddonBlocked {
                close()
                Task { await player.startRadio(from: song) }
            }
        }
        SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, accent: palette.accentColor, identifier: "songActions.playNext") {
            queueUnlessAddonBlocked {
                close()
                player.playNext([song])
            }
        }
        SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, accent: palette.accentColor, identifier: "songActions.addToQueue") {
            queueUnlessAddonBlocked {
                close()
                player.addToQueue([song])
            }
        }
        if let albumId {
            SheetActionRow(symbol: AppSymbol.album, label: L10n.openAlbum, accent: palette.accentColor, identifier: "songActions.openAlbum") {
                // The track's cover stands in for the album's until the page loads its own.
                openPage(.album(browseId: albumId, seed: BrowseItem(browseId: albumId, title: song.albumName ?? song.title,
                                                                     subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)))
            }
        } else if resolvingLinks {
            loadingRow(symbol: AppSymbol.album, label: L10n.openAlbum, palette: palette)
        }
        if let artistId {
            SheetActionRow(symbol: "person", label: L10n.openArtist, accent: palette.accentColor, identifier: "songActions.openArtist") {
                // Never the track's cover for an artist: that page loads its own picture.
                openPage(.artist(browseId: artistId, seed: BrowseItem(browseId: artistId, title: song.artist, subtitle: L10n.artist,
                                                                       thumbnailUrl: nil, type: .artist)))
            }
        } else if resolvingLinks {
            loadingRow(symbol: "person", label: L10n.openArtist, palette: palette)
        }
        if embeddedInOverlay || isOffline {
            SheetActionRow(symbol: "info.circle", label: L10n.songInfo, accent: palette.accentColor, identifier: "songActions.songInfo") {
                withAnimation(.snappy(duration: 0.24)) { viewingSongInfo = true }
            }
        } else if !isOffline, !song.videoId.isEmpty {
            SheetActionRow(symbol: "info.circle", label: L10n.songInfo, accent: palette.accentColor, identifier: "songActions.songInfo") {
                // Replaces this sheet, as the playlist picker does.
                model.router.present(.songInfo(song))
            }
        }
        if fromPlayer {
            SheetActionRow(symbol: AppSymbol.sleepTimer, label: L10n.sleepTimer, value: sleepTimerStatus,
                           accent: palette.accentColor, identifier: "songActions.sleepTimer") {
                pickingSleepTimer = true
            }
            // Local files use the same lyric clock, so this sits outside the online-only rows.
            SheetActionRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, accent: palette.accentColor,
                           identifier: "songActions.lyricsOffset") {
                model.router.present(.lyricsOffset)
            }
        }
        if !isOffline, !song.videoId.isEmpty, let url = DetailText.shareURL(videoId: song.videoId) {
            ShareLink(item: url, subject: Text(song.title)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: L10n.share, accent: palette.accentColor)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("songActions.share")
        }
        if fromPlayer {
            // Last, and only from the player: it is about the track playing now.
            SheetActionRow(symbol: "ladybug", label: L10n.copyLog, accent: palette.accentColor, identifier: "songActions.copyLog") {
                let text = TrackLog.shared.forTrack(song)
                UIPasteboard.general.string = text
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                player.notice = QueueNotice(message: L10n.logCopiedLineCount(lines), symbol: nil)
                close()
            }
        }
    }

    /// The version rows: which recording is playing, answered before anything else on the menu.
    @ViewBuilder
    private func versionRows(palette: ArtworkPalette) -> some View {
        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: fromPlayer,
            currentItem: player.currentSong.map { PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: nil) },
            hasUpgradeSources: fromPlayer && PlayerQuality.hasUpgradeSources(app: model)
        )
        // Offered from the player outside a party (every member plays the same cut). Android showed
        // it only once the other cut was known to exist; the iOS player looks for it when asked and
        // says so if there is none.
        let offersVersion = fromPlayer && !player.isInParty && !isOffline
        if quality != nil || offersVersion {
            switch quality {
            case .revertToOriginal:
                SheetActionRow(symbol: "arrow.uturn.backward", label: L10n.revertToOriginal, accent: palette.accentColor) {
                    player.revertToOriginal()
                    close()
                }
            case .upgradeQuality(let enabled):
                SheetActionRow(symbol: "sparkles", label: L10n.upgradeQuality, accent: palette.accentColor, enabled: enabled) {
                    player.upgradeQuality()
                    close()
                }
            case nil:
                EmptyView()
            }
            if offersVersion {
                SheetActionRow(symbol: song.isVideo ? AppSymbol.musicNote : "video",
                               label: song.isVideo ? L10n.convertToAudio : L10n.convertToVideo, accent: palette.accentColor) {
                    close()
                    Task { await player.switchVersion() }
                }
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }
    }

    private func loadingRow(symbol: String, label: String, palette: ArtworkPalette) -> some View {
        SheetActionRowLabel(symbol: symbol, label: label, enabled: false, trailing: AnyView(ProgressView().controlSize(.small)))
    }

    /// "Remove from this playlist": only on a playlist page the account can edit, for a row that
    /// carries the per-entry id a removal is expressed in, and never from the player.
    private var editablePlaylist: UserPlaylist? {
        guard !fromPlayer, song.setVideoId != nil else { return nil }
        guard let top = model.router.path(for: model.router.selectedTab).last, case .playlist(let browseId, _) = top else { return nil }
        return store.editablePlaylist(browseId)
    }

    /// "Remove from this playlist" on a playlist kept on this device: any row, signed in or out, never
    /// from the player (MainActivity's local-page removal). The page's browse id, or nil.
    private var deviceRemoval: String? {
        fromPlayer ? nil : SongMenuModel.openDevicePlaylist(model)
    }

    private var sleepTimerStatus: String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return L10n.afterThisSong }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Android's needsLinks: any online song missing its album or artist id, from any menu.
    private func resolveLinksIfNeeded() async {
        guard SongMenuModel.needsLinkLookup(song) else { return }
        resolvingLinks = true
        links = try? await model.repository.trackLinks(videoId: song.videoId)
        resolvingLinks = false
    }

    private func close() {
        if let onDismiss {
            onDismiss()
            return
        }
        model.router.dismissSheet()
        dismiss()
    }

    /// Navigating takes the player down with the sheet, or the page lands behind a still-covering
    /// player.
    private func openPage(_ route: AppRoute) {
        close()
        model.router.nowPlaying.close()
        model.router.open(route)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// Shared loader for song metadata, album/artist link resolution, download audio specs, and cache status.
@MainActor
@Observable
final class SongActionsLoader {
    private var audioSpecs: (song: Song, value: DownloadedAudioSpecs)?
    var links: Song?
    var resolvingLinks = false
    var inCache = false

    func localAudioURL(for song: Song, downloadLibrary: DownloadLibrary) -> URL? {
        PlaybackSourceFactory.inspectableAudioURL(for: song, savedURL: downloadLibrary.savedFileURL(for: song.videoId))
    }

    func hasAudioQualityInfo(for song: Song, downloadLibrary: DownloadLibrary) -> Bool {
        localAudioURL(for: song, downloadLibrary: downloadLibrary) != nil
            || !(song.downloadFormat ?? "").isEmpty
            || song.localUri != nil
            || downloadLibrary.records[song.videoId] != nil
    }

    func resolvedAudioSpecs(for song: Song, downloadLibrary: DownloadLibrary) -> DownloadedAudioSpecs? {
        if let audioSpecs, audioSpecs.song == song { return audioSpecs.value }
        guard hasAudioQualityInfo(for: song, downloadLibrary: downloadLibrary) else { return nil }
        return DownloadedAudioSpecs.fallback(for: song, fileURL: localAudioURL(for: song, downloadLibrary: downloadLibrary))
    }

    func audioSourceLabel(for song: Song, downloadLibrary: DownloadLibrary) -> String? {
        if let record = downloadLibrary.records[song.videoId] {
            return record.origin == .download ? L10n.downloaded : L10n.importedMusic
        }
        if song.localPath != nil || song.localUri != nil {
            return L10n.localMusic
        }
        return nil
    }

    func loadAudioQualityIfAvailable(for song: Song, downloadLibrary: DownloadLibrary) async {
        do {
            try Task.checkCancellation()
            guard hasAudioQualityInfo(for: song, downloadLibrary: downloadLibrary) else {
                audioSpecs = nil
                return
            }
            let inspected = await DownloadedAudioInspector.shared.inspect(song, fileURL: localAudioURL(for: song, downloadLibrary: downloadLibrary))
            guard !Task.isCancelled else { return }
            audioSpecs = (song, inspected)
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed inspecting song menu quality for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func resolveLinksIfNeeded(for song: Song, fromPlayer: Bool, isOffline: Bool, repository: YTMusicRepository) async {
        guard fromPlayer, !isOffline, SongMenuModel.needsLinkLookup(song) else { return }
        resolvingLinks = true
        defer { resolvingLinks = false }
        do {
            try Task.checkCancellation()
            let resolved = try await repository.trackLinks(videoId: song.videoId)
            guard !Task.isCancelled else { return }
            links = resolved
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed resolving links for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshCacheStatus(for song: Song, isOffline: Bool, audioCache: AudioStreamCache?) async {
        guard !isOffline, let audioCache, let trackID = OfflineBackup.trackID(of: song) else {
            inCache = false
            return
        }
        do {
            try Task.checkCancellation()
            let renditions = await audioCache.renditions(ofTrack: trackID)
            guard !Task.isCancelled else { return }
            inCache = !renditions.isEmpty
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed checking cache status for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func removeFromCache(song: Song, audioCache: AudioStreamCache?, player: PlayerController) async {
        guard let audioCache, let trackID = OfflineBackup.trackID(of: song) else { return }
        do {
            try Task.checkCancellation()
            await audioCache.discard(trackID: trackID, keepComplete: false)
            inCache = false
            player.notice = QueueNotice(message: L10n.tr("removed_from_cache"), symbol: "trash")
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed removing \(song.videoId, privacy: .public) from cache: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Shared callbacks and formatters reused by both `SongActionsSheet` and `PlayerSongMenuOverlay`.
@MainActor
enum SongMenuActions {
    static func sleepTimerStatus(player: PlayerController) -> String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return L10n.afterThisSong }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func toggleLike(song: Song, player: PlayerController, store: CollectionsStore) {
        let status = player.likeStatus(of: song)
        Haptics.shared.play(status == .like ? .toggleOff : .toggleOn)
        let next = player.toggleLike(song)
        Task { await store.ratingChanged(song.videoId, from: status, to: next) }
    }

    static func toggleDislike(song: Song, player: PlayerController, store: CollectionsStore) {
        let status = player.likeStatus(of: song)
        Haptics.shared.play(status == .dislike ? .toggleOff : .toggleOn)
        let next = player.toggleDislike(song)
        Task { await store.ratingChanged(song.videoId, from: status, to: next) }
    }

    static func copyLog(song: Song, player: PlayerController) {
        let text = TrackLog.shared.forTrack(song)
        UIPasteboard.general.string = text
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        player.notice = QueueNotice(message: L10n.logCopiedLineCount(lines), symbol: nil)
    }
}

/// A local file has a heart and no account rating or dislike action.
struct DeviceLikeRow: View {
    let song: Song
    @Environment(PlayerController.self) private var player

    var body: some View {
        let liked = player.likeStatus(of: song) == .like
        FrostedMenuRow(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart,
                       label: liked ? L10n.removeFromLiked : L10n.like,
                       identifier: "songActions.like") {
            Haptics.shared.play(liked ? .toggleOff : .toggleOn)
            player.toggleLike(song)
        }
    }
}

/// Uniform download row model shared between list song overlay and floating player menu.
struct SongDownloadRowState {
    let symbol: String
    let label: String
    let value: String?
    let tint: Color?
    let accent: Color
    var isSaved = false
    var isFailed = false
    let action: () -> Void

    @MainActor
    static func resolve(song: Song, isOffline: Bool, accent: Color, store: CollectionsStore,
                        download: @escaping () -> Void) -> SongDownloadRowState? {
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued:
            return SongDownloadRowState(
                symbol: "arrow.down.circle.dotted",
                label: DownloadNotice.queuedRowLabel(waitingForWiFi: service.isWaitingForWiFi),
                value: L10n.cancel,
                tint: nil,
                accent: accent,
                action: { service.cancelDownload(song.videoId) }
            )
        case .running(let fraction):
            return SongDownloadRowState(
                symbol: "arrow.down.circle.dotted",
                label: L10n.downloadNotificationTitle,
                value: fraction > 0 ? "\(Int(fraction * 100))%" : nil,
                tint: accent,
                accent: accent,
                action: { service.cancelDownload(song.videoId) }
            )
        case .failed(let reason):
            return SongDownloadRowState(
                symbol: "exclamationmark.circle",
                label: reason,
                value: L10n.retry,
                tint: .red,
                accent: .red,
                isFailed: true,
                action: {
                    if !service.retryDownload(song.videoId) { download() }
                }
            )
        case nil:
            if service.isDownloaded(song.videoId) {
                return SongDownloadRowState(
                    symbol: AppSymbol.downloaded,
                    label: L10n.savedToDownloads,
                    value: L10n.delete,
                    tint: accent,
                    accent: accent,
                    isSaved: true,
                    action: { service.deleteDownload(song.videoId) }
                )
            } else if !isOffline {
                return SongDownloadRowState(
                    symbol: AppSymbol.download,
                    label: L10n.download,
                    value: nil,
                    tint: nil,
                    accent: accent,
                    action: download
                )
            } else {
                return nil
            }
        }
    }
}

/// One row carrying the whole life of a download (SongActionsSheet.kt's DownloadRow).
struct SongDownloadRow: View {
    let song: Song
    let isOffline: Bool
    let accent: Color
    /// Drawn like the sheet's other rows, or like the player menu's.
    var sheetStyle = false

    @Environment(AppModel.self) private var model
    @State private var document: DownloadedAudioDocument?
    @State private var exporting = false
    @State private var exportError: String?

    private var downloadAction: () -> Void {
        if case .songActions(let selected, true) = model.router.sheet, selected.videoId == song.videoId {
            return { _ = model.downloads.download([song], preferCache: true) }
        }
        return { CollectionsStore.shared(for: model).download(song) }
    }

    var body: some View {
        let store = CollectionsStore.shared(for: model)
        VStack(spacing: 0) {
            if let row = SongDownloadRowState.resolve(song: song, isOffline: isOffline, accent: accent,
                                                      store: store, download: downloadAction) {
                if sheetStyle {
                    SheetActionRow(symbol: row.symbol, label: row.label, value: row.value, tint: row.tint,
                                   accent: row.accent, identifier: "songActions.download", action: row.action)
                } else {
                    FrostedMenuRow(
                        symbol: row.symbol,
                        label: row.label,
                        labelLines: row.isFailed ? nil : 2,
                        value: row.value,
                        tint: row.tint,
                        valueColor: row.accent,
                        identifier: "songActions.download",
                        action: row.action
                    )
                }
                if row.isSaved, model.downloadLibrary.records[song.videoId]?.origin == .download {
                    if sheetStyle {
                        SheetActionRow(symbol: "square.and.arrow.up", label: L10n.exportToFiles,
                                       identifier: "songActions.exportToFiles", action: exportSong)
                    } else {
                        FrostedMenuRow(symbol: "square.and.arrow.up", label: L10n.exportToFiles,
                                       identifier: "songActions.exportToFiles", action: exportSong)
                    }
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentTypes: document.map { [$0.type] } ?? [],
                      defaultFilename: document?.filename) { result in
            document = nil
            if case .failure(let error) = result { report(error) }
        } onCancellation: {
            document = nil
        }
        .alert(L10n.exportToFiles, isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button(L10n.done, role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private func exportSong() {
        let library = model.downloadLibrary
        do {
            guard let record = library.records[song.videoId], record.path == library.saved[song.videoId] else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let audio = try library.store.exportAudio(record)
            document = DownloadedAudioDocument(song: song, url: audio.url, type: audio.type)
            exporting = true
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        DebugLog.w("Downloads", "Audio export failed (\((error as NSError).code))")
        exportError = L10n.exportFailed(error.localizedDescription)
    }
}

/// Gives Files the original tagged audio without decoding it or loading the track into view state.
private struct DownloadedAudioDocument: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.audio]

    let url: URL
    let type: UTType
    let filename: String

    init(song: Song, url: URL, type: UTType) {
        self.url = url
        self.type = type
        filename = DownloadStore.fileName(for: song, extension: url.pathExtension)
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: [])
    }
}

/// Keep the countdown current in both song menus even after the picker closes.
struct SleepTimerMenuRow: View {
    let action: () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        if player.sleepTimer?.deadline != nil {
            TimelineView(.periodic(from: .now, by: 1)) { _ in row }
        } else {
            row
        }
    }

    private var row: some View {
        FrostedMenuRow(
            symbol: AppSymbol.sleepTimer,
            label: L10n.sleepTimer,
            value: SongMenuActions.sleepTimerStatus(player: player),
            identifier: "songActions.sleepTimer",
            action: action
        )
    }
}

/// End of track or a duration, and a way out once one is running (SongActionsSheet.kt's
/// SleepTimerPicker). "After this song" leads: it is the one people reach for at the end of a listen.
struct SleepTimerPicker: View {
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    @State private var customPage = false
    @State private var customMinutes = 90.0

    // ponytail: Android's 5-minute step and 12-hour maximum, as two constants here rather than on the kit.
    private static let customStep = 5.0
    private static let customMax = 720.0

    static func durationText(_ minutes: Int) -> String {
        minutes < 60 ? L10n.minutesShort(minutes) : L10n.hoursMinutesShort(minutes / 60, minutes % 60)
    }

    var body: some View {
        if customPage { customBody } else { pickerBody }
    }

    private var customBody: some View {
        VStack(spacing: 0) {
            SheetPanelHeader(title: L10n.sleepTimerCustom, onBack: { customPage = false })
            SheetDivider(color: divider)
            Text(Self.durationText(Int(customMinutes)))
                .font(.system(size: 44, weight: .semibold).monospacedDigit())
                .padding(.top, 28)
                .accessibilityIdentifier("sleepTimer.customReadout")
            HStack(spacing: 8) {
                Button { step(-Self.customStep) } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                    .disabled(customMinutes <= Self.customStep)
                    .accessibilityLabel(L10n.less)
                    .accessibilityIdentifier("sleepTimer.customLess")
                Slider(value: $customMinutes, in: Self.customStep...Self.customMax, step: Self.customStep)
                    .tint(accent)
                    .accessibilityValue(Self.durationText(Int(customMinutes)))
                Button { step(Self.customStep) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                    .disabled(customMinutes >= Self.customMax)
                    .accessibilityLabel(L10n.more)
                    .accessibilityIdentifier("sleepTimer.customMore")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            SheetActionRow(symbol: "timer", label: L10n.startSleepTimer, accent: accent, identifier: "sleepTimer.customStart") {
                player.startSleepTimer(minutes: Int(customMinutes))
                onBack()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.sleepTimerCustom")
    }

    private func step(_ delta: Double) {
        customMinutes = min(max(customMinutes + delta, Self.customStep), Self.customMax)
    }

    @ViewBuilder
    private var pickerBody: some View {
        let timer = player.sleepTimer
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                SheetPanelHeader(title: L10n.sleepTimer, subtitle: subtitle(timer), onBack: onBack)
            }
            SheetDivider(color: divider)
            option(L10n.afterThisSong, selected: timer?.afterTrack == true) {
                player.startSleepTimerAfterTrack()
            }
            ForEach(SleepTimerRequest.presetMinutes, id: \.self) { minutes in
                presetOption(minutes, timer: timer)
            }
            customOption(timer: timer)
            if timer != nil {
                SheetActionRow(symbol: AppSymbol.close, label: L10n.turnOffTimer, accent: accent, identifier: "sleepTimer.off") {
                    player.cancelSleepTimer()
                    onBack()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.sleepTimer")
    }

    private func subtitle(_ timer: SleepTimerState?) -> String {
        if let remaining = player.sleepTimerRemaining {
            let seconds = Int(remaining.rounded(.up))
            return L10n.pauseCountdown(String(format: "%d:%02d", seconds / 60, seconds % 60))
        }
        return timer?.afterTrack == true ? L10n.pauseAfterSong : L10n.pauseAfterAWhile
    }

    private func presetOption(_ minutes: Int, timer: SleepTimerState?) -> some View {
        let label: String = minutes == 60 ? L10n.oneHour : L10n.minuteCount(minutes)
        let selected: Bool = timer?.presetMinutes == minutes && timer?.afterTrack != true
        return option(label, selected: selected) { player.startSleepTimer(minutes: minutes) }
    }

    /// Ticked for a running length that is not a preset; it opens at that length, else 90 minutes.
    private func customOption(timer: SleepTimerState?) -> some View {
        let running = timer.flatMap { $0.afterTrack ? nil : $0.presetMinutes }.flatMap { SleepTimerRequest.presetMinutes.contains($0) ? nil : $0 }
        let label = running.map { "\(L10n.sleepTimerCustom) · \(Self.durationText($0))" } ?? L10n.sleepTimerCustom
        return Button {
            Haptics.shared.play(.select)
            customMinutes = Double(running ?? 90)
            customPage = true
        } label: {
            HStack {
                Text(label).font(CollectionsType.body)
                Spacer()
                if running != nil {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(L10n.running)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityIdentifier("sleepTimer.custom")
        .accessibilityAddTraits(running != nil ? .isSelected : [])
    }

    private func option(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.play(.select)
            action()
            onBack()
        } label: {
            HStack {
                Text(label).font(CollectionsType.body)
                Spacer()
                if selected {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(L10n.running)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
