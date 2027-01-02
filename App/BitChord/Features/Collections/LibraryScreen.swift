import BitChordCore
import Downloads
import InnerTube
import Replay
import SwiftUI

/// The Library tab (ports ui/screens/LibraryScreen.kt, placed the way MainActivity.kt places it).
///
/// Top to bottom, as on Android: the page title; Replay — its headline cards once there is
/// listening to show, a single banner before that; the Spotify link while signed in to Spotify; the On device shelf (Downloads, Local music,
/// WebDAV, SMB, then every playlist downloaded whole, then every one kept on this device); and
/// then, signed out, Playlists (Import Spotify and the playlists kept on this device) above the
/// sign-in prompt — or, signed in, the account's shelves: Playlists (always drawn, with the New playlist and Import Spotify tiles,
/// pinned playlists first — Liked Music is one of its cards), Albums, Artists, Subscriptions… Each
/// row stops at five cards with "Show all" opening the rest as a grid. Holding a card opens its
/// menu; pull to refresh fetches the feed again. The History button, the download manager and the
/// account photo are the shared top bar's (Features/Account).
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var importingSpotify = false
    @State private var query = ""

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    filteredLibrary
                } else {
                    library
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: L10n.searchLibraryHint)
        .collectionsListBottomInset()
        .navigationTitle(L10n.library)
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            async let replay: Void = store.loadReplay()
            if store.service.isSignedIn { await store.refreshLibrary() }
            await replay
        }
        .task(id: store.service.listenerKey) {
            await store.loadLibraryIfNeeded()
            await store.libraryShown()
        }
        .task { await store.loadReplay() }
        #if DEBUG
        .task {
            if AccountDebugLaunch.take(.spotifyImport) != nil { importingSpotify = true }
        }
        #endif
        .sheet(isPresented: $importingSpotify) {
            SpotifyImportSheet().inAppLayoutDirection()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.library")
    }

    @ViewBuilder
    private var library: some View {
        let store = store
        ReplayEntry(cards: store.replayCards, holder: store.service.accountName,
                    memberSince: store.replayMemberSince) { _ in
            // Android opens Replay at the tapped card's chart (the banner: the intro). The
            // shell's route carries no landing page yet — requested change in the
            // Collections report: `.replay(landing: page)`.
            model.router.open(.replay)
        }
        if let spotify = LibraryShelves.spotifyLink(settings: settings) {
            LibraryLinkRow(item: spotify, logo: "SpotifyLogo") { open(spotify) }
        }
        let onDevice = LibraryShelves.onDevice(settings: settings, downloadedPlaylists: store.service.downloadedPlaylists,
                                               devicePlaylists: store.devicePlaylists.playlists)
        LibraryGridShelf(shelf: onDevice, onOpen: open) {
            showAll(onDevice)
        }
        if !store.service.isSignedIn {
            // As LibraryScreen.kt, the Playlists shelf still leads. Unlike Android it holds
            // the playlists an import saved on this device: the On device row's five fixed
            // tiles leave them no room. Its Show all lists them alone.
            playlistShelf(HomeShelf(title: YTMusicRepository.playlistsShelfTitle,
                                    items: LibraryShelves.cards(store.devicePlaylists.playlists)),
                          pinned: [])
            MessageState(message: L10n.librarySignInDescription, actionLabel: L10n.signIn) {
                model.router.present(.googleSignIn)
            }
        } else {
            switch store.library {
            case .loading:
                ForEach(0..<3, id: \.self) { _ in ShelfSkeleton().padding(.bottom, 26) }
            case .error(let message):
                MessageState(message: message, actionLabel: L10n.retry) {
                    Task { await store.loadLibrary() }
                }
            case .success(let page):
                accountShelves(page)
            }
        }
        if !store.service.localPlaylists.isEmpty {
            let imported = LibraryShelves.localPlaylists(store.service.localPlaylists)
            LibraryGridShelf(shelf: imported, onOpen: open) { showAll(imported) }
        }
    }

    @ViewBuilder
    private var filteredLibrary: some View {
        let local = LibraryShelves.onDevice(settings: settings, downloadedPlaylists: store.service.downloadedPlaylists,
                                            devicePlaylists: store.devicePlaylists.playlists)
        let account = store.library.value?.shelves.flatMap(\.items) ?? []
        let imported = LibraryShelves.localPlaylists(store.service.localPlaylists).items
        var seen = Set<ShelfItem>()
        let terms = query.split(whereSeparator: \.isWhitespace)
        let results = (local.items + imported + account).filter { item in
            terms.allSatisfy { term in
                item.title.localizedStandardContains(String(term)) || item.subtitle.localizedStandardContains(String(term))
            } && seen.insert(item).inserted
        }
        if store.service.isSignedIn {
            switch store.library {
            case .error(let message):
                MessageState(message: message, actionLabel: L10n.retry) {
                    Task { await store.loadLibrary() }
                }
            case .loading: ProgressView()
            case .success: EmptyView()
            }
        }
        if results.isEmpty && (!store.service.isSignedIn || store.library.value != nil) {
            Text(L10n.searchLibraryNoResults(query))
                .foregroundStyle(.secondary)
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 16)
        } else if !results.isEmpty {
            let playing = PlayingMatch.shelf(results, current: model.player.currentSong)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: CollectionsMetrics.gridSpacing)], spacing: 20) {
                ForEach(Array(results.enumerated()), id: \.offset) { index, item in
                    LibraryShelfCard(item: item, isCurrent: playing.contains(index), width: nil,
                                     isPinned: item.browseId.map(settings.pinnedPlaylists.contains) ?? false)
                        .onTapGesture { open(item) }
                        .shelfCardContextMenu(item)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("libraryCard")
                }
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
        }
    }

    @ViewBuilder
    private func accountShelves(_ page: LibraryPage) -> some View {
        let pinned = settings.pinnedPlaylists
        let playlistsTitle = YTMusicRepository.playlistsShelfTitle
        // A fresh account has no Playlists shelf at all — and is the one most in need of the tile
        // that makes one, so the row is drawn either way.
        if !page.shelves.contains(where: { $0.title == playlistsTitle }) {
            let empty = HomeShelf(title: playlistsTitle, items: [])
            playlistShelf(empty, pinned: pinned)
        }
        ForEach(Array(page.shelves.enumerated()), id: \.element.title) { _, shelf in
            if shelf.title == playlistsTitle {
                playlistShelf(shelf.pinnedFirst(pinned), pinned: pinned)
            } else {
                LibraryGridShelf(shelf: shelf, onOpen: open) { showAll(shelf) }
            }
        }
    }

    /// The one shelf that can be written to: the tiles that create a playlist lead it while it is
    /// empty and follow its playlists once it has some (Android's PlaylistShelf). Signed out only
    /// Import Spotify is drawn, always first: Android's New playlist makes nothing then.
    private func playlistShelf(_ shelf: HomeShelf, pinned: [String]) -> some View {
        LibraryGridShelf(shelf: shelf, pinned: pinned, onOpen: open,
                         cardsPlacement: store.service.isSignedIn ? PlaylistShelfCards.placement(in: shelf) : .leading, cards: {
            HStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                if store.service.isSignedIn {
                    NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic) {
                        model.router.present(.playlistPicker([]))
                    }
                }
                NewShelfCard(label: L10n.importSpotify, subtitle: L10n.importSpotifySubtitle, symbol: AppSymbol.download,
                             logo: "SpotifyLogo", identifier: "library.importSpotifyCard") {
                    importingSpotify = true
                }
            }
        }, onShowAll: { showAll(shelf) })
    }

    private func open(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem() else { return }
        model.router.open(AppRoute.browse(browse.browseId, seed: browse))
    }

    private func showAll(_ shelf: HomeShelf) {
        model.router.open(.libraryShowAll(browseId: LibraryShelves.key(for: shelf), title: localizedLibraryShelfTitle(shelf.title)))
    }
}

