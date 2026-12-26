// Top-right frosted dark-glass song menu overlay presented over the Now Playing screen.
import BitChordCore
import CoreImage
import Downloads
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UIKit

private let playerMenuLog = Logger(subsystem: "com.music.bitchord", category: "PlayerSongMenu")

private struct BackdropSnapshot {
    let image: UIImage
    let canvasSize: CGSize
}

/// Captures a single downscaled, saturated, and CoreImage pre-blurred still of the paused player
/// window so opening and closing the menu runs as a pure fade with zero GPU blur halo or zoom.
@MainActor
private enum MenuBackdropRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let captureScale: CGFloat = 0.35

    static func capture(window: UIWindow?, blurPoints: CGFloat, saturation: CGFloat) -> BackdropSnapshot? {
        guard let targetWindow = window ?? activeKeyWindow(), !targetWindow.bounds.isEmpty else { return nil }
        let bounds = targetWindow.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = captureScale
        format.opaque = true
        let raw = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            targetWindow.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        let processed = preBlur(image: raw, scale: captureScale, blurPoints: blurPoints, saturation: saturation)
        return BackdropSnapshot(image: processed, canvasSize: bounds.size)
    }

    static func preBlur(image raw: UIImage, scale: CGFloat, blurPoints: CGFloat, saturation: CGFloat) -> UIImage {
        guard let input = CIImage(image: raw) else { return raw }
        var current = input
        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(current, forKey: kCIInputImageKey)
            controls.setValue(saturation, forKey: kCIInputSaturationKey)
            controls.setValue(0.0, forKey: kCIInputBrightnessKey)
            controls.setValue(1.0, forKey: kCIInputContrastKey)
            if let out = controls.outputImage { current = out }
        }
        let clamped = current.clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return raw }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(max(1, blurPoints * scale), forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage?.cropped(to: input.extent),
              let cgImage = ciContext.createCGImage(blurred, from: input.extent) else {
            return raw
        }
        return UIImage(cgImage: cgImage, scale: scale, orientation: raw.imageOrientation)
    }

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
    }
}

/// Animates and anchors the top-right frosted song menu overlay above Now Playing without UIKit's bottom sheet chrome.
struct PlayerSongMenuOverlayHost: View {
    let song: Song?
    let artworkImage: UIImage?
    let size: CGSize
    let insets: EdgeInsets
    let isOpen: Bool
    let onDismiss: () -> Void
    /// Opens the mix view, once the menu is away.
    let onAutomixOverview: () -> Void

    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presentedSong: Song?
    @State private var isExpanded = false
    @State private var dismissTask: Task<Void, Never>?
    @State private var hostWindow: UIWindow?
    @State private var snapshot: BackdropSnapshot?

