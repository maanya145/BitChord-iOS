import BitChordCore
import Downloads
import InnerTube
import OSLog
import PlaybackQueue
import SwiftUI

// Ports Android 1.8's held-song menu (e6937d8d, MainActivity.kt:527-531,553-557 and
// SongActionsSheet.kt:265-365): holding a song opens the system context menu carrying the rows the
// song sheet offers for it, in the sheet's order. The row's More button still opens the sheet. The
// system lifts the row, dims the page and handles Reduce Motion itself, so none of Android's own
// animation is ported.

private let heldMenuLog = Logger(subsystem: "com.music.bitchord", category: "HeldMenu")

// MARK: - The rows

/// One row of a held song's menu: the song sheet's rows minus the player-only ones (sleep timer,
/// lyrics offset, version rows, copy log), which never apply to a song held in a list.
enum SongMenuRow: Hashable {
    /// Whether the song already carries the rating, so the row says how to undo it.
    case like(liked: Bool)
    case dislike(disliked: Bool)
    case addToPlaylist
    /// Only on a playlist page the account can edit, for a row that carries its entry id.
    case removeFromPlaylist
    case download(SongMenuDownloadRow)
    case startRadio
    case playNext
    case addToQueue
    case openAlbum
    case openArtist
    case songInfo
    case share

    var label: String {
        switch self {
        case .like(let liked): return liked ? L10n.removeFromLiked : L10n.like
        case .dislike(let disliked): return disliked ? L10n.undoDislike : L10n.dislike
        case .addToPlaylist: return L10n.addToPlaylist
        case .removeFromPlaylist: return L10n.removeFromPlaylist
        case .download(let download): return download.label
        case .startRadio: return L10n.startRadio
        case .playNext: return L10n.playNext
        case .addToQueue: return L10n.addToQueue
        case .openAlbum: return L10n.openAlbum
        case .openArtist: return L10n.openArtist
        case .songInfo: return L10n.songInfo
        case .share: return L10n.share
        }
    }
}

/// The download row as the sheet's ``SongDownloadRow`` says it: the label, its glyph, and the value
/// the sheet draws at the trailing edge ("Cancel", "Retry", a percentage, "Delete").
struct SongMenuDownloadRow: Hashable {
    var label: String
    var symbol: String
    var value: String?
}

/// What the row list reads, in the sheet's own terms.
struct SongMenuInput: Equatable {
    var signedIn: Bool
    var likeStatus: LikeStatus
    /// A local file or a finished download has no YouTube identity to rate, save, fetch again or
    /// share a link for (``SongActionsSheet``'s `isOffline`).
    var isOffline: Bool
    var onEditablePlaylistPage: Bool
    var albumId: String?
    var artistId: String?
    /// The track has a YouTube id to build a share link from.
    var hasShareLink: Bool
    var download: SongMenuDownloadInput
}

struct SongMenuDownloadInput: Equatable {
    /// Nil when nothing is running for the track right now.
    var inFlight: DownloadState?
    var isDownloaded: Bool
    var waitingForWiFi: Bool
}

/// The held song's rows as data, so a test can read what a system menu draws.
enum SongMenuModel {
    static func rows(_ input: SongMenuInput) -> [SongMenuRow] {
        var rows: [SongMenuRow] = []
        if input.signedIn && !input.isOffline {
            rows.append(.like(liked: input.likeStatus == .like))
            rows.append(.dislike(disliked: input.likeStatus == .dislike))
            rows.append(.addToPlaylist)
            if input.onEditablePlaylistPage {
                rows.append(.removeFromPlaylist)
            }
        }
        if let download = downloadRow(input) {
            rows.append(.download(download))
        }
        rows += [.startRadio, .playNext, .addToQueue]
        if input.albumId != nil {
            rows.append(.openAlbum)
        }
        if input.artistId != nil {
            rows.append(.openArtist)
        }
        if input.hasShareLink && !input.isOffline {
            rows += [.songInfo, .share]
        }
        return rows
    }