/// Where the Library's shelves come from, shared with the "Show all" page.
enum LibraryShelves {
    /// "Show all" keys for the Library's own shelves; anything else a Show all page is handed is a
    /// real browse id (a Home shelf's "more").
    static let keyPrefix = "library:shelf:"

    static func key(for shelf: HomeShelf) -> String { keyPrefix + shelf.title }

    /// Whether a Show all page takes the Library's sort. On device leads with its fixed tiles, and a
    /// Home shelf's page is in the feed's order.
    static func isSortable(_ browseId: String) -> Bool {
        browseId.hasPrefix(keyPrefix) && browseId != keyPrefix + L10n.onDevice
    }

    /// The link that opens the connected Spotify account (LibraryPhoneParts.kt's
    /// SPOTIFY_BROWSE_ID); `AppRoute.browse` maps it to `.spotify`, not a browse page.
    static let spotifyBrowseID = "app:spotify"

    @MainActor
    static func localPlaylists(_ playlists: [LocalPlaylistStore.LocalPlaylist]) -> HomeShelf {
        let items = playlists.map { playlist in
            ShelfItem(
                title: playlist.title,
                subtitle: playlist.songs.isEmpty ? L10n.savedToDevice : L10n.songCountPlural(playlist.songs.count),
                thumbnailUrl: playlist.thumbnailUrl ?? playlist.songs.first?.thumbnailUrl,
                videoId: nil,
                browseId: playlist.browseId
            )
        }
        return HomeShelf(title: L10n.importedPlaylists, items: items)
    }

    static func downloadedPlaylists(_ downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let playlists = downloadedPlaylists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        return HomeShelf(title: L10n.downloadedPlaylist, items: playlists)
    }

    /// Android's Spotify link under Replay (LibraryPhoneParts.kt), only while signed in to Spotify.
    @MainActor
    static func spotifyLink(settings: AppSettings) -> ShelfItem? {
        guard SpotifyAccount.isConnected(settings) else { return nil }
        return ShelfItem(title: L10n.spotify, subtitle: L10n.spotifyLibrarySubtitle, thumbnailUrl: nil, videoId: nil,
                         browseId: spotifyBrowseID)
    }

