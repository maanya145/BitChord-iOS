import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import Integrations
import os
import Replay

/// Only the signed-in history feed can supply per-row account actions.
protocol HistoryEditing: Sendable {
    func historyPage() async throws -> InnerTubeParser.HistoryPage
    func removeFromHistory(token: String) async throws
}

protocol PlaylistEditing: Sendable {
    func playlistMetadata(playlistId: String) async throws -> PlaylistMetadata
    func updatePlaylist(playlistId: String, from original: PlaylistMetadata, to draft: PlaylistMetadata) async throws
}

protocol PlaylistReordering: Sendable {
    func playlistEntries(browseId: String) async throws -> [Song]
    func movePlaylistItems(playlistId: String, moves: [PlaylistMove]) async throws
}

extension YTMusicRepository: HistoryEditing, PlaylistEditing, PlaylistReordering {}

// What the Collections screens ask of the outside world: YouTube Music (YTMusicRepository), the
// account's sign-in state and the download library. A protocol so the view models are tested
// against a fake (CollectionsTestSupport) rather than the network.

@MainActor
protocol CollectionsService: AnyObject {
    /// Whether a YouTube Music account is signed in — every account write is refused without one.
    var isSignedIn: Bool { get }
    /// Who is signed in, so a library or history fetched for one listener is never shown to the
    /// next (MainViewModel's `listenerKey`).
    var listenerKey: String? { get }
    /// The signed-in account's name — the cardholder on Replay's cards.
    var accountName: String { get }

    func library() async throws -> LibraryPage
    /// Finishes seeding Liked Music's later pages into LikeState.
    func syncLikedMusic(from token: String) async
    func userPlaylists() async throws -> [UserPlaylist]
    func history() async throws -> [Song]
    var historyEditor: (any HistoryEditing)? { get }
    var playlistEditor: (any PlaylistEditing)? { get }

    func browseSongs(_ browseId: String) async throws -> YTMusicRepository.SongPage
    func moreSongs(_ token: String) async throws -> YTMusicRepository.SongPage
    func artistPage(_ browseId: String) async throws -> ArtistPage
    /// All pages, including an empty destination playlist. An incomplete read must throw.
    func allSongs(_ browseId: String) async throws -> [Song]
    var localPlaylists: [LocalPlaylistStore.LocalPlaylist] { get }
    func suggestionStations(for seeds: [String]) async -> [[Song]]
    func appendLocalSong(_ song: Song, to browseId: String) throws
    func localPlaylist(_ browseId: String) -> LocalPlaylistStore.LocalPlaylist?
    func saveLocalPlaylist(title: String, thumbnailUrl: String?, songs: [Song]) throws -> LocalPlaylistStore.LocalPlaylist
    func deleteLocalPlaylist(_ browseId: String) throws
    func shelfItems(_ browseId: String) async throws -> [ShelfItem]
    func playlistOwned(_ browseId: String) async throws -> Bool?

    func setSaved(playlistId: String, saved: Bool) async throws
    func setSubscribed(channelId: String, subscribed: Bool) async throws
    func createPlaylist(title: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String
    func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String]
    func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws
    func renamePlaylist(playlistId: String, title: String) async throws
    var playlistReorderer: (any PlaylistReordering)? { get }
    func deletePlaylist(playlistId: String) async throws
    func songMenu(videoId: String) async throws -> SongMenu
    func setLibraryStatus(token: String) async throws

    /// The tracks of a downloaded playlist's page (`local:playlist:<id>`), still on disk, in the
    /// order the playlist had; nil for any other id.
    func downloadedPlaylistSongs(_ browseId: String) -> [Song]?
    /// The tracks behind one of the on-device cards (Downloads, Local music, a downloaded
    /// playlist); nil for anything else.
    func localSongs(_ browseId: String) -> [Song]?
    /// The playlists downloaded whole — cards on the Library's On device shelf.
    var downloadedPlaylists: [SavedCollection] { get }
    /// Replay's headline cards for this year, and the "member since" date on them.
    func replayCards() async -> (cards: [ReplayHeroCard], memberSince: String?)
    /// The looping clip a label publishes for a release, for an album page's header; nil — the usual
    /// answer — leaves the still sleeve (DetailScreen.kt's `CanvasRepository.canvasForAlbum`).
    func albumCanvas(_ album: String, artist: String, spotifyFirst: Bool) async -> CanvasArtwork?

