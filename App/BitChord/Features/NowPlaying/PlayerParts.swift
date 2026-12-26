import BitChordCore
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import SwiftUI
import UIKit

// The pieces both layouts of the player share: the "Playing from" strip, the credits with the like
// and menu discs, the menu itself, and the deck of controls under the artwork.

// MARK: - Caption

extension PlaybackOrigin {
    /// "Played by …", "Playing … Radio", "Playing from …".
    var caption: String {
        switch self {
        case .playedBy(let name): return L10n.playedBy(name)
        case .radio(let name): return L10n.playingRadio(name)
        case .playingFrom(let name): return L10n.playingFrom(name)
        }
    }
}

/// Both layouts hide only the fill so the Close button keeps its size and tap target.
struct PlayerHandle: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Capsule()
            .fill(settings.hidePlayerHandle ? Color.clear : Color.white.opacity(0.7))
            .frame(width: 38, height: 5)
    }
}

/// The grab handle and the playback source caption below it.
struct PlayerTopStrip: View {
    var caption: String?
    var captionVisible = true
    var onCaption: () -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Button(action: onClose) {
                PlayerHandle()
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .frame(width: 88, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            if let caption, captionVisible {
                Button(action: onCaption) {
                    Text(caption)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                        .padding(.horizontal, NowPlayingLayout.gutter)
                }
                .buttonStyle(.plain)
                .padding(.top, 15)
                .transition(.opacity)
                .accessibilityIdentifier("nowPlaying.playingFrom")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34, alignment: .top)
    }
}

/// Where the "Playing from" caption leads, in both layouts (NowPlayingScreen.kt's
/// `openPlaybackOrigin`): the party for a track someone else queued, the queue itself for a
/// queue-built session, otherwise back to the album or playlist the session started from.
@MainActor
enum PlayerPlaybackOrigin {
    static func open(song: Song, player: PlayerController, router: AppRouter, model: NowPlayingModel) {
        Haptics.shared.play(.tap)
        if case .playedBy = player.playingFrom {
            router.nowPlaying.close()
            router.open(.listenTogether)
        } else if song.playbackSourceType == .queue {
            withAnimation(NowPlayingMotion.collapse) { model.panes.openQueue() }
        } else if let source = player.playingFromSource {
            router.openPlaybackSource(source)
        }
    }
}

// MARK: - Credits

/// Title and artists, the heart, and the menu. The title opens the album and each artist opens their page
/// when YouTube gave ids for them. Liking is about this song, so it sits by the credits; guests
/// get nothing to tap, and neither does a local file, which has no YouTube identity to rate.
struct PlayerCredits: View {
    let song: Song
    let model: NowPlayingModel
    /// The collapsed header over the lyrics or the queue: smaller, and it doesn't crawl.
    var compact = false

    @Environment(\.playerControlScale) private var controlScale
    @ScaledMetric(relativeTo: .title3) private var creditSize: CGFloat = 20
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @State private var titleOverflowing = false
    @State private var pendingArtist: String?