    /// The On device shelf (LibraryScreen.kt): the two device folders, the two network shares
    /// (saying whether they are set up), each playlist downloaded whole — billed with the credit it
    /// was downloaded with, which is also what its page reads its header from — then each playlist
    /// kept on this device, newest first (MainActivity's `localPlaylistItems`). "Download all" on a
    /// kept playlist files a second copy under its page id; only the kept card, which can be renamed
    /// and deleted, shows while it exists.
    @MainActor
    static func onDevice(settings: AppSettings, downloadedPlaylists: [SavedCollection],
                         devicePlaylists: [DevicePlaylist] = []) -> HomeShelf {
        let remotes: [ShelfItem] = [
            ShelfItem(title: L10n.webdav, subtitle: settings.webdavUrl.isEmpty ? L10n.webdavNotConfigured : L10n.webdavSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.webDAV),
            ShelfItem(title: L10n.smb, subtitle: settings.smbHost.isEmpty || settings.smbShare.isEmpty ? L10n.smbNotConfigured : L10n.smbSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.smb),
        ]
        let kept = Set(devicePlaylists.map(\.browseId))
        let playlists = downloadedPlaylists.filter { !kept.contains($0.id) }.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        var items: [ShelfItem] = [
            ShelfItem(title: L10n.downloads, subtitle: L10n.downloadedSongs, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.downloads),
            ShelfItem(title: L10n.localMusic, subtitle: L10n.audioFilesOnDevice, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.all),
        ]
        if settings.showCacheFolder {
            items.append(ShelfItem(title: DownloadsText.offlineBackup, subtitle: DownloadsText.offlineBackupSubtitle, thumbnailUrl: nil,
                                   videoId: nil, browseId: LocalBrowseID.offlineBackup))
        }
        return HomeShelf(title: L10n.onDevice, items: items + remotes + playlists + cards(devicePlaylists))
    }

    /// A card for each playlist kept on this device, in the store's order: newest first.
    static func cards(_ devicePlaylists: [DevicePlaylist]) -> [ShelfItem] {
        devicePlaylists.map(\.browseItem).map { card in
            ShelfItem(title: card.title, subtitle: card.subtitle, thumbnailUrl: card.thumbnailUrl, videoId: nil, browseId: card.browseId)
        }
    }
}

/// A Library shelf (LibraryScreen.kt's LibraryGridShelf): the heading with "Show all" when more
/// than five slots' worth is there, and a sideways row of at most five cards — a slot of tiles
/// counting against the cap.
struct LibraryGridShelf<Cards: View>: View {
    @Environment(PlayerController.self) private var player
    let shelf: HomeShelf
    var pinned: [String] = []
    let onOpen: (ShelfItem) -> Void
    /// Tiles that aren't the shelf's own items; they take one of the row's slots.
    let cards: Cards?
    var cardsPlacement: PlaylistShelfCards.Placement = .leading
    let onShowAll: () -> Void

    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void,
         cardsPlacement: PlaylistShelfCards.Placement, @ViewBuilder cards: () -> Cards, onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.cards = cards()
        self.cardsPlacement = cardsPlacement
        self.onShowAll = onShowAll
    }

    var body: some View {
        let row = shelf.libraryRow(hasLeadingCard: cards != nil)
        let playing = PlayingMatch.shelf(row.items, current: player.currentSong)
        VStack(alignment: .leading, spacing: 0) {
            CollectionsSectionHeader(title: localizedLibraryShelfTitle(shelf.title), subtitle: shelf.subtitle,
                                     onShowAll: row.showsShowAll ? onShowAll : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                    if cardsPlacement == .leading, let cards { cards }
                    ForEach(Array(row.items.enumerated()), id: \.offset) { index, item in
                        LibraryShelfCard(item: item, isCurrent: playing.contains(index), isPinned: item.browseId.map(pinned.contains) ?? false)
                            .onTapGesture { onOpen(item) }
                            .shelfCardContextMenu(item)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryCard")
                    }
                    if cardsPlacement == .trailing, let cards { cards }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, 26)
        // A container, so the heading's Show all and the cards keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryShelf")
    }
}

extension LibraryGridShelf where Cards == EmptyView {
    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void,
         onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.cards = nil
        self.onShowAll = onShowAll
    }
}

/// Where the Playlists shelf's creation tiles go (Android 400ca7031): first on an empty shelf, so
/// they are what a new account sees, and after the playlists once there are some.
enum PlaylistShelfCards {
    enum Placement { case leading, trailing }

    static func placement(in shelf: HomeShelf) -> Placement {
        shelf.items.isEmpty ? .leading : .trailing
    }
}

/// One of Android's Library links (LibraryScreen.kt's LibraryLinkList): a service's mark in the
/// text colour, its name and a chevron, under the Replay cards.
private struct LibraryLinkRow: View {
    let item: ShelfItem
    let logo: String
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(logo)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color(.label))
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.body)
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Spacer(minLength: 8)
                SettingsChevron()
            }
            .frame(minHeight: 54)
            .padding(.horizontal, CollectionsMetrics.gutter)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .padding(.bottom, 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("library.spotify")
    }
}