    // A Spotify playlist's page (SpotifyPage).
    /// Every track of the connected account's Spotify playlist (`SpotifyLibrary.likedID` for Liked
    /// Songs), with `onPage` handed the running list after each page.
    func spotifyTracks(_ playlistId: String,
                       onPage: @escaping @MainActor @Sendable ([SpotifyLibraryTrack]) -> Void) async throws -> [SpotifyLibraryTrack]
    /// The playlist's full-size cover.
    func spotifyArtwork(_ playlistId: String) async throws -> SpotifyPlaylistArtwork
    /// YouTube Music's songs for `query`, as a Spotify import searches them.
    func searchSongs(_ query: String) async throws -> [Song]

    // Downloads (the song menu's Download row, the release menu's "Download all").
    func downloadState(_ videoId: String) -> DownloadState?
    func isDownloaded(_ videoId: String) -> Bool
    func cancelDownload(_ videoId: String)
    func retryDownload(_ videoId: String) -> Bool
    func deleteDownload(_ videoId: String)
    func dismissDownloadFailure(_ videoId: String)
    /// Whether the queue is holding for Wi-Fi (Wi-Fi only on, connection metered) — the held row's
    /// "why it isn't moving" label.
    var isWaitingForWiFi: Bool { get }
    /// The download record a release was saved whole under, if it was (MainActivity's
    /// `downloadIdFor`).
    func downloadRecordId(for browseId: String) -> String?
    func deleteDownloadedCollection(_ recordId: String)
    func reorderDownloadedCollection(_ browseId: String, videoIds: [String])
    /// Whether any track this release asked the queue for is still queued or running.
    func releaseIsDownloading(_ browseId: String) -> Bool
}

extension CollectionsService {
    var playlistReorderer: (any PlaylistReordering)? { nil }
    func retryDownload(_ videoId: String) -> Bool { false }

    var historyEditor: (any HistoryEditing)? { nil }
    var playlistEditor: (any PlaylistEditing)? { nil }

    var localPlaylists: [LocalPlaylistStore.LocalPlaylist] { [] }
    func suggestionStations(for seeds: [String]) async -> [[Song]] { [] }
    func appendLocalSong(_ song: Song, to browseId: String) throws { throw CocoaError(.fileNoSuchFile) }
    func localPlaylist(_ browseId: String) -> LocalPlaylistStore.LocalPlaylist? { nil }
    func saveLocalPlaylist(title: String, thumbnailUrl: String?, songs: [Song]) throws -> LocalPlaylistStore.LocalPlaylist {
        throw CocoaError(.featureUnsupported)
    }
    func deleteLocalPlaylist(_ browseId: String) throws { throw CocoaError(.featureUnsupported) }
}

/// The app's service: the shared repository, the account manager and the download library.
@MainActor
final class LiveCollectionsService: CollectionsService {
    private let repository: YTMusicRepository
    private let accounts: YouTubeAccountManager
    private let downloadLibrary: () -> DownloadLibrary
    private let replayStats: () -> ReplayListeningStats
    private let downloads: () -> DownloadManager
    private let canvas: () -> CanvasRepository
    private let localPlaylistStore: () -> LocalPlaylistStore

    init(
        repository: YTMusicRepository,
        accounts: YouTubeAccountManager,
        downloadLibrary: @escaping () -> DownloadLibrary,
        downloads: @escaping () -> DownloadManager,
        replayStats: @escaping () -> ReplayListeningStats,
        canvas: @escaping () -> CanvasRepository,
        localPlaylistStore: @escaping () -> LocalPlaylistStore
    ) {
        self.canvas = canvas
        self.repository = repository
        self.accounts = accounts
        self.downloadLibrary = downloadLibrary
        self.downloads = downloads
        self.replayStats = replayStats
        self.localPlaylistStore = localPlaylistStore
    }

    var isSignedIn: Bool { accounts.isSignedIn }
    var accountName: String { accounts.account?.name ?? "" }

    var listenerKey: String? {
        guard accounts.isSignedIn else { return nil }
        return [accounts.activeAccountId, accounts.activeProfileId, accounts.selectedChannelKey]
            .map { $0 ?? "" }
            .joined(separator: "|")
    }