    var body: some View {
        let creditFont: Font = controlScale > 1 ? .system(size: creditSize * controlScale) : .title3
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: compact ? 0 : 1) {
                HStack(spacing: 6) {
                    PlayerMarqueeText(text: song.title, font: AppTheme.Typeface.styled(compact ? .headline : creditFont, compact ? .semibold : .bold), enabled: !compact,
                                onOverflowChange: { titleOverflowing = $0 })
                        .accessibilityIdentifier("nowPlaying.title")
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { open(song.albumId) }
                .accessibilityAddTraits(song.albumId == nil ? [] : .isLink)
                PlayerMarqueeText(
                    text: song.artist, font: AppTheme.Typeface.styled(compact ? .subheadline : creditFont, .medium),
                    color: .white.opacity(0.55), enabled: !compact,
                    startDelay: titleOverflowing ? PlayerMarqueeText.artistStagger : 0,
                    credits: PlayerArtistSegment.line(for: song), onArtist: openArtist
                )
                .task(id: pendingArtist) {
                    guard let name = pendingArtist else { return }
                    await resolveArtist(named: name)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .artworkInk()
            .id("\(song.title)\u{1F}\(song.artist)")
            .onChange(of: song.videoId) { _, _ in pendingArtist = nil }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: "\(song.title)\u{1F}\(song.artist)")
            if LocalPlaylistStore.isDeviceSong(song) || (app.accounts.isSignedIn && song.localUri == nil) {
                let liked = player.likeStatus(of: song) == .like
                Button {
                    Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                    player.toggleLike(song)
                } label: {
                    PlayerCircleGlyph(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart, active: liked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? L10n.removeFromLiked : L10n.like)
                .accessibilityIdentifier("nowPlaying.like")
            }
            PlayerMenuButton(model: model)
        }
        .frame(height: compact ? NowPlayingLayout.thumbSize : NowPlayingLayout.headerHeight * controlScale)
    }

    private func openArtist(_ artist: ArtistCredit.Reference) {
        Haptics.shared.play(.tap)
        if let id = artist.browseId, !id.isEmpty {
            pendingArtist = nil
            let seed = BrowseItem(browseId: id, title: artist.name, subtitle: L10n.artist, thumbnailUrl: nil, type: .artist)
            router.nowPlaying.close()
            router.open(.artist(browseId: id, seed: seed))
        } else {
            pendingArtist = artist.name
        }
    }

    /// A fuzzy search hit can be another artist entirely. Only accept the credited name.
    private func resolveArtist(named name: String) async {
        defer { if !Task.isCancelled && pendingArtist == name { pendingArtist = nil } }
        do {
            let results = try await app.repository.search(query: name, filter: .artists)
            guard !Task.isCancelled, router.nowPlaying.isPresented, player.currentSong?.videoId == song.videoId else { return }
            for case .browse(let artist) in results where artist.type == .artist && !artist.browseId.isEmpty {
                if artist.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame {
                    router.nowPlaying.close()
                    router.open(.item(artist))
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            DebugLog.w("PlayerCredits", "Artist page lookup failed", error: error)
        }
        guard router.nowPlaying.isPresented, player.currentSong?.videoId == song.videoId else { return }
        player.notice = QueueNotice(message: L10n.couldntFind(name), symbol: nil)
    }

    private func open(_ browseId: String?) {
        guard let browseId, !browseId.isEmpty else { return }
        Haptics.shared.play(.tap)
        router.nowPlaying.close()
        router.open(AppRoute.browse(browseId))
    }
}

// MARK: - Menu

/// What the disc beside the credits is, and what pressing it does (Android's `CircleGlyph` in
/// NowPlayingScreen.kt, commit 89912638).
///
/// While the lyrics are up the menu glyph becomes the share entry: the same pick mode a long press
/// on a line opens, only on a player whose panel actually has lines to pick. While picking it
/// becomes the way back out — the bar below already holds Share. The revert cue keeps the glyph it
/// always had, because it is about the recording that is playing rather than about the page.
struct PlayerMenuEntry: Equatable {
    enum Action: Equatable {
        /// The song's menu, the disc's usual job.
        case menu
        /// Enter the pick mode with nothing chosen: the header names no line.
        case startPick
        /// Leave the pick mode.
        case cancelPick
    }

    var action: Action
    /// What the disc draws.
    var symbol: String
    /// What VoiceOver reads, and what the glyph means.
    var label: String
    /// The press that goes with it. Android gives the share glyph `Select` and the menu `Tap`.
    var haptic: Haptic

    static func entry(showsRevertCue: Bool, lyricsShareVisible: Bool, picking: Bool) -> PlayerMenuEntry {
        if showsRevertCue {
            return PlayerMenuEntry(action: .menu, symbol: "arrow.uturn.backward", label: L10n.more, haptic: .tap)
        }
        guard lyricsShareVisible else {
            return PlayerMenuEntry(action: .menu, symbol: AppSymbol.more, label: L10n.more, haptic: .tap)
        }
        if picking {
            return PlayerMenuEntry(action: .cancelPick, symbol: "xmark", label: L10n.cancel, haptic: .select)
        }
        return PlayerMenuEntry(action: .startPick, symbol: AppSymbol.share, label: L10n.share, haptic: .select)
    }
}

/// The disc beside the credits: opens the song's menu with the player's own rows in it (which
/// recording is playing, the sleep timer, the lyrics offset), as MainActivity's `onOpenMenu` does
/// with `menuFromPlayer` — and, while the lyrics are up, the way into and out of the pick mode.
struct PlayerMenuButton: View {
    let model: NowPlayingModel
    @Environment(LyricsShareController.self) private var share: LyricsShareController?

    /// Android's `lyricsShareGlyphVisible`: the page has to be the lyrics, there has to be a card
    /// to make here, and the panel has to hold something to pick.
    private var lyricsShareVisible: Bool {
        guard share != nil else { return false }
        return model.panes.lyricsOpen && model.lyrics.allowsExport && !(model.lyrics.lines?.isEmpty ?? true)
    }

    private var entry: PlayerMenuEntry {
        PlayerMenuEntry.entry(showsRevertCue: model.showsRevertCue,
                              lyricsShareVisible: lyricsShareVisible,
                              picking: share?.picking ?? false)
    }

    var body: some View {
        let entry = self.entry
        Button {
            Haptics.shared.play(entry.haptic)
            switch entry.action {
            case .menu: model.sheet = .songActions
            case .startPick: share?.beginPicking()
            case .cancelPick: share?.cancel()
            }
        } label: {
            PlayerCircleGlyph(symbol: entry.symbol)
        }
        .buttonStyle(.plain)
        // The identifier stays the same handle for the disc wherever it leads; the label is what
        // says which of the three it is.
        .accessibilityLabel(entry.label)
        .accessibilityIdentifier("nowPlaying.more")
    }
}

// MARK: - Deck

/// The controls pinned to the foot of the player: the scrubber, the transport, the volume, and the
/// lyrics / output / queue row with the output name under it. Measured at its natural height, so
/// the controls sit in the same place on every screen and the artwork gets what's left.
struct PlayerDeck: View {
    let song: Song
    let model: NowPlayingModel
    /// Spare height a tall screen spends around the transport rather than as a hole.
    var spread: CGFloat = 0
    var wideArtwork = false
    private var actionGap: CGFloat { wideArtwork && showsActions ? spread / 4 : 0 }
    var showsActions = true
    var compact = false

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(spacing: 0) {
            if let restriction = player.playbackRestriction {
                Label(restriction, systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("nowPlaying.restriction")
            } else if model.panes.lyricsOpen {
                PlayerLyricsStatus(session: model.lyrics) { model.sheet = .lyricsProvider }
            } else {
                PlayerLyricStrip(session: model.lyrics) {
                    withAnimation(NowPlayingMotion.collapse) { model.panes.openLyrics() }
                }
            }
            PlayerScrubberView(scrub: model.scrub, loading: player.isSwappingVersion, badge: PlayerQuality.badge(player: player, app: app),
                               onMixing: { model.sheet = .mix })
            Spacer().frame(height: (compact ? 0 : 8) + (spread - actionGap) / 2)
            PlayerTransport(compact: compact)
            Spacer().frame(height: (compact ? 0 : 12) + (spread - actionGap) / 2)
            if settings.hideVolumeBar {
                // The slot keeps its footprint: a display preference shouldn't move the controls.
                Color.clear.frame(height: 32)
            } else {
                PlayerVolumeRow { model.volumeDragging = $0 }
            }
            if showsActions {
                Spacer().frame(height: 6 + actionGap)
                PlayerActions(song: song, model: model)
            }
        }
    }
}

/// The transport, reading the playhead in a scope of its own: back is lit once the track is far
/// enough in to restart, and that check ticks with the position inside a zero-size probe view.
struct PlayerTransport: View {
    var compact = false

    @Environment(PlayerController.self) private var player
    @State private var restartPosition: TimeInterval = 0

    var body: some View {
        let locked = player.controlsLocked
        PlayerTransportRow(
            isPlaying: player.playWhenReady,
            isLoading: player.pipelineStatus == .resolving || player.isSwappingVersion,
            previousEnabled: PlayerTransportState.previousEnabled(
                controlsLocked: locked, hasPrevious: player.hasPrevious, position: restartPosition
            ),
            nextEnabled: PlayerTransportState.nextEnabled(controlsLocked: locked, hasNext: player.hasNext),
            compact: compact,
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        )
        .background {
            TransportPositionProbe(player: player, restartPosition: $restartPosition)
        }
    }
}

private struct TransportPositionProbe: View {
    let player: PlayerController
    @Binding var restartPosition: TimeInterval

    var body: some View {
        // Sample only when crossing the restart threshold so the row never observes the clock.
        let position = player.position
        let restart = PlayerTransportState.previousEnabled(controlsLocked: false, hasPrevious: false, position: position)
        Color.clear
            .onChange(of: restart, initial: true) { _, value in
                restartPosition = value ? position : 0
            }
            .accessibilityHidden(true)
    }
}

/// The lyrics / output / queue row and the output name under it.
struct PlayerActions: View {
    let song: Song
    let model: NowPlayingModel

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router

    var body: some View {
        let output = AudioOutputStatus.shared.current
        let accountName = app.accounts.activeProfile?.name
        VStack(spacing: 12) {
            PlayerActionRow(
                panes: model.panes,
                shuffleEnabled: player.shuffleEnabled,
                repeatMode: player.repeatMode,
                autoplayEnabled: player.isAutoplayEnabled,
                party: model.party,
                onToggleLyrics: { withAnimation(NowPlayingMotion.collapse) { model.panes.toggleLyrics() } },
                onToggleQueue: { withAnimation(NowPlayingMotion.collapse) { model.panes.toggleQueue() } },
                onToggleShuffle: { player.toggleShuffle() },
                onCycleRepeat: { player.cycleRepeatMode() },
                onToggleAutoplay: { player.toggleAutoplay() },
                onOpenOutput: { model.sheet = .output },
                onParty: openListenTogether,
                controlsLocked: player.controlsLocked
            )
            PlayerOutputCaption(
                outputName: PlayerOutputLabel.activeName(
                    of: output.outputs,
                    accountName: accountName,
                    idiom: UIDevice.current.userInterfaceIdiom
                ),
                party: model.party,
                shines: PlaybackQualityBadge.outputCaptionShines(
                    stats: PlayerQuality.snapshot(player: player),
                    output: output,
                    inParty: model.party.inParty
                ),
                action: { if model.party.inParty { openListenTogether() } else { model.sheet = .output } }
            )
        }
    }

    private func openListenTogether() {
        router.nowPlaying.close()
        router.open(.listenTogether)
    }
}

// MARK: - Quality

@MainActor
enum PlayerQuality {
    static func snapshot(player: PlayerController) -> NerdStats.Snapshot? {
        PlayerNerdStatsText.snapshot(
            stats: player.stats,
            stream: player.currentStream,
            itemID: playingItemID(player),
            sourceOnDisk: player.sourceOnDisk
        )
    }

    /// The id the engine plays the current row under, rendition tag included: a quality upgrade
    /// reopens the row as `<id>#<tag>`, and the stats measured on that copy are the ones to show.
    static func playingItemID(_ player: PlayerController) -> String? {
        player.currentSong.map(player.sources.engineItemID(for:))
    }

    /// Whether any configured source above YouTube is currently enabled under the playback ceiling.
    static func hasUpgradeSources(app: AppModel) -> Bool {
        // Read the observable config list so SwiftUI updates when sources are toggled or reordered.
        _ = app.sourceRegistry.configs
        return app.sourceResolver.canSubstituteForYouTube(app.qualityCeiling.currentRequest)
    }

    /// Whether an initial load of the current track can still be substituted or upgraded by a
    /// higher-ranked source.
    static func canUpgrade(player: PlayerController, app: AppModel) -> Bool {
        guard let song = player.currentSong,
              !song.isVideo,
              song.localUri == nil,
              PlaybackSourceFactory.localFileURL(of: song) == nil,
              player.sources.savedFile(song) == nil,
              player.sources.networkSource(song) == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !OriginalVersion.shared.isPinned(song.videoId),
              !player.sources.streamChoice.substitutesRefused(for: song.videoId) else {
            return false
        }
        return hasUpgradeSources(app: app)
    }

    /// Both players use the same measured quality. Only the full player shows pending upgrades.
    static func badge(player: PlayerController, app: AppModel) -> PlaybackQualityBadge? {
        guard let song = player.currentSong, player.playbackRestriction == nil else { return nil }
        let stats = snapshot(player: player)
        let ceiling = app.qualityCeiling.effectiveQuality
        // Seeking a measured stream or opening a cached copy is not an upgrade search.
        let initialLoad = stats == nil && player.isBuffering && !player.sources.playingFromCache(for: song.videoId)
        let badge = PlaybackQualityBadge.resolve(
            isLoading: initialLoad,
            stillRacing: player.qualityUpgrade?.isUpgrading == true || NerdStats.shared.isRacing(song.videoId),
            effectiveQuality: ceiling,
            stats: stats,
            canUpgrade: initialLoad && ceiling == .lossless && canUpgrade(player: player, app: app)
        )
        switch badge {
        case .dataSaver, .mediumQuality: return nil
        default: return badge
        }
    }
}

enum NowPlayingMotion {
    /// The sleeve collapsing into the header and back: one 420 ms curve for both panels.
    static let collapseDuration = 0.42
    static let collapse = Animation.timingCurve(0.4, 0, 0.2, 1, duration: collapseDuration)
}