    private var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }

    var body: some View {
        ZStack {
            if let presentedSong {
                PlayerSongMenuOverlay(
                    song: presentedSong,
                    artworkImage: artworkImage,
                    snapshot: snapshot,
                    size: size,
                    insets: insets,
                    isExpanded: isExpanded,
                    reduceBlur: settings.reduceDynamicBlur || reduceTransparency,
                    reduceMotion: reduceAnimation,
                    onRequestDismiss: { immediately, completion in
                        close(immediately: immediately, completion: completion)
                    },
                    onAutomixOverview: onAutomixOverview
                )
                .id(presentedSong)
            }
        }
        .background(MenuHostWindowFinder { window in
            if hostWindow !== window { hostWindow = window }
        })
        .onChange(of: isOpen) { _, open in
            if open {
                dismissTask?.cancel()
                dismissTask = nil
            }
        }
        .task(id: isOpen ? song : nil) {
            if isOpen {
                // A track change during dismissal must not discard the tapped action.
                guard dismissTask == nil else { return }
                guard let current = song else { return }
                let reduceBlur = settings.reduceDynamicBlur || reduceTransparency
                let alreadyShowing = presentedSong != nil && isExpanded
                if !alreadyShowing && snapshot == nil, !reduceBlur {
                    // Wait for the Now Playing sheet to finish docking before screenshotting so the
                    // backdrop never captures the underlying Home tab mid-slide, and give Canvas a
                    // beat to settle its paused frame.
                    for _ in 0..<24 where router.nowPlaying.isMoving {
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    try? await Task.sleep(for: .milliseconds(32))
                    guard !Task.isCancelled else { return }
                    snapshot = MenuBackdropRenderer.capture(
                        window: hostWindow,
                        blurPoints: 22.0,
                        saturation: 1.25
                    )
                }
                if presentedSong?.videoId != current.videoId, presentedSong != nil { snapshot = nil }
                if presentedSong != current {
                    presentedSong = current
                }
                guard !alreadyShowing else { return }
                isExpanded = false
                await Task.yield()
                guard !Task.isCancelled else { return }
                let anim: Animation = reduceAnimation
                    ? .linear(duration: 0.14)
                    : .easeOut(duration: 0.20)
                withAnimation(anim) { isExpanded = true }
            } else if presentedSong != nil {
                collapseOut(completion: nil)
            }
        }
    }

    private func close(immediately: Bool, completion: (() -> Void)?) {
        if immediately {
            dismissTask?.cancel()
            dismissTask = nil
            isExpanded = false
            presentedSong = nil
            snapshot = nil
            onDismiss()
            completion?()
        } else {
            collapseOut {
                onDismiss()
                completion?()
            }
        }
    }

    private func collapseOut(completion: (() -> Void)?) {
        guard dismissTask == nil else { return }
        let duration: Double = reduceAnimation ? 0.10 : 0.18
        withAnimation(.easeOut(duration: duration)) {
            isExpanded = false
        }
        dismissTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(Int(duration * 1000) + 15))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            dismissTask = nil
            presentedSong = nil
            snapshot = nil
            completion?()
        }
    }
}

/// Top-right frosted dark-glass panel displaying Android-aligned Now Playing quick tiles, grouped rows, and sub-panels.
private struct PlayerSongMenuOverlay: View {
    let song: Song
    let artworkImage: UIImage?
    let snapshot: BackdropSnapshot?
    let size: CGSize
    let insets: EdgeInsets
    let isExpanded: Bool
    let reduceBlur: Bool
    let reduceMotion: Bool
    let onRequestDismiss: (_ immediately: Bool, _ completion: (() -> Void)?) -> Void
    let onAutomixOverview: () -> Void

    private enum SubPanel: Equatable {
        case main, sleepTimer, playbackSpeed, songInfo, audioQuality
    }

    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @State private var loader = SongActionsLoader()
    @State private var subPanel: SubPanel = .main
    @State private var overlayGlobalOrigin: CGPoint = .zero

    private var store: CollectionsStore { CollectionsStore.shared(for: app) }
    private var isOffline: Bool { song.localUri != nil || LocalPlaylistStore.isDeviceSong(song) }
    private var isRegularWidth: Bool { size.width >= 680 }
    private var albumId: String? { nonEmpty(song.albumId) ?? nonEmpty(loader.links?.albumId) }
    private var artistId: String? { nonEmpty(song.artistId) ?? nonEmpty(loader.links?.artistId) }

    private var panelWidth: CGFloat {
        let horizontalMargin: CGFloat = isRegularWidth ? 24 : 14
        let available = max(220, size.width - horizontalMargin * 2)
        if subPanel == .songInfo {
            return min(340, available)
        }
        let target: CGFloat = isRegularWidth ? 290 : 272
        return min(target, available)
    }

    private var topPadding: CGFloat {
        isRegularWidth ? max(insets.top + 32, 46) : insets.top + 36
    }

    private var bottomPadding: CGFloat {
        max(insets.bottom, 12) + 12
    }