    func library() async throws -> LibraryPage { try await repository.library() }
    func syncLikedMusic(from token: String) async { await repository.syncLikedMusic(from: token) }
    func userPlaylists() async throws -> [UserPlaylist] { try await repository.userPlaylists() }
    func history() async throws -> [Song] { try await repository.history() }
    var historyEditor: (any HistoryEditing)? { repository }
    var playlistEditor: (any PlaylistEditing)? { repository }
    func browseSongs(_ browseId: String) async throws -> YTMusicRepository.SongPage { try await repository.browseSongs(browseId: browseId) }
    func moreSongs(_ token: String) async throws -> YTMusicRepository.SongPage { try await repository.moreSongs(token: token) }
    func artistPage(_ browseId: String) async throws -> ArtistPage { try await repository.artistPage(browseId: browseId) }
    func allSongs(_ browseId: String) async throws -> [Song] {
        do {
            let listing = try await repository.completeListing(browseId: browseId)
            // A new playlist can have no tracks. An unrecognized response cannot establish that.
            guard !listing.songs.isEmpty || listing.owned == true ||
                    (browseId.hasPrefix("VL") && listing.header != nil) else {
                throw InnerTubeError.missingData(L10n.couldntLoadTracks)
            }
            return listing.songs
        } catch {
            if !(error is CancellationError) { DebugLog.w("Collections", "Could not load complete listing", error: error) }
            throw error
        }
    }
    var localPlaylists: [LocalPlaylistStore.LocalPlaylist] { localPlaylistStore().playlists }
    /// Keep the newest seed first even when its station arrives last. A failed station is optional.
    func suggestionStations(for seeds: [String]) async -> [[Song]] {
        await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, id) in seeds.enumerated() {
                group.addTask { [repository] in
                    do {
                        try Task.checkCancellation()
                        let tracks = try await repository.radio(videoId: id)
                        // A music video can return an entirely video-only station. Try its
                        // catalogue recording once, without ever recommending the video.
                        guard tracks.allSatisfy(\.isVideo),
                              let video = tracks.first(where: { $0.videoId == id && !$0.isPodcast }) else {
                            return (index, tracks)
                        }
                        try Task.checkCancellation()
                        let audio = await repository.resolveAudio(for: video, using: TrackMatcherVersions())
                        guard !audio.isVideo, !audio.isPodcast, audio.videoId != id else { return (index, []) }
                        try Task.checkCancellation()
                        let songs = try await repository.radio(videoId: audio.videoId)
                        return (index, songs.filter { $0.videoId != audio.videoId })
                    } catch {
                        if !Task.isCancelled { DebugLog.w("PlaylistSuggestions", "Radio unavailable: \(error.localizedDescription)") }
                        return (index, [])
                    }
                }
            }
            var results = Array(repeating: [Song](), count: seeds.count)
            for await (index, tracks) in group { results[index] = tracks }
            return results
        }
    }

    func appendLocalSong(_ song: Song, to browseId: String) throws {
        try localPlaylistStore().appendSong(song, to: browseId)
    }
    func localPlaylist(_ browseId: String) -> LocalPlaylistStore.LocalPlaylist? { localPlaylistStore().playlist(for: browseId) }
    func saveLocalPlaylist(title: String, thumbnailUrl: String?, songs: [Song]) throws -> LocalPlaylistStore.LocalPlaylist {
        try localPlaylistStore().savePlaylist(title: title, thumbnailUrl: thumbnailUrl, songs: songs)
    }
    func deleteLocalPlaylist(_ browseId: String) throws { try localPlaylistStore().deletePlaylist(browseId) }
    func shelfItems(_ browseId: String) async throws -> [ShelfItem] { try await repository.shelfItems(browseId: browseId) }
    func playlistOwned(_ browseId: String) async throws -> Bool? { try await repository.playlistOwned(browseId: browseId) }
    func setSaved(playlistId: String, saved: Bool) async throws { try await repository.setSaved(playlistId: playlistId, saved: saved) }
    func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try await repository.setSubscribed(channelId: channelId, subscribed: subscribed)
    }
    func createPlaylist(title: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String {
        try await repository.createPlaylist(title: title, privacy: privacy, videoIds: videoIds)
    }
    func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        try await repository.addToPlaylist(playlistId: playlistId, videoIds: videoIds)
    }
    func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        try await repository.removeFromPlaylist(playlistId: playlistId, entries: entries)
    }
    func renamePlaylist(playlistId: String, title: String) async throws { try await repository.renamePlaylist(playlistId: playlistId, title: title) }
    var playlistReorderer: (any PlaylistReordering)? { repository }
    func deletePlaylist(playlistId: String) async throws { try await repository.deletePlaylist(playlistId: playlistId) }
    func songMenu(videoId: String) async throws -> SongMenu { try await repository.songMenu(videoId: videoId) }
    func setLibraryStatus(token: String) async throws { try await repository.setLibraryStatus(token: token) }

    func downloadedPlaylistSongs(_ browseId: String) -> [Song]? {
        guard let id = DownloadLibrary.recordId(of: browseId) else { return nil }
        return downloadLibrary().collectionSongs(id)
    }

    private var spotifyLibrary: SpotifyLibrary {
        SpotifyLibrary(auth: SpotifyTokenStoreAdapter(store: canvas().spotifyTokens))
    }

    func spotifyTracks(_ playlistId: String,
                       onPage: @escaping @MainActor @Sendable ([SpotifyLibraryTrack]) -> Void) async throws -> [SpotifyLibraryTrack] {
        try await spotifyLibrary.tracks(playlistId: playlistId) { soFar in await onPage(soFar) }
    }

    func spotifyArtwork(_ playlistId: String) async throws -> SpotifyPlaylistArtwork { try await spotifyLibrary.artwork(playlistId: playlistId) }

    func searchSongs(_ query: String) async throws -> [Song] {
        // As ModuleAdapters' match does: nothing is searched while YouTube is refusing this network.
        try await YouTubeNetworkBlock.shared.waitForCooldown()
        return try await repository.searchSignedOut(query: query, filter: .songs).compactMap(\.song)
    }

    func downloadState(_ videoId: String) -> DownloadState? { downloads().active[videoId] }
    func isDownloaded(_ videoId: String) -> Bool { downloadLibrary().isDownloaded(videoId) }
    func cancelDownload(_ videoId: String) { downloads().cancel(videoId) }
    func retryDownload(_ videoId: String) -> Bool {
        let manager = downloads()
        guard manager.session.item(videoId) != nil else { return false }
        manager.retry(videoId)
        return true
    }
    func deleteDownload(_ videoId: String) { _ = downloadLibrary().delete(videoId) }
    func dismissDownloadFailure(_ videoId: String) { downloads().dismissFailure(videoId) }
    var isWaitingForWiFi: Bool { downloads().isWaitingForWiFi }

    func downloadRecordId(for browseId: String) -> String? {
        let library = downloadLibrary()
        let id = DownloadLibrary.recordId(of: browseId) ?? browseId
        return library.collections[id] == nil ? nil : id
    }

    func deleteDownloadedCollection(_ recordId: String) { _ = downloadLibrary().deleteCollection(recordId) }

    func reorderDownloadedCollection(_ browseId: String, videoIds: [String]) {
        guard let recordId = downloadRecordId(for: browseId) else { return }
        downloadLibrary().reorderCollection(recordId, videoIds: videoIds)
    }

    func releaseIsDownloading(_ browseId: String) -> Bool {
        let active = downloads().active
        return (downloadLibrary().requested[browseId] ?? []).contains { active[$0]?.isInFlight == true }
    }

    func localSongs(_ browseId: String) -> [Song]? {
        switch browseId {
        case LocalBrowseID.downloads: return downloadLibrary().songs(includeImported: false)
        case LocalBrowseID.all: return downloadLibrary().songs(includeImported: true)
        default: return localPlaylist(browseId)?.songs ?? downloadedPlaylistSongs(browseId)
        }
    }

    var downloadedPlaylists: [SavedCollection] { downloadLibrary().savedPlaylists() }

    func albumCanvas(_ album: String, artist: String, spotifyFirst: Bool) async -> CanvasArtwork? {
        await canvas().canvasForAlbum(album, artist: artist, spotifyFirst: spotifyFirst)
    }

    func replayCards() async -> (cards: [ReplayHeroCard], memberSince: String?) {
        let stats = replayStats()
        let labels = ReplayHeroCardLabels(minutesListened: L10n.minutesListened, topSong: L10n.topSong,
                                          topArtist: L10n.topArtist, topAlbum: L10n.topAlbum)
        // Merging the month files is disk work; kept off the main thread.
        return await Task.detached(priority: .utility) {
            let summary = stats.summary(for: .thisYear)
            let cards = summary.isEmpty ? [] : replayHeroCards(for: summary, labels: labels)
            return (cards, stats.months().first?.memberSince)
        }.value
    }
}