    private static func downloadRow(_ input: SongMenuInput) -> SongMenuDownloadRow? {
        switch input.download.inFlight {
        case .queued:
            return SongMenuDownloadRow(label: DownloadNotice.queuedRowLabel(waitingForWiFi: input.download.waitingForWiFi),
                                       symbol: "arrow.down.circle.dotted", value: L10n.cancel)
        case .running(let fraction):
            return SongMenuDownloadRow(label: L10n.downloadNotificationTitle, symbol: "arrow.down.circle.dotted",
                                       value: fraction > 0 ? "\(Int(fraction * 100))%" : nil)
        case .failed(let reason):
            return SongMenuDownloadRow(label: reason, symbol: "exclamationmark.circle", value: L10n.retry)
        case nil:
            if input.download.isDownloaded {
                return SongMenuDownloadRow(label: L10n.savedToDownloads, symbol: AppSymbol.downloaded, value: L10n.delete)
            }
            return input.isOffline ? nil : SongMenuDownloadRow(label: L10n.download, symbol: AppSymbol.download, value: nil)
        }
    }

    /// The inputs, read as ``SongActionsSheet`` reads them for a song held in a list.
    @MainActor
    static func input(of song: Song, model: AppModel, player: PlayerController) -> SongMenuInput {
        let store = CollectionsStore.shared(for: model)
        let service = store.service
        var onEditablePlaylistPage = false
        if song.setVideoId != nil,
           let top = model.router.path(for: model.router.selectedTab).last,
           case .playlist(let browseId, _) = top,
           store.editablePlaylist(browseId) != nil {
            onEditablePlaylistPage = true
        }
        return SongMenuInput(
            signedIn: service.isSignedIn,
            likeStatus: player.likeStatus(of: song),
            isOffline: song.localUri != nil,
            onEditablePlaylistPage: onEditablePlaylistPage,
            albumId: nonEmpty(song.albumId),
            artistId: nonEmpty(song.artistId),
            hasShareLink: !song.videoId.isEmpty && DetailText.shareURL(videoId: song.videoId) != nil,
            download: SongMenuDownloadInput(
                inFlight: service.downloadState(song.videoId),
                isDownloaded: service.isDownloaded(song.videoId),
                waitingForWiFi: service.isWaitingForWiFi
            )
        )
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - The album and playlist rows

/// One row of a held album or playlist's menu: the rows ``BrowseActionsSheet`` offers when opened
/// from a card, in its order.
enum BrowseMenuRow: Hashable {
    case play
    case shuffle
    case playNext
    case addToQueue
    case downloadAll(downloading: Bool)
    case open(label: String)
    case share
    /// Pinning a playlist to the top of this device's Library. Pinned, it says Unpin.
    case pin(pinned: Bool)
    /// A text field has no place on a menu, so this opens the sheet on its rename form.
    case rename
    /// Asked a second time, in a submenu holding one destructive button, as the sheet asks in place.
    case deletePlaylist(confirmation: String)
    case deleteDownload(confirmation: String)

    var label: String {
        switch self {
        case .play: return L10n.play
        case .shuffle: return L10n.shuffle
        case .playNext: return L10n.playNext
        case .addToQueue: return L10n.addToQueue
        case .downloadAll: return L10n.downloadAll
        case .open(let label): return label
        case .share: return L10n.share
        case .pin(let pinned): return pinned ? L10n.unpin : L10n.pin
        case .rename: return L10n.rename
        case .deletePlaylist: return L10n.deletePlaylist
        case .deleteDownload: return L10n.deleteDownload
        }
    }
}

/// What the row list reads, in ``BrowseActionsSheet``'s own terms.
struct BrowseMenuInput: Equatable {
    /// A YouTube release, not a grouping of what is already on the device: only it can be
    /// downloaded or shared by link.
    var remote: Bool
    /// An album or a playlist, the two kinds with a share link.
    var isRelease: Bool
    /// A playlist, which can be pinned.
    var isPlaylist: Bool
    var isPinned: Bool
    /// The account made it, so it can be renamed and deleted. False until the answer is in.
    var ownedByAccount: Bool
    /// A playlist kept on this device (a Spotify import saved signed out): the listener's to
    /// download, rename and delete, signed in or out, as in the sheet.
    var onDevice = false
    var isDownloadedWhole: Bool
    var isDownloading: Bool
    var title: String
    var openLabel: String
}

/// A held album or playlist's rows as data, so a test can read what a system menu draws.
enum BrowseMenuModel {
    static func rows(_ input: BrowseMenuInput) -> [BrowseMenuRow] {
        var rows: [BrowseMenuRow] = [.play, .shuffle, .playNext, .addToQueue]
        if input.remote || input.onDevice {
            rows.append(.downloadAll(downloading: input.isDownloading))
        }
        rows.append(.open(label: input.openLabel))
        if input.remote && input.isRelease {
            rows.append(.share)
        }
        if input.isPlaylist {
            rows.append(.pin(pinned: input.isPinned))
        }
        if input.ownedByAccount || input.onDevice {
            rows += [.rename, .deletePlaylist(confirmation: L10n.deletePlaylistConfirmation(input.title))]
        }
        if input.isDownloadedWhole {
            rows.append(.deleteDownload(confirmation: L10n.deleteDownloadConfirmation(input.title)))
        }
        return rows
    }

    /// The inputs, read as ``BrowseActionsSheet`` reads them for a card.
    @MainActor
    static func input(of item: BrowseItem, model: AppModel) -> BrowseMenuInput {
        let store = CollectionsStore.shared(for: model)
        let service = store.service
        return BrowseMenuInput(
            remote: !LocalBrowseID.isLocal(item.browseId),
            isRelease: item.type == .album || item.type == .playlist,
            isPlaylist: item.type == .playlist,
            isPinned: model.settings.pinnedPlaylists.contains(item.browseId),
            ownedByAccount: service.isSignedIn && store.editablePlaylist(item.browseId) != nil,
            onDevice: store.devicePlaylists.playlists.contains { $0.browseId == item.browseId },
            isDownloadedWhole: service.downloadRecordId(for: item.browseId) != nil,
            isDownloading: service.releaseIsDownloading(item.browseId),
            title: item.title,
            openLabel: DetailText.openLabel(of: item.type)
        )
    }
}

/// Which menu a held shelf card opens (MainActivity's `onBrowseLongPress`): a song card the song
/// menu, an album or playlist card the release menu. An artist is a selection of work rather than
/// a running order, and the Offline backup folder has nothing to play, so neither opens one.
enum HeldMenu: Equatable {
    case song(Song)
    case browse(BrowseItem)

    static func of(_ card: ShelfItem) -> HeldMenu? {
        if let videoId = card.videoId, !videoId.isEmpty {
            return .song(Song(videoId: videoId, title: card.title, artist: InnerTubeParser.artistFromSubtitle(card.subtitle),
                              thumbnailUrl: card.thumbnailUrl))
        }
        guard let item = card.asBrowseItem(), item.type != .artist, item.browseId != LocalBrowseID.offlineBackup else { return nil }
        return .browse(item)
    }
}

// MARK: - The system menu

extension View {
    /// Holding the card opens the menu ``HeldMenu/of(_:)`` picks for it, or nothing.
    @ViewBuilder
    func shelfCardContextMenu(_ card: ShelfItem) -> some View {
        switch HeldMenu.of(card) {
        case .song(let song): songContextMenu(song)
        case .browse(let item): browseContextMenu(item)
        case nil: self
        }
    }

    /// Holding the view opens `item`'s actions as a system context menu, with the release as a
    /// small card above it.
    func browseContextMenu(_ item: BrowseItem) -> some View {
        modifier(BrowseContextMenuModifier(item: item))
    }

    /// Holding the view opens `song`'s actions as a system context menu, with the song as a small
    /// card above it. Never the row itself as the preview: the system shrinks a preview to
    /// fit beside the menu, which on an iPad turned a full-width row into a thin blank bar.
    func songContextMenu(_ song: Song) -> some View {
        modifier(SongContextMenuModifier(song: song))
    }
}

private struct SongContextMenuModifier: ViewModifier {
    let song: Song

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ForEach(SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: player)), id: \.self) { row in
                    button(for: row)
                }
            } preview: {
                // The card is drawn each time the menu opens, so it is where the menu learns it
                // opened: the sheet refreshes the rating as it opens, and so does the menu.
                HeldItemCard(HeldItemCardContent(song: song))
                    .task { await refreshRating() }
            }
    }

    /// The rating alone, kept by song. Not `loadSongMenu`: that also replaces the one menu the
    /// song sheet reads, and nothing ends this fetch when the held menu closes.
    private func refreshRating() async {
        heldMenuLog.notice("held menu opened: refreshing the rating of \(song.videoId, privacy: .public)")
        if store.service.isSignedIn, let menu = try? await store.service.songMenu(videoId: song.videoId) {
            store.likeState.rememberStated(menu.likeStatus, for: song.videoId)
        }
        let status = String(describing: player.likeStatus(of: song))
        heldMenuLog.notice("held menu rating answered for \(song.videoId, privacy: .public): \(status, privacy: .public)")
    }

    @ViewBuilder
    private func button(for row: SongMenuRow) -> some View {
        switch row {
        case .like(let liked):
            Button {
                let status = player.likeStatus(of: song)
                Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                let next = player.toggleLike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            } label: { Label(row.label, systemImage: liked ? AppSymbol.heartFilled : AppSymbol.heart) }
        case .dislike(let disliked):
            Button {
                let status = player.likeStatus(of: song)
                Haptics.shared.play(disliked ? .toggleOff : .toggleOn)
                // Disliking the song that is playing skips it (the player's DislikeSkipPolicy).
                let next = player.toggleDislike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            } label: { Label(row.label, systemImage: disliked ? AppSymbol.dislikeFilled : AppSymbol.dislike) }
        case .addToPlaylist:
            Button { model.router.present(.playlistPicker([song])) } label: { Label(row.label, systemImage: AppSymbol.playlistAdd) }
        case .removeFromPlaylist:
            Button {
                guard let top = model.router.path(for: model.router.selectedTab).last,
                      case .playlist(let browseId, _) = top else { return }
                Task { await store.removeFromPlaylist(browseId, song: song) }
            } label: { Label(row.label, systemImage: "text.badge.minus") }
        case .download(let download):
            Button { performDownload() } label: {
                Label(row.label, systemImage: download.symbol)
                if let value = download.value {
                    Text(value)
                }
            }
        case .startRadio:
            Button { Task { await player.startRadio(from: song) } } label: { Label(row.label, systemImage: AppSymbol.radio) }
        case .playNext:
            Button { _ = player.playNext([song]) } label: { Label(row.label, systemImage: AppSymbol.playNext) }
        case .addToQueue:
            Button { _ = player.addToQueue([song]) } label: { Label(row.label, systemImage: AppSymbol.addToQueue) }
        case .openAlbum:
            if let albumId = SongMenuModel.nonEmpty(song.albumId) {
                Button {
                    // The track's cover stands in for the album's until the page loads its own.
                    model.router.open(.album(browseId: albumId, seed: BrowseItem(
                        browseId: albumId, title: song.albumName ?? song.title, subtitle: song.artist,
                        thumbnailUrl: song.thumbnailUrl, type: .album)))
                } label: { Label(row.label, systemImage: AppSymbol.album) }
            }
        case .openArtist:
            if let artistId = SongMenuModel.nonEmpty(song.artistId) {
                Button {
                    // Never the track's cover for an artist: that page loads its own picture.
                    model.router.open(.artist(browseId: artistId, seed: BrowseItem(
                        browseId: artistId, title: song.artist, subtitle: L10n.artist,
                        thumbnailUrl: nil, type: .artist)))
                } label: { Label(row.label, systemImage: "person") }
            }
        case .songInfo:
            Button { model.router.present(.songInfo(song)) } label: { Label(row.label, systemImage: "info.circle") }
        case .share:
            if let url = DetailText.shareURL(videoId: song.videoId) {
                ShareLink(item: url, subject: Text(song.title)) {
                    Label(row.label, systemImage: AppSymbol.share)
                }
            }
        }
    }

    /// The sheet's ``SongDownloadRow`` taps: start, cancel, retry or delete.
    private func performDownload() {
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued, .running:
            service.cancelDownload(song.videoId)
        case .failed:
            store.download(song)
        case nil:
            if service.isDownloaded(song.videoId) {
                service.deleteDownload(song.videoId)
            } else {
                store.download(song)
            }
        }
    }
}