    private var maxPanelHeight: CGFloat {
        max(240, size.height - topPadding - bottomPadding)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        let trailingMargin: CGFloat = isRegularWidth ? 24 : 14
        let panelOrigin = CGPoint(
            x: max(0, size.width - trailingMargin - panelWidth),
            y: topPadding
        )

        ZStack(alignment: .topTrailing) {
            Color.black
                .opacity(isExpanded ? 0.30 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onRequestDismiss(false, nil) }
                // Swallow larger drags without stealing light taps from empty space around the menu.
                .gesture(DragGesture(minimumDistance: 16))
                .accessibilityAction(.escape) { onRequestDismiss(false, nil) }

            panelBody(shape: shape)
                .frame(width: panelWidth)
                .frame(maxHeight: maxPanelHeight)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    MenuFrostedBackdrop(
                        shape: shape,
                        origin: panelOrigin,
                        overlayGlobalOrigin: overlayGlobalOrigin,
                        canvasSize: size,
                        snapshot: snapshot,
                        artworkImage: artworkImage,
                        reduceBlur: reduceBlur
                    )
                    .allowsHitTesting(false)
                }
                .clipShape(shape)
                .contentShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.65))
                .compositingGroup()
                .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
                .padding(.top, topPadding)
                .padding(.trailing, trailingMargin)
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)
        }
        .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .global).origin }) { origin in
            if abs(origin.x - overlayGlobalOrigin.x) > 0.5 || abs(origin.y - overlayGlobalOrigin.y) > 0.5 {
                overlayGlobalOrigin = origin
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("sheet.songActions")
        .task(id: song.videoId) {
            await loadMenuData()
        }
        .task(id: "\(song.videoId)|\(song.localPath ?? "")|\(song.downloadFormat ?? "")") {
            await loader.loadAudioQualityIfAvailable(for: song, downloadLibrary: app.downloadLibrary)
        }
    }

    @ViewBuilder
    private func panelBody(shape: RoundedRectangle) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                switch subPanel {
                case .main:
                    menuContent
                case .playbackSpeed:
                    PlaybackSpeedPicker {
                        withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                    }
                    .padding(.vertical, 8)
                case .sleepTimer:
                    SleepTimerPicker(accent: .white, divider: Color.white.opacity(0.12)) {
                        withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                    }
                    .padding(.vertical, 8)
                case .audioQuality:
                    if let specs = loader.resolvedAudioSpecs(for: song, downloadLibrary: app.downloadLibrary) {
                        AudioQualityPanel(
                            specs: specs,
                            sourceLabel: loader.audioSourceLabel(for: song, downloadLibrary: app.downloadLibrary),
                            labelColor: Color.white.opacity(0.65),
                            valueColor: .white,
                            dividerColor: Color.white.opacity(0.12)
                        ) {
                            withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                        }
                        .padding(.vertical, 8)
                    }
                case .songInfo:
                    SongInfoPanel(
                        song: song,
                        audioSpecs: loader.resolvedAudioSpecs(for: song, downloadLibrary: app.downloadLibrary)
                    ) {
                        withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(shape)
    }

    @ViewBuilder
    private var menuContent: some View {
        let canRate = store.service.isSignedIn && !isOffline
        let shareURL = (!isOffline && !song.videoId.isEmpty) ? DetailText.shareURL(videoId: song.videoId) : nil
        let hasQuickActions = canRate || shareURL != nil

        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: true,
            currentItem: player.currentSong.map {
                PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: player.currentPlaybackURI(for: $0))
            },
            hasUpgradeSources: PlayerQuality.hasUpgradeSources(app: app)
        )
        let offersVersion = !player.isInParty && !isOffline
        let hasVersionGroup = quality != nil || offersVersion

        let specs = loader.resolvedAudioSpecs(for: song, downloadLibrary: app.downloadLibrary)

        if hasQuickActions {
            quickActionsHeader(canRate: canRate, shareURL: shareURL)
        }

        if hasVersionGroup {
            if hasQuickActions { FrostedMenuGroupDivider() }
            versionGroupRows(quality: quality, offersVersion: offersVersion)
        }

        let canAdd = canRate || LocalPlaylistStore.isDeviceSong(song)
        if canAdd {
            if hasQuickActions || hasVersionGroup { FrostedMenuGroupDivider() }
            if LocalPlaylistStore.isDeviceSong(song) { DeviceLikeRow(song: song) }
            FrostedMenuRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, identifier: "songActions.addToPlaylist") {
                onRequestDismiss(true) {
                    app.router.present(.playlistPicker([song]))
                }
            }
        }

        if hasQuickActions || hasVersionGroup || canAdd { FrostedMenuGroupDivider() }
        FrostedMenuRow(symbol: AppSymbol.radio, label: L10n.startRadio, identifier: "songActions.radio") {
            onRequestDismiss(false) {
                Task { await player.startRadio(from: song) }
            }
        }
        FrostedMenuRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "songActions.playNext") {
            onRequestDismiss(false) { player.playNext([song]) }
        }
        FrostedMenuRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "songActions.addToQueue") {
            onRequestDismiss(false) { player.addToQueue([song]) }
        }
        SongDownloadRow(song: song, isOffline: isOffline, accent: .white)
        if loader.inCache {
            FrostedMenuRow(symbol: "trash", label: L10n.tr("remove_from_cache"), identifier: "songActions.removeFromCache") {
                onRequestDismiss(false) {
                    Task { await loader.removeFromCache(song: song, audioCache: app.audioCache, player: player) }
                }
            }
        }
        if let specs {
            FrostedMenuRow(
                symbol: specs.tier.symbol,
                label: L10n.audioQuality,
                value: specs.shortBadge ?? specs.tier.shortLabel,
                identifier: "songActions.audioQuality"
            ) {
                withAnimation(.snappy(duration: 0.24)) { subPanel = .audioQuality }
            }
        }

        FrostedMenuGroupDivider()
        if let albumId {
            FrostedMenuRow(
                symbol: AppSymbol.album,
                label: L10n.openAlbum,
                subtitle: nonEmpty(song.albumName),
                identifier: "songActions.openAlbum"
            ) {
                openPage(.album(
                    browseId: albumId,
                    seed: BrowseItem(browseId: albumId, title: song.albumName ?? song.title,
                                     subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)
                ))
            }
        } else if loader.resolvingLinks {
            FrostedMenuLoadingRow(symbol: AppSymbol.album, label: L10n.openAlbum)
        }
        if let artistId {
            FrostedMenuRow(
                symbol: AppSymbol.artist,
                label: L10n.openArtist,
                subtitle: nonEmpty(song.artist),
                identifier: "songActions.openArtist"
            ) {
                openPage(.artist(
                    browseId: artistId,
                    seed: BrowseItem(browseId: artistId, title: song.artist, subtitle: L10n.artist,
                                     thumbnailUrl: nil, type: .artist)
                ))
            }
        } else if loader.resolvingLinks {
            FrostedMenuLoadingRow(symbol: AppSymbol.artist, label: L10n.openArtist)
        }
        FrostedMenuRow(
            symbol: "info.circle",
            label: L10n.songInfo,
            identifier: "songActions.songInfo"
        ) {
            withAnimation(.snappy(duration: 0.24)) { subPanel = .songInfo }
        }

        FrostedMenuGroupDivider()
        FrostedMenuRow(
            symbol: "speedometer",
            label: L10n.playbackSpeed,
            value: player.settings.pureAudio ? L10n.pureAudioSpeed : PlaybackSpeedPicker.label(for: player.settings.playbackSpeed),
            identifier: "songActions.playbackSpeed"
        ) {
            withAnimation(.snappy(duration: 0.24)) { subPanel = .playbackSpeed }
        }
        .disabled(player.settings.pureAudio)
        SleepTimerMenuRow {
            withAnimation(.snappy(duration: 0.24)) { subPanel = .sleepTimer }
        }
        if player.offersAutomixOverview(for: song) {
            FrostedMenuRow(symbol: "waveform", label: L10n.automixOverview, identifier: "songActions.automixOverview") {
                onRequestDismiss(true, onAutomixOverview)
            }
        }
        FrostedMenuRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, identifier: "songActions.lyricsOffset") {
            onRequestDismiss(true) {
                app.router.present(.lyricsOffset)
            }
        }
        FrostedMenuRow(symbol: "ladybug", label: L10n.copyLog, identifier: "songActions.copyLog") {
            SongMenuActions.copyLog(song: song, player: player)
            onRequestDismiss(false, nil)
        }
    }

    private func quickActionsHeader(canRate: Bool, shareURL: URL?) -> some View {
        let status = player.likeStatus(of: song)
        let liked = status == .like
        let disliked = status == .dislike

        return HStack(spacing: 4) {
            if canRate {
                Button {
                    SongMenuActions.toggleLike(song: song, player: player, store: store)
                } label: {
                    FrostedMenuQuickTile(
                        symbol: liked ? "star.fill" : "star",
                        label: L10n.like,
                        highlighted: liked
                    )
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityLabel(liked ? L10n.removeFromLiked : L10n.like)
                .accessibilityIdentifier("songActions.like")

                Button {
                    SongMenuActions.toggleDislike(song: song, player: player, store: store)
                } label: {
                    FrostedMenuQuickTile(
                        symbol: disliked ? "heart.slash.fill" : "heart.slash",
                        label: L10n.dislike,
                        highlighted: disliked
                    )
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityLabel(disliked ? L10n.undoDislike : L10n.dislike)
                .accessibilityIdentifier("songActions.dislike")
            }

            if let shareURL {
                ShareLink(item: shareURL, subject: Text(song.title)) {
                    FrostedMenuQuickTile(symbol: AppSymbol.share, label: L10n.share, highlighted: false)
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityIdentifier("songActions.share")
            }
        }
        .frame(height: 64)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func versionGroupRows(quality: PlayerQualityMenu.Row?, offersVersion: Bool) -> some View {
        switch quality {
        case .revertToOriginal:
            FrostedMenuRow(symbol: "arrow.uturn.backward", label: L10n.revertToOriginal) {
                onRequestDismiss(false) { player.revertToOriginal() }
            }
        case .upgradeQuality(let enabled):
            FrostedMenuRow(symbol: "sparkles", label: L10n.upgradeQuality, enabled: enabled) {
                onRequestDismiss(false) { player.upgradeQuality() }
            }
        case nil:
            EmptyView()
        }

        if offersVersion {
            FrostedMenuRow(
                symbol: song.isVideo ? AppSymbol.musicNote : "video",
                label: song.isVideo ? L10n.convertToAudio : L10n.convertToVideo
            ) {
                onRequestDismiss(false) {
                    Task { await player.switchVersion() }
                }
            }
        }
    }

    private func loadMenuData() async {
        do {
            try Task.checkCancellation()
            async let refreshMenu: Void = store.loadSongMenu(song.videoId)
            async let links: Void = loader.resolveLinksIfNeeded(for: song, fromPlayer: true, isOffline: isOffline, repository: app.repository)
            async let cache: Void = loader.refreshCacheStatus(for: song, isOffline: isOffline, audioCache: app.audioCache)
            _ = await (refreshMenu, links, cache)
        } catch is CancellationError {
            return
        } catch {
            playerMenuLog.error("Failed loading player song menu metadata for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func openPage(_ route: AppRoute) {
        onRequestDismiss(true) {
            app.router.nowPlaying.close()
            app.router.open(route)
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

struct FrostedMenuQuickTile: View {
    let symbol: String
    let label: String
    let highlighted: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(highlighted ? ink : ink.opacity(0.90))
                .artworkInk(darkMenu: true)
                .frame(height: 22)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(highlighted ? 0.96 : 0.80))
                .artworkInk(darkMenu: true)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ink.opacity(highlighted ? 0.14 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct FrostedMenuTileButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(ink.opacity(configuration.isPressed ? 0.12 : 0))
            )
    }
}

private struct PlaybackSpeedPicker: View {
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    private static let presets: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    static func label(for speed: Float) -> String {
        speed.formatted(.number.locale(LanguageBundle.locale).precision(.fractionLength(1...2))) + "×"
    }

    var body: some View {
        let speed = player.settings.playbackSpeed
        let currentLabel = Self.label(for: speed)
        VStack(spacing: 0) {
            SheetPanelHeader(title: L10n.playbackSpeed, subtitle: currentLabel, onBack: onBack)
            FrostedMenuGroupDivider()

            VStack(spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(Self.presets, id: \.self) { preset in
                        let selected = speed == preset
                        Button {
                            Haptics.shared.play(.select)
                            player.setSpeed(preset)
                        } label: {
                            Text(Self.label(for: preset))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .background(.white.opacity(selected ? 1 : 0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }

                Slider(value: Binding(
                    get: { player.settings.playbackSpeed },
                    set: { player.setSpeed(($0 * 100).rounded() / 100) }
                ), in: AppSettings.playbackSpeedRange, step: 0.05) {
                    Text(L10n.playbackSpeed)
                }
                .tint(.white)
                .accessibilityValue(currentLabel)
                .accessibilityIdentifier("playbackSpeed.slider")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)

            FrostedMenuRow(
                symbol: "arrow.counterclockwise",
                label: L10n.reset,
                value: Self.label(for: 1),
                enabled: speed != 1,
                identifier: "playbackSpeed.reset"
            ) {
                player.setSpeed(1)
            }
        }
    }
}

struct FrostedMenuGroupDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        Rectangle()
            .fill(ink.opacity(0.11))
            .frame(height: 0.5)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .accessibilityHidden(true)
    }
}

struct FrostedMenuRow: View {
    let symbol: String
    let label: String
    var labelLines: Int? = 2
    var subtitle: String?
    var value: String?
    var tint: Color?
    var valueColor: Color?
    var enabled = true
    var identifier: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle((tint ?? ink.opacity(0.90)).opacity(enabled ? 1 : 0.38))
                    .artworkInk(darkMenu: true)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(ink.opacity(enabled ? 0.92 : 0.38))
                        .artworkInk(darkMenu: true)
                        .lineLimit(labelLines)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(ink.opacity(enabled ? 0.58 : 0.30))
                            .artworkInk(darkMenu: true)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let value, !value.isEmpty {
                    Text(value)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle((valueColor ?? ink.opacity(0.62)).opacity(enabled ? 1 : 0.38))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(FrostedMenuRowButtonStyle())
        .padding(.horizontal, 8)
        .disabled(!enabled)
        .accessibilityIdentifier(identifier ?? "")
    }
}

struct FrostedMenuLoadingRow: View {
    let symbol: String
    let label: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(ink.opacity(0.45))
                .frame(width: 24)
            Text(label)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(ink.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView()
                .controlSize(.small)
                .tint(ink)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .frame(minHeight: 42)
    }
}

struct FrostedMenuRowButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ink.opacity(configuration.isPressed ? 0.12 : 0))
            )
    }
}

/// Static CoreImage pre-blurred smoked-glass backdrop locked to window coordinates so opening or
/// closing the menu fades smoothly with zero blur halo or background zoom.
private struct MenuFrostedBackdrop: View {
    let shape: RoundedRectangle
    let origin: CGPoint
    let overlayGlobalOrigin: CGPoint
    let canvasSize: CGSize
    let snapshot: BackdropSnapshot?
    let artworkImage: UIImage?
    let reduceBlur: Bool

    var body: some View {
        let veilOpacity = 0.56

        if reduceBlur {
            shape.fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.96))
        } else {
            Color.clear
                .overlay(alignment: .topLeading) {
                    Group {
                        if let snapshot {
                            Image(uiImage: snapshot.image)
                                .resizable()
                                .interpolation(.medium)
                                .frame(width: snapshot.canvasSize.width, height: snapshot.canvasSize.height)
                                .offset(
                                    x: -(origin.x + overlayGlobalOrigin.x),
                                    y: -(origin.y + overlayGlobalOrigin.y)
                                )
                        } else if let artworkImage {
                            Image(uiImage: artworkImage)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFill()
                                .frame(width: canvasSize.width, height: canvasSize.height)
                                .offset(x: -origin.x, y: -origin.y)
                                .saturation(1.3)
                                .blur(radius: 24, opaque: true)
                        } else {
                            Color(red: 0.08, green: 0.08, blue: 0.09)
                        }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                }
                .overlay {
                    shape.fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(veilOpacity))
                }
                .clipShape(shape)
        }
    }
}

private struct MenuHostWindowFinder: UIViewRepresentable {
    let onWindow: (UIWindow?) -> Void

    func makeUIView(context: Context) -> WindowProbeView {
        let view = WindowProbeView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onWindow = onWindow
        return view
    }

    func updateUIView(_ uiView: WindowProbeView, context: Context) {
        uiView.onWindow = onWindow
        if let window = uiView.window {
            DispatchQueue.main.async { onWindow(window) }
        }
    }

    final class WindowProbeView: UIView {
        var onWindow: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let current = window
            DispatchQueue.main.async { [onWindow] in onWindow?(current) }
        }
    }
}