private struct BrowseContextMenuModifier: ViewModifier {
    let item: BrowseItem

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @State private var renaming = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ForEach(BrowseMenuModel.rows(BrowseMenuModel.input(of: item, model: model)), id: \.self) { row in
                    button(for: row)
                }
            } preview: {
                // Drawn each time the menu opens: who owns the playlist is asked here, as the sheet
                // asks when it opens, and Rename and Delete join the menu when the answer lands.
                HeldItemCard(HeldItemCardContent(item: item))
                    .task {
                        await store.loadPlaylistsIfNeeded()
                        await store.resolvePlaylistOwnership(item.browseId)
                        heldMenuLog.notice("held menu opened on \(item.browseId, privacy: .public): owned \(store.editablePlaylist(item.browseId) != nil, privacy: .public)")
                    }
            }
            .sheet(isPresented: $renaming) {
                BrowseActionsSheet(item: item, renaming: true)
                    .presentationDetents([.medium, .large])
                    .preferredColorScheme(model.settings.themeMode.colorScheme)
            }
    }

    @ViewBuilder
    private func button(for row: BrowseMenuRow) -> some View {
        switch row {
        case .play:
            Button { act { player.play($0, startAt: 0, source: source) } } label: { Label(row.label, systemImage: AppSymbol.play) }
        case .shuffle:
            Button { act { player.shufflePlay($0, source: source) } } label: { Label(row.label, systemImage: AppSymbol.shuffle) }
        case .playNext:
            Button { act { player.playNext($0) } } label: { Label(row.label, systemImage: AppSymbol.playNext) }
        case .addToQueue:
            Button { act { player.addToQueue($0) } } label: { Label(row.label, systemImage: AppSymbol.addToQueue) }
        case .downloadAll(let downloading):
            Button { act { store.downloadAll($0, item: item) } } label: {
                Label(row.label, systemImage: downloading ? AppSymbol.clock : AppSymbol.download)
                if downloading {
                    Text(L10n.downloading)
                }
            }
        case .open:
            Button { model.router.open(AppRoute.item(item)) } label: { Label(row.label, systemImage: AppSymbol.chevronRight) }
        case .share:
            if let url = DetailText.shareURL(browseId: item.browseId, type: item.type) {
                ShareLink(item: url, subject: Text(item.title)) {
                    Label(row.label, systemImage: AppSymbol.share)
                }
            }
        case .pin(let pinned):
            Button {
                // Past the cap a pin is refused rather than evicting one made on purpose.
                if !model.settings.togglePinnedPlaylist(item.browseId) && !pinned {
                    player.notice = QueueNotice(message: L10n.pinnedPlaylistLimit(AppSettings.maxPinnedPlaylists), symbol: AppSymbol.pin)
                }
            } label: { Label(row.label, systemImage: pinned ? "pin.slash" : AppSymbol.pin) }
        case .rename:
            Button { renaming = true } label: { Label(row.label, systemImage: "pencil") }
        case .deletePlaylist(let confirmation):
            Menu {
                Button(role: .destructive) {
                    if store.devicePlaylists.playlists.contains(where: { $0.browseId == item.browseId }) {
                        store.deleteDevicePlaylist(item.browseId)
                    } else if let playlist = store.editablePlaylist(item.browseId) {
                        Task { await store.deletePlaylist(playlist) }
                    }
                } label: { Label(confirmation, systemImage: "trash.fill") }
            } label: { Label(row.label, systemImage: "trash") }
        case .deleteDownload(let confirmation):
            Menu {
                Button(role: .destructive) {
                    guard let id = store.service.downloadRecordId(for: item.browseId) else { return }
                    store.service.deleteDownloadedCollection(id)
                } label: { Label(confirmation, systemImage: "trash.fill") }
            } label: { Label(row.label, systemImage: "trash") }
        }
    }

    private var source: QueueSource {
        QueueSource(title: item.title, type: .browse, id: item.browseId)
    }

    /// Hands `action` the release's tracks, fetched first: a card knows none of them.
    private func act(_ action: @escaping ([Song]) -> Void) {
        Task {
            switch await store.songs(for: item, known: []) {
            case .success(let tracks): action(tracks)
            case .failure(let error): store.notify(error.text, AppSymbol.error)
            }
        }
    }
}
