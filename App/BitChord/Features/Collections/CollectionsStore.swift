import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import Integrations
import Observation
import os
import Replay

private let collectionsLog = Logger(subsystem: "com.music.bitchord", category: "CollectionsStore")

// Ports the parts of ui/MainViewModel.kt the Collections screens stand on: the library feed and its
// refresh rules, the account's playlists and who owns them, the album/artist/playlist pages that are
// open (so an edit made from a sheet shows on the page behind it), listening history, and every
// playlist, library and rating write — each optimistic where Android's is, and rolled back where
// Android rolls back.

/// How a batch of adds went, per playlist (MainViewModel's `AddOutcome` counts).
struct PlaylistAddSummary: Equatable {
    var added = 0
    var alreadyThere = 0
    var failed = 0
}

@MainActor
@Observable
final class CollectionsStore {
    @ObservationIgnored let service: CollectionsService
    @ObservationIgnored let likeState: LikeState
    /// Playlists kept on this device (Spotify imports saved here), whoever is signed in.
    @ObservationIgnored let devicePlaylists: DevicePlaylistStore
    /// Shows a one-line confirmation above the mini player (Android's queue-notice toast).
    @ObservationIgnored var notify: (String, String?) -> Void = { _, _ in }
    /// Hands a batch to the download queue (MainActivity's `startDownload`).
    @ObservationIgnored var enqueueDownloads: ([Song], DownloadTarget?) -> Void = { _, _ in }
    /// Called only after deletion succeeds to clear preferences and close the playlist on every tab.
    @ObservationIgnored var closePages: (String) -> Void = { _ in }
    /// Notifies offline sync when Liked Music or a playlist updates.
    @ObservationIgnored var onLikedSongsLoaded: @MainActor ([Song], Bool) -> Void = { _, _ in }
    @ObservationIgnored var onPlaylistChanged: @MainActor (String, String?, String?) -> Void = { _, _, _ in }
    @ObservationIgnored var onPlaylistLoaded: @MainActor (String, DetailPage, [Song]) -> Void = { _, _, _ in }

    /// `devicePlaylists` defaults to the app's, in `Application Support/BitChord/DevicePlaylists`.
    init(service: CollectionsService, likeState: LikeState, devicePlaylists: DevicePlaylistStore? = nil) {
        self.service = service
        self.likeState = likeState
        self.devicePlaylists = devicePlaylists ?? DevicePlaylistStore(files: .applicationSupport("DevicePlaylists"))
    }

    // MARK: - Registry

    /// Each store beside the model it was made for, held weakly: an identifier is only an address,
    /// and a model made where a released one used to live must not inherit its store (whose service
    /// reaches back into that model unowned).
    private struct Entry {
        weak var model: AppModel?
        let store: CollectionsStore
    }

    @ObservationIgnored private static var stores: [ObjectIdentifier: Entry] = [:]

    /// The store for the running app. One per AppModel, made on first use and wired to its player,
    /// router and downloads.
    static func shared(for model: AppModel) -> CollectionsStore {
        let key = ObjectIdentifier(model)
        if let entry = stores[key], entry.model === model { return entry.store }
        stores = stores.filter { $0.value.model != nil }
        let live = LiveCollectionsService(repository: model.repository, accounts: model.accounts,
                                          downloadLibrary: { [unowned model] in model.downloadLibrary },
                                          downloads: { [unowned model] in model.downloads },
                                          replayStats: { [unowned model] in model.replayStats },
                                          canvas: { [unowned model] in model.canvas },
                                          localPlaylistStore: { [unowned model] in model.localPlaylists })
        var service: CollectionsService = live
        #if DEBUG
        if CollectionsDemoService.isRequested { service = CollectionsDemoService(live: live, repository: model.repository) }
        #endif
        let store = CollectionsStore(service: service, likeState: model.likeState)
        store.notify = { [weak model] message, symbol in model?.player.notice = QueueNotice(message: message, symbol: symbol) }
        // The store itself is weak here: a closure held by the store that captured the store back
        // would outlive every model.
        store.enqueueDownloads = { [weak model, weak store] songs, target in
            guard let model, let store else { return }
            // The queue reports its own progress (the top bar's download button, the manager
            // sheet, each row's badge); the outcome is only what those already show. What they
            // can't show is the hold or batch the tap needs said once, above the mini player
            // (MainActivity's `startDownload` toasts), through the store's own notice seam.
            // The queue this tap lands in is read before it: a hold it's in is the tap's story.
            let holding = model.downloads.isWaitingForWiFi
            let outcome = model.downloads.download(songs, as: target)
            if let line = DownloadNotice.make(for: outcome, requested: songs.count, queueHoldingForWiFi: holding) {
                store.notify(line.message, line.symbol)
            }
        }
        store.closePages = { [weak model] browseId in
            guard let model else { return }
            model.settings.clearDeletedPlaylistPreferences(browseId)
            let router = model.router
            for tab in AppTab.allCases {
                let path = router.path(for: tab)
                let kept = path.filter { $0.browseId != browseId }
                if kept.count != path.count { router.setPath(kept, for: tab) }
            }
        }
        store.onLikedSongsLoaded = { [weak model] songs, hasMore in
            model?.offlineSync.enqueueLikedSongsIfEnabled(songs, hasMore: hasMore)
        }
        store.onPlaylistChanged = { [weak model] browseId, title, artwork in
            Task { [weak model] in
                await model?.offlineSync.syncPlaylistIfEnabled(browseId: browseId, knownTitle: title, knownArtwork: artwork)
            }
        }
        store.onPlaylistLoaded = { [weak model] browseId, page, songs in
            model?.offlineSync.enqueuePlaylistSongsIfEnabled(
                browseId: browseId,
                title: page.title,
                subtitle: page.subtitle,
                artwork: page.thumbnailUrl,
                songs: songs
            )
        }
        stores[key] = Entry(model: model, store: store)
        return store
    }

    /// Puts `store` in place for `model` (tests and the screenshot fixtures).
    static func install(_ store: CollectionsStore, for model: AppModel) {
        stores[ObjectIdentifier(model)] = Entry(model: model, store: store)
    }

    // MARK: - Library

    private(set) var library: LoadState<LibraryPage> = .loading
    private(set) var libraryRefreshing = false
    /// Whose library `library` is; a different listener's must be fetched again.
    @ObservationIgnored private var libraryListener: String?
    @ObservationIgnored private var libraryFetched = false
    /// Android's `listenerCache` (MainViewModel.kt): the page each listener had when we left them,
    /// keyed by `listenerKey` (`accountId:profileId`), so switching back paints at once while the
    /// refresh runs behind it. Cleared on sign-out; `libraryListener` is the key, so
    /// one listener's page is never filed under another's.
    @ObservationIgnored private var librarySnapshots: [String: LibraryPage] = [:]
    /// Set by every write; acted on when the tab is next shown, because rearranging a page under
    /// whoever is reading it is worse than showing it a moment out of date.
    var libraryStale = false
    @ObservationIgnored private var likedSync: Task<Void, Never>?
    @ObservationIgnored private var libraryGeneration = 0
    @ObservationIgnored private var historyGeneration = 0
    @ObservationIgnored private var menuGeneration = 0

    /// Loads the library if it has never been loaded for the listener signed in now.
    func loadLibraryIfNeeded() async {
        guard service.isSignedIn else { clearLibrarySnapshots(); return }
        let listener = service.listenerKey
        if libraryFetched, libraryListener == listener, !library.isLoading { return }
        cacheCurrentListener()
        // No `libraryListener != listener` here: after switching away while the other listener's
        // first fetch is still out, `libraryListener` is still this listener but the page on screen
        // is that fetch's spinner. The early return above already covers a loaded page.
        if let listener, let snapshot = librarySnapshots[listener] {
            // Android's `clearListenerState(restoreCached = true)`: the listener's own page is up
            // at once; the fetch below refreshes it behind the reader.
            library = .success(snapshot)
            libraryListener = listener
            libraryFetched = true
            await fetchLibrary()
            return
        }
        await loadLibrary()
    }

    /// Files the outgoing listener's page under their own key as the identity changes
    /// (Android's `cacheCurrentListener()`). The key is `libraryListener` — who the page was
    /// fetched for — so a page in flight for one listener is never filed under another's.
    private func cacheCurrentListener() {
        guard let leaving = libraryListener, leaving != service.listenerKey, let page = library.value else { return }
        librarySnapshots[leaving] = page
    }

    /// Signing out drops every snapshot: nothing that was on screen survives a
    /// sign-out, and whoever signs in next starts from their own fetch.
    private func clearLibrarySnapshots() {
        likedSync?.cancel()
        likedSync = nil
        libraryGeneration += 1
        librarySnapshots.removeAll()
        libraryListener = nil
        libraryFetched = false
        // A write's pending refresh belongs to the listener who left.
        libraryStale = false
        library = .loading
    }

    /// MainViewModel's `loadLibrary`: the spinner, then the feed.
    func loadLibrary() async {
        guard service.isSignedIn else { return }
        library = .loading
        await fetchLibrary(preserveExisting: false)
    }

    /// Pull to refresh: the page stays up while the feed is fetched again.
    func refreshLibrary() async {
        guard service.isSignedIn else { return }
        let hadContent = library.value != nil
        await Task {
            guard service.isSignedIn else { return }
            libraryRefreshing = true
            defer { libraryRefreshing = false }
            await fetchLibrary(preserveExisting: hadContent)
        }.value
    }

    /// MainViewModel's `onLibraryShown`: the picker's list is refreshed every visit, and a library a
    /// write has made stale is fetched again.
    func libraryShown() async {
        await loadPlaylists()
        guard libraryStale else { return }
        if library.value != nil {
            await refreshLibrary()
        } else {
            await loadLibrary()
        }
    }

    private func fetchLibrary(preserveExisting: Bool = false) async {
        libraryGeneration += 1
        let mine = libraryGeneration
        let listener = service.listenerKey
        let next: LoadState<LibraryPage>
        var hasMoreLikes = false
        do {
            var page = try await service.library()
            if let token = page.likedContinuation {
                hasMoreLikes = true
                likedSync?.cancel()
                likedSync = Task { [service] in
                    // Stops rather than seeding one account's likes into the next one's session.
                    guard service.listenerKey == listener else { return }
                    await service.syncLikedMusic(from: token)
                }
            }
            page.likedContinuation = nil
            next = page.isEmpty ? .error(L10n.libraryEmpty) : .success(page)
        } catch is CancellationError {
            return
        } catch {
            collectionsLog.error("Library fetch failed: \(error.localizedDescription, privacy: .public)")
            if preserveExisting, library.value != nil { return }
            next = .error(error.localizedDescription)
        }
        guard mine == libraryGeneration, listener == service.listenerKey else { return }
        if preserveExisting, next.value == nil, library.value != nil { return }
        if let pageValue = next.value {
            libraryStale = false
            onLikedSongsLoaded(pageValue.likedSongs, hasMoreLikes)
        }
        library = next
        libraryListener = listener
        libraryFetched = true
    }

    /// The library feed's Playlists shelf, rewritten by `edit` (MainViewModel's
    /// `editPlaylistShelf`). YouTube's playlist feed is eventually consistent — a fetch fired the
    /// moment an edit returns answers with the state from before it — so every edit restates the
    /// shelf by hand, and the re-fetch waits for `libraryStale`.
    private func editPlaylistShelf(_ edit: ([ShelfItem]) -> [ShelfItem]) {
        guard var page = library.value else { return }
        let title = YTMusicRepository.playlistsShelfTitle
        let index = page.shelves.firstIndex { $0.title == title }
        let existing = index.map { page.shelves[$0].items } ?? []
        let items = edit(existing)
        if let index {
            if items == existing { return }
            if items.isEmpty {
                // Emptied by deleting the last playlist: the heading goes, the create tile stays.
                page.shelves.remove(at: index)
            } else {
                page.shelves[index].items = items
            }
        } else {
            guard !items.isEmpty else { return }
            // The account's first playlist: the feed never had a shelf to send, and it leads.
            page.shelves.insert(HomeShelf(title: title, items: items), at: 0)
        }
        library = .success(page)
    }

    // MARK: - The account's playlists

    /// The playlists a track can be added to (the picker), newest first.
    private(set) var playlists: [UserPlaylist] = []
    private(set) var playlistsLoading = false
    /// Which playlists the account made, by browse id; absent means nobody has asked yet.
    private(set) var playlistOwned: [String: Bool] = [:]
    @ObservationIgnored private var ownershipInFlight: Set<String> = []
    @ObservationIgnored private var deletingPlaylists: Set<String> = []
    @ObservationIgnored private var savingOrders: Set<String> = []
    @ObservationIgnored private var pendingPlaylistAdds: [String: Set<String>] = [:]
    @ObservationIgnored private var nativeSuggestionPlaylists: Set<String> = []
    /// Whose `playlists` and `playlistOwned` these are.
    @ObservationIgnored private var playlistsListener: String?
    /// The pages Search may read: empty while a listener who left still has theirs up.
    var ownLibrary: LibraryPage? { libraryListener == service.listenerKey ? library.value : nil }
    var ownPlaylists: [UserPlaylist] { playlistsListener == service.listenerKey ? playlists : [] }
    /// The load that is out, joined by anyone who asks meanwhile rather than turned away empty.
    @ObservationIgnored private var playlistsLoaded = false
    @ObservationIgnored private var playlistsLoad: Task<Void, Never>?
    /// Bumped each time another listener's playlists are dropped. A load that began before the bump
    /// is stale even when the listener has come back (A → B → A): its answer predates the newer load.
    @ObservationIgnored private var playlistsGeneration = 0

    /// Android's `clearListenerState`: the playlists and who made them answer "who is asking", so
    /// another listener's are dropped before this one's are read or written. A load still out for
    /// the listener who left never clears `playlistsLoading`, so that goes too.
    private func dropAnotherListenersPlaylists() {
        let listener = service.listenerKey
        guard listener != playlistsListener else { return }
        playlistsListener = listener
        playlistsGeneration += 1
        playlists = []
        playlistsLoaded = false
        playlistsLoading = false
        playlistsLoad = nil
        playlistOwned = [:]
        nativeSuggestionPlaylists.removeAll()
        ownershipInFlight = []
        deletingPlaylists.removeAll()
    }

    /// Re-fetched rather than cached for the session: playlists are edited here.
    /// A call while a load is out waits for that load, so whoever reads `playlists` next sees it.
    func loadPlaylists() async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn else { return }
        if let playlistsLoad { return await playlistsLoad.value }
        let listener = service.listenerKey
        let generation = playlistsGeneration
        playlistsLoading = true
        let load = Task {
            let loaded = try? await service.userPlaylists()
            // A switch while this was out has already dropped it, and may have started the next
            // listener's load.
            guard listener == service.listenerKey, generation == playlistsGeneration else { return }
            if let loaded {
                playlists = loaded
                playlistsLoaded = true
            }
            playlistsLoading = false
            playlistsLoad = nil
        }
        playlistsLoad = load
        await load.value
    }

    /// Loads the playlists unless this listener's are already here.
    func loadPlaylistsIfNeeded() async {
        dropAnotherListenersPlaylists()
        if !playlistsLoaded && playlists.isEmpty { await loadPlaylists() }
    }

    /// Whether `browseId` is a playlist this account can edit — only ever yes for one confirmed
    /// as the account's own (MainViewModel's `editablePlaylist`). Saved-from-someone-else
    /// playlists are listed exactly like owned ones, so membership alone would offer Rename and
    /// Delete on a stranger's playlist.
    func editablePlaylist(_ browseId: String?) -> UserPlaylist? {
        guard let browseId, playlistsListener == service.listenerKey, playlistOwned[browseId] == true else { return nil }
        return playlists.first { $0.browseId == browseId }
    }

    /// Finds out who made the playlist at `browseId` if nobody has asked yet — only for playlists
    /// in this library, the only ones that could turn out editable.
    func resolvePlaylistOwnership(_ browseId: String?) async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn, let browseId else { return }
        guard playlistOwned[browseId] == nil, !ownershipInFlight.contains(browseId) else { return }
        guard playlists.contains(where: { $0.browseId == browseId }) else { return }
        let listener = service.listenerKey
        let generation = playlistsGeneration
        ownershipInFlight.insert(browseId)
        defer {
            if listener == service.listenerKey, generation == playlistsGeneration {
                ownershipInFlight.remove(browseId)
            }
        }
        do {
            let owned = try await service.playlistOwned(browseId)
            guard listener == service.listenerKey, generation == playlistsGeneration else { return }
            if let owned { playlistOwned[browseId] = owned }
        } catch {
            if !(error is CancellationError) {
                collectionsLog.error("Playlist ownership lookup failed for \(browseId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// `listener` is who asked: a verdict that lands after a switch is the last listener's, not this one's.
    func setPlaylistOwned(_ browseId: String, _ owned: Bool, askedBy listener: String?) {
        guard listener == service.listenerKey else { return }
        dropAnotherListenersPlaylists()
        playlistOwned[browseId] = owned
    }

    private static func remoteSongs(from songs: [Song]) -> [Song] {
        var seen = Set<String>()
        var unique: [Song] = []
        unique.reserveCapacity(songs.count)
        for song in songs {
            let id = song.videoId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty,
                  !id.hasPrefix("file:"),
                  !id.hasPrefix("ipod-library:"),
                  !id.hasPrefix("content:"),
                  !id.hasPrefix("local:"),
                  !id.hasPrefix("src:"),
                  seen.insert(id).inserted else { continue }
            unique.append(song)
        }
        return unique
    }

    /// Returns true if all tracks were present, false after adding tracks, or nil on failure.
    @discardableResult
    func addToPlaylist(_ playlist: UserPlaylist, songs: [Song],
                       onProgress: (Int, Int) -> Void = { _, _ in }) async -> Bool? {
        guard service.isSignedIn, !songs.isEmpty else { return nil }
        let eligible = Self.remoteSongs(from: songs)
        guard !eligible.isEmpty else {
            collectionsLog.error("Add to playlist \(playlist.browseId, privacy: .public) skipped: no YouTube track IDs")
            return nil
        }
        var landed = 0
        let browseId = playlist.browseId
        let listener = service.listenerKey
        let generation = playlistsGeneration
        // Reserve these tracks before awaiting a lookup so two adds cannot both see them missing.
        let requested = Set(eligible.map(\.videoId))
        guard pendingPlaylistAdds[browseId, default: []].isDisjoint(with: requested) else { return nil }
        pendingPlaylistAdds[browseId, default: []].formUnion(requested)
        defer {
            pendingPlaylistAdds[browseId]?.subtract(requested)
            if pendingPlaylistAdds[browseId]?.isEmpty == true { pendingPlaylistAdds[browseId] = nil }
        }
        func checkListener() throws {
            guard service.isSignedIn, listener == service.listenerKey, generation == playlistsGeneration else {
                throw CancellationError()
            }
        }
        func checkActive() throws {
            try Task.checkCancellation()
            try checkListener()
        }
        do {
            try checkActive()
            // A partial page proves presence, never absence. A failed continuation leaves
            // incompletePages set even after the loading indicator disappears.
            let visible = pages[browseId]?.songs.value
            var knownIds = Set((visible ?? []).map(\.videoId))
            if requested.isSubset(of: knownIds) { return true }
            if visible == nil || isPageLoading(browseId) || incompletePages.contains(browseId) {
                let complete = try await service.allSongs(browseId)
                try checkActive()
                knownIds.formUnion(complete.map(\.videoId))
            }
            let fresh = eligible.filter { !knownIds.contains($0.videoId) }
            if fresh.isEmpty { return true }
            defer { onProgress(landed, fresh.count) }
            let batchSize = 50
            for start in stride(from: 0, to: fresh.count, by: batchSize) {
                let chunk = fresh[start..<min(start + batchSize, fresh.count)]
                let result = try await service.addToPlaylist(playlistId: playlist.playlistId, videoIds: chunk.map(\.videoId))
                try checkListener()
                landed += chunk.count
                // Keep confirmed batches visible so a retry skips them if a later batch fails.
                libraryStale = true
                for song in chunk { appendToOpenPlaylist(browseId, song: song, setVideoId: result[song.videoId]) }
                if pages[browseId] != nil, pages[browseId]?.songs.value == nil {
                    incompletePages.insert(browseId)
                }
                try Task.checkCancellation()
            }
            onPlaylistChanged(browseId, playlist.title, playlist.thumbnailUrl)
            return false
        } catch is CancellationError {
            return nil
        } catch {
            collectionsLog.error("Add to playlist \(playlist.browseId, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            if landed > 0 { onPlaylistChanged(playlist.browseId, playlist.title, playlist.thumbnailUrl) }
            await refreshOpenPlaylist(playlist)
            return nil
        }
    }

    /// Refetches a playlist's tracks into its open page after a write whose landing is not known:
    /// the refused batch may have gone through after all, and a retry must not re-send it on the
    /// word of a page that predates it.
    private func refreshOpenPlaylist(_ playlist: UserPlaylist) async {
        guard pages[playlist.browseId] != nil,
              let remote = try? await service.allSongs(playlist.browseId) else { return }
        updatePage(playlist.browseId) { page in
            page.songs = .success(remote.withArtwork(page.thumbnailUrl))
        }
    }

    /// Adds `songs` to every playlist in `playlists` — the picker's ticked rows — and reports how
    /// each went, once, when they all have (MainViewModel's `addToPlaylists`).
    ///
    /// One at a time rather than all at once: each check reads the playlist it is about, and a
    /// burst of parallel edits is exactly what YouTube answers with a rate limit. The duplicate
    /// check is per playlist, so a track already in one of them is skipped there and still added
    /// to the rest. Nil when there is nothing to add or nobody signed in, which is also when
    /// Android leaves no notice. A partial write sends its own track-count notice and returns nil.
    func addToPlaylists(_ playlists: [UserPlaylist], songs: [Song]) async -> PlaylistAddSummary? {
        guard service.isSignedIn, !songs.isEmpty, !playlists.isEmpty else { return nil }
        let listener = service.listenerKey
        var summary = PlaylistAddSummary()
        var progress = (saved: 0, total: 0)
        var partiallySaved = false
        for playlist in playlists {
            let outcome = await addToPlaylist(playlist, songs: songs) { saved, total in
                progress.saved += saved
                progress.total += total
                if saved > 0 && saved < total { partiallySaved = true }
            }
            guard !Task.isCancelled, service.isSignedIn, listener == service.listenerKey else { return nil }
            switch outcome {
            case true?: summary.alreadyThere += 1
            case false?: summary.added += 1
            case nil: summary.failed += 1
            }
        }
        // The picker would overwrite the track count with its generic playlist notice.
        if partiallySaved {
            notify(L10n.playlistPartialSaveFailed(progress.saved, progress.total), AppSymbol.error)
            return nil
        }
        return summary
    }

    /// Creates a playlist, seeded with the tracks that opened the picker in the same request, so it
    /// can't half-succeed into an empty playlist (MainViewModel's `createPlaylist`). Past 50 songs
    /// the rest follow 50 at a time, as MainViewModel's `createPlaylistWithVideoIds` sends them.
    /// The new playlist, or nil when it wasn't made.
    @discardableResult
    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song]) async -> UserPlaylist? {
        let listener = service.listenerKey
        let seeded = !songs.isEmpty
        let songs = Self.remoteSongs(from: songs)
        guard !seeded || !songs.isEmpty else {
            notify(L10n.failed, AppSymbol.error)
            return nil
        }
        let creation =
            await createPlaylist(title: title, privacy: privacy, songs: songs, addRest: { rest, add in
                // As on Android a refused batch isn't retried: the playlist keeps what landed.
                var landed: [Song] = []
                for start in stride(from: 0, to: rest.count, by: 50) {
                    let batch = Array(rest[start..<min(start + 50, rest.count)])
                    if (try? await add(batch.map(\.videoId))) != nil { landed += batch }
                }
                return landed
            })
        let result = creation?.playlist
        guard listener == service.listenerKey else { return nil }
        if result == nil {
            notify(L10n.failed, AppSymbol.error)
        } else if let creation, creation.landed.count < songs.count {
            notify(L10n.playlistPartialSaveFailed(creation.landed.count, songs.count), AppSymbol.error)
        } else if !songs.isEmpty {
            notify(L10n.songAddedToPlaylist, AppSymbol.playlistAdd)
        }
        return result
    }

    /// The create above with the songs past the first 50 left to `addRest`, which adds them through
    /// `add` and answers the ones that landed; the card counts the first 50 and those. Nil when the
    /// playlist wasn't made or the account changed meanwhile.
    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song],
                        addRest: (_ rest: [Song], _ add: ([String]) async throws -> Void) async -> [Song]) async -> (playlist: UserPlaylist, landed: [Song])? {
        guard service.isSignedIn else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? L10n.newPlaylist : trimmed
        let listener = service.listenerKey
        guard let playlistId = try? await service.createPlaylist(title: name, privacy: privacy, videoIds: songs.prefix(50).map(\.videoId)),
              listener == service.listenerKey else { return nil }
        let rest = await addRest(Array(songs.dropFirst(50))) { videoIds in
            guard listener == service.listenerKey else { throw CancellationError() }
            _ = try await service.addToPlaylist(playlistId: playlistId, videoIds: videoIds)
        }
        var landed = Array(songs.prefix(50)) + rest
        if landed.count < songs.count, listener == service.listenerKey, !Task.isCancelled,
           let saved = try? await service.allSongs("VL" + playlistId) {
            let confirmed = Set((saved + landed).map(\.videoId))
            landed = songs.filter { confirmed.contains($0.videoId) }
        }
        guard listener == service.listenerKey else { return nil }
        let created = UserPlaylist(
            playlistId: playlistId,
            title: name,
            subtitle: landed.isEmpty ? "" : L10n.songCountPlural(landed.count),
            thumbnailUrl: songs.first?.thumbnailUrl
        )
        // The owner by construction, so its card is editable the moment it appears.
        setPlaylistOwned(created.browseId, true, askedBy: listener)
        libraryStale = true
        playlists = [created] + playlists.filter { $0.playlistId != created.playlistId }
        editPlaylistShelf { items in
            [ShelfItem(title: created.title, subtitle: created.subtitle, thumbnailUrl: created.thumbnailUrl, videoId: nil, browseId: created.browseId)]
                + items.filter { $0.browseId != created.browseId }
        }
        return (created, landed)
    }

    /// Saves `songs` as a playlist on this device, named as ``createPlaylist(title:privacy:songs:)``
    /// names one (MainViewModel's `createPlaylistWithVideoIds`, signed out or refused).
    func saveDevicePlaylist(title: String, songs: [Song]) -> DevicePlaylist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return devicePlaylists.save(title: trimmed.isEmpty ? L10n.newPlaylist : trimmed, songs: songs)
    }

    // A device playlist's card reads the store directly, so only its open page is restated here.

    func renameDevicePlaylist(_ browseId: String, to title: String) {
        devicePlaylists.rename(browseId, to: title)
        restateDevicePage(browseId)
    }

    /// Takes the first row of `song` out (Android's `removeSong`): the open page loses that row
    /// and counts one fewer.
    func removeFromDevicePlaylist(_ browseId: String, song: Song) {
        devicePlaylists.removeSong(browseId, videoId: song.videoId)
        restateDevicePage(browseId)
    }

    func deleteDevicePlaylist(_ browseId: String) {
        devicePlaylists.delete(browseId)
        pages[browseId] = nil
        closePages(browseId)
    }

    private func restateDevicePage(_ browseId: String) {
        guard let playlist = devicePlaylists.playlist(browseId) else { return }
        updatePage(browseId) { Self.show(playlist, on: &$0) }
    }

    /// A device playlist's page as MainViewModel's localPageState draws it: its title, "N songs · On
    /// this device", the first cover, and its songs.
    private static func show(_ playlist: DevicePlaylist, on page: inout DetailPage) {
        let card = playlist.browseItem
        page.title = card.title
        page.subtitle = card.subtitle
        page.thumbnailUrl = card.thumbnailUrl
        page.songs = playlist.songs.isEmpty ? .error(L10n.spotifyImportEmptyPlaylist) : .success(playlist.songs)
    }

    /// Whether `browseId` supports manual drag-and-drop song reordering: owned YouTube
    /// playlists when signed in, or downloaded playlists stored on-device.
    func isPlaylistReorderable(_ browseId: String) -> Bool {
        if DownloadLibrary.recordId(of: browseId) != nil { return service.localPlaylist(browseId) == nil }
        guard service.isSignedIn, playlistsListener == service.listenerKey else { return false }
        return playlistOwned[browseId] == true
    }

    /// Read the source order independently of the visible list's sort, search and paging.
    func playlistEntries(_ browseId: String) async throws -> [Song] {
        do {
            if let downloaded = service.downloadedPlaylistSongs(browseId) { return downloaded }
            guard isPlaylistReorderable(browseId), let editor = service.playlistReorderer else {
                throw InnerTubeError.notSignedIn
            }
            let generation = playlistsGeneration
            let entries = try await editor.playlistEntries(browseId: browseId)
            guard generation == playlistsGeneration, isPlaylistReorderable(browseId) else {
                throw CancellationError()
            }
            return entries.withArtwork(pages[browseId]?.thumbnailUrl)
        } catch {
            if !(error is CancellationError) { collectionsLog.error("Playlist order unavailable: \(error.localizedDescription)") }
            throw error
        }
    }

    /// Save one draft, leaving the displayed playlist and downloads unchanged until confirmed.
    func savePlaylistOrder(_ browseId: String, listener: String?, entries: [Song], order: [Int]) async throws {
        do {
            guard order.count == entries.count, Set(order) == Set(entries.indices),
                  isPlaylistReorderable(browseId), savingOrders.insert(browseId).inserted else {
                throw InnerTubeError.refused(L10n.playlistOrderUnavailable)
            }
            defer { savingOrders.remove(browseId) }
            let updated = order.map { entries[$0] }
            if DownloadLibrary.recordId(of: browseId) != nil {
                guard service.downloadedPlaylistSongs(browseId)?.map(\.videoId) == entries.map(\.videoId) else {
                    throw InnerTubeError.refused(L10n.playlistDownloadedChanged)
                }
            } else {
                guard let listener, let editor = service.playlistReorderer else { throw InnerTubeError.notSignedIn }
                let generation = playlistsGeneration
                let moves = try PlaylistMove.plan(entries: entries, order: order)
                let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
                let batchSize = 50
                for start in stride(from: 0, to: moves.count, by: batchSize) {
                    try Task.checkCancellation()
                    guard listener == service.listenerKey, generation == playlistsGeneration,
                          isPlaylistReorderable(browseId) else { throw CancellationError() }
                    let batch = Array(moves[start...].prefix(batchSize))
                    try await editor.movePlaylistItems(playlistId: playlistId, moves: batch)
                }
                guard listener == service.listenerKey, generation == playlistsGeneration else { throw CancellationError() }
                libraryStale = true
            }
            // An older page continuation must not append tracks to the new order.
            pageGeneration[browseId, default: 0] += 1
            loadingPages.remove(browseId)
            updatePage(browseId) { $0.songs = .success(updated) }
            service.reorderDownloadedCollection(browseId, videoIds: updated.map(\.videoId))
            notify(L10n.playlistReordered, AppSymbol.check)
        } catch {
            if !(error is CancellationError) { collectionsLog.error("Playlist reorder failed: \(error.localizedDescription)") }
            throw error
        }
    }

    private struct PlaylistRemoval: Hashable {
        let browseId: String
        let entry: PlaylistEntryRef
        let generation: Int
    }
    @ObservationIgnored private var pendingPlaylistRemovals: Set<PlaylistRemoval> = []

    /// Keep the selected occurrence visible until YouTube Music confirms its removal.
    func removeFromPlaylist(_ browseId: String, song: Song) async {
        guard service.isSignedIn, let listener = service.listenerKey,
              let playlist = editablePlaylist(browseId),
              let setVideoId = song.setVideoId, !setVideoId.isEmpty, !song.videoId.isEmpty else {
            notify(L10n.tr("remove_from_playlist_failed"), AppSymbol.error)
            return
        }
        let entry = PlaylistEntryRef(setVideoId: setVideoId, videoId: song.videoId)
        let removal = PlaylistRemoval(browseId: browseId, entry: entry, generation: playlistsGeneration)
        guard pendingPlaylistRemovals.insert(removal).inserted else { return }
        defer { pendingPlaylistRemovals.remove(removal) }
        do {
            try await service.removeFromPlaylist(playlistId: playlist.playlistId, entries: [entry])
        } catch {
            guard removal.generation == playlistsGeneration, listener == service.listenerKey else { return }
            collectionsLog.error("Playlist song removal failed: \(error.localizedDescription, privacy: .private)")
            notify(L10n.tr("remove_from_playlist_failed"), AppSymbol.error)
            return
        }
        guard removal.generation == playlistsGeneration, listener == service.listenerKey else { return }
        libraryStale = true
        updatePage(browseId) { page in
            guard let songs = page.songs.value else { return }
            page.songs = .success(songs.filter { $0.setVideoId != entry.setVideoId || $0.videoId != entry.videoId })
        }
    }

    /// A native add-to-playlist shelf can arrive even if the header omitted its ownership flag.
    /// This permits adding only the supplied suggestions, without granting rename or delete.
    private func acceptsSuggestions(_ browseId: String) -> Bool {
        if LocalBrowseID.isLocal(browseId) { return service.localPlaylist(browseId) != nil }
        guard service.isSignedIn, playlistsListener == service.listenerKey,
              browseId != YTMusicRepository.likedMusicBrowseId else { return false }
        return playlistOwned[browseId] ?? nativeSuggestionPlaylists.contains(browseId)
    }

    /// Move the suggestion only after the local write or YouTube edit succeeds.
    func addSuggestedSong(_ browseId: String, song: Song) async {
        guard let page = pages[browseId], page.type == .playlist,
              page.suggestedSongs.contains(where: { $0.videoId == song.videoId }),
              pendingPlaylistAdds[browseId, default: []].insert(song.videoId).inserted else { return }
        defer {
            pendingPlaylistAdds[browseId]?.remove(song.videoId)
            if pendingPlaylistAdds[browseId]?.isEmpty == true { pendingPlaylistAdds[browseId] = nil }
        }
        let listener = service.listenerKey
        let generation = pageGeneration[browseId]
        do {
            if service.localPlaylist(browseId) != nil {
                try service.appendLocalSong(song, to: browseId)
                appendToOpenPlaylist(browseId, song: song, setVideoId: nil)
                return
            }
            guard acceptsSuggestions(browseId) else { return }
            let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
            let added = try await service.addToPlaylist(playlistId: playlistId, videoIds: [song.videoId])
            guard service.listenerKey == listener, acceptsSuggestions(browseId) else { return }
            libraryStale = true
            if pageGeneration[browseId] == generation {
                appendToOpenPlaylist(browseId, song: song, setVideoId: added[song.videoId])
            }
            onPlaylistChanged(browseId, page.title, page.thumbnailUrl)
        } catch {
            guard !(error is CancellationError) else { return }
            collectionsLog.error("Adding playlist suggestion failed: \(error.localizedDescription)")
            if listener == service.listenerKey, pageGeneration[browseId] == generation {
                notify(LocalBrowseID.isLocal(browseId) ? L10n.tr("playlist_save_failed") : L10n.failed, AppSymbol.error)
            }
        }
    }

    /// Puts `song` at the end of the open playlist page — where YouTube puts it. An empty playlist
    /// counts as open (its "No tracks here" is replaced); a failed or loading page is left alone.
    private func appendToOpenPlaylist(_ browseId: String, song: Song, setVideoId: String?) {
        updatePage(browseId) { page in
            let songs: [Song]
            switch page.songs {
            case .success(let loaded): songs = loaded
            case .error(let message) where message == L10n.noTracksHere: songs = []
            default: return
            }
            page.suggestedSongs = PlaylistSuggestions.merge([page.suggestedSongs], excluding: [song], limit: .max)
            guard !songs.contains(where: { $0.videoId == song.videoId }) else { return }
            var row = song
            row.setVideoId = setVideoId
            if row.thumbnailUrl == nil { row.thumbnailUrl = page.thumbnailUrl }
            page.songs = .success(songs + [row])
        }
    }

    /// Recheck the active profile and ownership on both sides of a network request.
    private func editor(for playlist: UserPlaylist, listener: String) throws -> any PlaylistEditing {
        guard service.isSignedIn, service.listenerKey == listener,
              editablePlaylist(playlist.browseId) != nil, let editor = service.playlistEditor else {
            throw InnerTubeError.refused(L10n.playlistNoLongerEditable)
        }
        return editor
    }

    func playlistMetadata(_ playlist: UserPlaylist, listener: String) async -> PlaylistMetadata? {
        do {
            let editor = try editor(for: playlist, listener: listener)
            let metadata = try await editor.playlistMetadata(playlistId: playlist.playlistId)
            try Task.checkCancellation()
            _ = try self.editor(for: playlist, listener: listener)
            return metadata
        } catch {
            if !(error is CancellationError) { collectionsLog.error("Could not load playlist details: \(error.localizedDescription)") }
            return nil
        }
    }

    func updatePlaylist(_ playlist: UserPlaylist, listener: String, from original: PlaylistMetadata,
                        to draft: PlaylistMetadata) async -> Bool {
        guard original != draft, !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        do {
            let editor = try editor(for: playlist, listener: listener)
            try await editor.updatePlaylist(playlistId: playlist.playlistId, from: original, to: draft)
            _ = try self.editor(for: playlist, listener: listener)
            if original.title != draft.title { applyPlaylistTitle(draft.title, to: playlist) }
            if original.description != draft.description {
                updatePage(playlist.browseId) { $0.description = draft.description }
            }
            libraryStale = true
            return true
        } catch {
            if !(error is CancellationError) { collectionsLog.error("Could not update playlist: \(error.localizedDescription)") }
            return false
        }
    }

    /// Renames a playlist and restates the name everywhere it is drawn: the picker, the library
    /// card, and its open page.
    func renamePlaylist(_ playlist: UserPlaylist, to title: String) async {
        guard service.isSignedIn else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.title else { return }
        let listener = service.listenerKey
        do {
            try await service.renamePlaylist(playlistId: playlist.playlistId, title: name)
            guard listener == service.listenerKey else { return }
            applyPlaylistTitle(name, to: playlist)
            libraryStale = true
        } catch {
            collectionsLog.error("Could not rename playlist: \(error.localizedDescription)")
        }
    }

    private func applyPlaylistTitle(_ name: String, to playlist: UserPlaylist) {
        playlists = playlists.map { entry in
            guard entry.playlistId == playlist.playlistId else { return entry }
            var renamed = entry
            renamed.title = name
            return renamed
        }
        editPlaylistShelf { items in
            items.map { item in
                guard item.browseId == playlist.browseId else { return item }
                var renamed = item
                renamed.title = name
                return renamed
            }
        }
        updatePage(playlist.browseId) { $0.title = name }
    }

    func deleteLocalPlaylist(_ browseId: String) {
        do {
            try service.deleteLocalPlaylist(browseId)
            pages[browseId] = nil
            closePages(browseId)
        } catch {
            collectionsLog.error("Deleting imported playlist failed: \(error.localizedDescription)")
            notify(L10n.tr("playlist_save_failed"), AppSymbol.error)
        }
    }

    func deletePlaylist(_ playlist: UserPlaylist) async {
        let browseId = playlist.browseId
        guard service.isSignedIn, let listener = service.listenerKey,
              editablePlaylist(browseId)?.playlistId == playlist.playlistId else {
            notify(L10n.tr("playlist_delete_failed"), AppSymbol.error)
            return
        }
        guard deletingPlaylists.insert(browseId).inserted else { return }
        let generation = playlistsGeneration
        defer {
            if generation == playlistsGeneration { deletingPlaylists.remove(browseId) }
        }
        do {
            try await service.deletePlaylist(playlistId: playlist.playlistId)
        } catch is CancellationError {
            return
        } catch {
            guard generation == playlistsGeneration, listener == service.listenerKey else { return }
            collectionsLog.error("Deleting remote playlist failed: \(error.localizedDescription, privacy: .private)")
            notify(L10n.tr("playlist_delete_failed"), AppSymbol.error)
            return
        }
        guard generation == playlistsGeneration, listener == service.listenerKey else { return }
        playlists.removeAll { $0.playlistId == playlist.playlistId }
        editPlaylistShelf { items in items.filter { $0.browseId != browseId } }
        // Ignore any page or continuation response still in flight when the deletion succeeded.
        pageGeneration[browseId, default: 0] += 1
        loadingPages.remove(browseId)
        incompletePages.remove(browseId)
        playlistOwned[browseId] = nil
        pages[browseId] = nil
        closePages(browseId)
        libraryStale = true
    }

    // MARK: - Pages

    /// The album, artist and playlist pages that are open, by browse id.
    private(set) var pages: [String: DetailPage] = [:]
    @ObservationIgnored private var pageGeneration: [String: Int] = [:]
    private(set) var loadingPages: Set<String> = []
    /// Remains set after an interrupted continuation, even when the loading task has finished.
    private(set) var incompletePages: Set<String> = []
    /// Pages whose songs could not be fetched, as opposed to pages with none: those offer Retry.
    private(set) var failedPages: Set<String> = []

    func isPageLoading(_ browseId: String) -> Bool { loadingPages.contains(browseId) }

    func page(_ browseId: String) -> DetailPage? { pages[browseId] }

    private func updatePage(_ browseId: String, _ change: (inout DetailPage) -> Void) {
        guard var page = pages[browseId] else { return }
        change(&page)
        pages[browseId] = page
    }

    /// Opens a page: drawn at once from what the card or row knew, then filled in (MainViewModel's
    /// `openDetail`), and a long track list followed to its end behind the reader (`fillIn`).
    func openPage(_ browseId: String, seed: BrowseItem?, type fallback: BrowseType) async {
        let type = BrowseType.of(browseId: browseId, fallback: seed?.type ?? fallback)
        let generation = (pageGeneration[browseId] ?? 0) + 1
        pageGeneration[browseId] = generation
        incompletePages.remove(browseId)
        failedPages.remove(browseId)
        loadingPages.insert(browseId)
        defer {
            if pageGeneration[browseId] == generation {
                loadingPages.remove(browseId)
            }
        }
        let title = seed?.title ?? pages[browseId]?.title ?? ""
        let subtitle = seed?.subtitle ?? pages[browseId]?.subtitle ?? ""
        let thumbnail = seed?.thumbnailUrl ?? pages[browseId]?.thumbnailUrl
        pages[browseId] = DetailPage(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)
        if SpotifyPage.isPage(browseId) {
            await runSpotifyPage(browseId) { await openSpotifyPage(browseId, generation: generation) }
            return
        }

        var loaded = DetailPage(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)
        let listener = service.listenerKey
        var nativeSuggestions: [Song] = []
        nativeSuggestionPlaylists.remove(browseId)
        var more: String?
        var failed = false
        if browseId.hasPrefix(LocalBrowseID.devicePlaylistPrefix) {
            // As MainViewModel's localPageState: read here, never asked of YouTube.
            if let playlist = devicePlaylists.playlist(browseId) {
                Self.show(playlist, on: &loaded)
            } else if let local = service.localPlaylist(browseId) {
                if loaded.title.isEmpty { loaded.title = local.title }
                if loaded.thumbnailUrl == nil { loaded.thumbnailUrl = local.thumbnailUrl ?? local.songs.first?.thumbnailUrl }
                loaded.songs = local.songs.isEmpty ? .error(L10n.noTracksHere) : .success(local.songs.withArtwork(loaded.thumbnailUrl))
            } else {
                loaded.songs = .error(L10n.noTracksHere)
            }
        } else if let downloaded = service.downloadedPlaylistSongs(browseId) {
            loaded.songs = downloaded.isEmpty ? .error(L10n.downloadedPlaylistEmpty) : .success(downloaded)
        } else if type == .artist {
            do {
                let artist = try await service.artistPage(browseId)
                loaded.sections = artist.sections
                if let art = artist.thumbnailUrl { loaded.thumbnailUrl = art }
                if let name = artist.name, !name.isEmpty { loaded.title = name }
                loaded.description = artist.description
                loaded.subscriberCountText = artist.subscriberCountText
                loaded.monthlyListenerCount = artist.monthlyListenerCount
                loaded.subscription = artist.subscription
                loaded.songs = artist.songs.isEmpty ? .error(L10n.noTracksHere) : .success(artist.songs.withArtwork(thumbnail ?? artist.thumbnailUrl))
            } catch is CancellationError {
                return
            } catch {
                loaded.songs = .error(error.localizedDescription)
                failed = true
            }
        } else {
            do {
                let first = try await service.browseSongs(browseId)
                guard pageGeneration[browseId] == generation, listener == service.listenerKey else { return }
                if let owned = first.owned { setPlaylistOwned(browseId, owned, askedBy: listener) }
                if let header = first.header {
                    // A song's menu opens its album with the song's own title when it doesn't know the album's.
                    if title.isEmpty || (type == .album && !header.title.isEmpty) { loaded.title = header.title }
                    // Album cards often carry only the artist; the header adds the year.
                    if type == .album, !header.subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    } else if subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    }
                    if thumbnail == nil { loaded.thumbnailUrl = header.thumbnailUrl }
                }
                loaded.description = first.description
                nativeSuggestions = first.suggested
                more = first.continuation
                if first.songs.isEmpty && more == nil {
                    loaded.songs = .error(L10n.noTracksHere)
                } else {
                    loaded.library = first.library
                    loaded.songs = .success(first.songs.withArtwork(loaded.thumbnailUrl))
                }
            } catch is CancellationError {
                return
            } catch {
                loaded.songs = .error(error.localizedDescription)
                failed = true
            }
        }
        guard pageGeneration[browseId] == generation else { return }
        if failed { failedPages.insert(browseId) }
        pages[browseId] = loaded
        showNativeSuggestions(browseId, native: nativeSuggestions)
        var complete = true
        if let more {
            incompletePages.insert(browseId)
            let collected = await fillIn(browseId, token: more, generation: generation, suggestions: nativeSuggestions)
            guard pageGeneration[browseId] == generation, listener == service.listenerKey else { return }
            if pages[browseId]?.songs.value?.isEmpty == true {
                updatePage(browseId) { $0.songs = .error(L10n.noTracksHere) }
            }
            if let collected {
                incompletePages.remove(browseId)
                nativeSuggestions = collected
            } else {
                complete = false
            }
        }
        guard type == .playlist, pageGeneration[browseId] == generation, listener == service.listenerKey,
              let finalPage = pages[browseId] else { return }
        if complete, let songs = finalPage.songs.value { onPlaylistLoaded(browseId, finalPage, songs) }
        let songs = finalPage.songs.value ?? []
        let native = PlaylistSuggestions.merge([nativeSuggestions], excluding: songs, limit: .max)
        if !native.isEmpty, service.isSignedIn {
            dropAnotherListenersPlaylists()
            nativeSuggestionPlaylists.insert(browseId)
        }
        guard acceptsSuggestions(browseId) else { return }
        if !native.isEmpty {
            updatePage(browseId) { $0.suggestedSongs = native.withArtwork($0.thumbnailUrl) }
            return
        }
        // Every suggestion YouTube sent was a duplicate of a track. What the shelf showed as it
        // arrived goes, so the radio fallback can supply suggestions of its own.
        updatePage(browseId) { $0.suggestedSongs = [] }
        let seeds = PlaylistSuggestions.seeds(from: songs)
        guard !seeds.isEmpty else { return }
        let stations = await service.suggestionStations(for: seeds)
        guard !Task.isCancelled, pageGeneration[browseId] == generation, listener == service.listenerKey,
              acceptsSuggestions(browseId) else { return }
        updatePage(browseId) { page in
            guard let current = page.songs.value, page.suggestedSongs.isEmpty else { return }
            page.suggestedSongs = PlaylistSuggestions.merge(stations, excluding: current).withArtwork(page.thumbnailUrl)
        }
    }

    /// Shows the suggestions YouTube sent for the open playlist page as each response carrying
    /// them lands — nothing is held back for a later page that may never arrive. A shelf that
    /// arrived without the ownership flag still counts as native, which is what lets its rows be
    /// added.
    private func showNativeSuggestions(_ browseId: String, native: [Song]) {
        guard !native.isEmpty, let page = pages[browseId], page.type == .playlist,
              let songs = page.songs.value else { return }
        let songIds = Set(songs.map(\.videoId))
        var shown = Set(page.suggestedSongs.map(\.videoId))
        let fresh = native.filter { !songIds.contains($0.videoId) && shown.insert($0.videoId).inserted }
        guard !fresh.isEmpty else { return }
        if service.isSignedIn {
            dropAnotherListenersPlaylists()
            nativeSuggestionPlaylists.insert(browseId)
        }
        guard acceptsSuggestions(browseId) else { return }
        updatePage(browseId) { $0.suggestedSongs += fresh.withArtwork($0.thumbnailUrl) }
    }

    /// Display tracks as they arrive, and the suggestions each successful page carries — a
    /// suggestion a later page reveals as a track of the playlist comes off the shelf with the
    /// track. `suggestions` seeds the shelf with what the first page carried. Follow even duplicate pages
    /// until the tokens run out. A repeated token or failed request leaves the read partial.
    private func fillIn(_ browseId: String, token: String, generation: Int, suggestions native: [Song]) async -> [Song]? {
        var next: String? = token
        let listener = service.listenerKey
        var seen = Set<String>()
        var suggestions = native
        var suggestedIds = Set(native.map(\.videoId))
        do {
            while let current = next {
                try Task.checkCancellation()
                guard !current.isEmpty, seen.insert(current).inserted else {
                    throw InnerTubeError.missingData(L10n.couldntLoadTracks)
                }
                let fetched = try await service.moreSongs(current)
                guard pageGeneration[browseId] == generation, listener == service.listenerKey, let page = pages[browseId],
                      let existing = page.songs.value else { return nil }
                var known = Set(existing.map(\.videoId))
                let added = fetched.songs.filter { known.insert($0.videoId).inserted }.withArtwork(page.thumbnailUrl)
                let addedSuggestions = fetched.suggested
                    .filter { !known.contains($0.videoId) && suggestedIds.insert($0.videoId).inserted }
                suggestions += addedSuggestions
                if !added.isEmpty {
                    updatePage(browseId) { page in
                        page.songs = .success(existing + added)
                        if !page.suggestedSongs.isEmpty {
                            let landed = Set(added.map(\.videoId))
                            page.suggestedSongs.removeAll { landed.contains($0.videoId) }
                        }
                    }
                }
                showNativeSuggestions(browseId, native: addedSuggestions)
                next = fetched.continuation
            }
            return suggestions
        } catch {
            if !Task.isCancelled { collectionsLog.error("Playlist continuation failed: \(error.localizedDescription)") }
            return nil
        }
    }

    // MARK: - Spotify pages

    /// Each Spotify page's tracks, once every one of them is read: what its rows are matched from
    /// and what its Import sends.
    @ObservationIgnored private var spotifyTracks: [String: [SpotifyLibraryTrack]] = [:]
    /// The newest run reading or matching each Spotify page, while it is at work.
    private var spotifyRuns: [String: Int] = [:]
    @ObservationIgnored private var lastSpotifyRun = 0

    /// Whether a Spotify page's pending rows are being worked on. False once a YouTube network block
    /// or leaving the page has stopped it, until the page is shown again.
    func isMatchingSpotifyPage(_ browseId: String) -> Bool { spotifyRuns[browseId] != nil }

    /// Marks the page as being matched while `work` runs. A run that was left and ends late doesn't
    /// clear the mark of the one that followed it.
    private func runSpotifyPage(_ browseId: String, _ work: () async -> Void) async {
        lastSpotifyRun += 1
        let run = lastSpotifyRun
        spotifyRuns[browseId] = run
        await work()
        if spotifyRuns[browseId] == run { spotifyRuns[browseId] = nil }
    }

    /// A Spotify playlist's page (MainViewModel's `openSpotifyPage`): Spotify's rows as each page of
    /// them is read, then each matched to its YouTube Music song. The full-size cover replaces the
    /// list's thumbnail when it comes, with Spotify's header pictures when there are any.
    private func openSpotifyPage(_ browseId: String, generation: Int) async {
        let playlistId = String(browseId.dropFirst(SpotifyPage.prefix.count))
        spotifyTracks[browseId] = nil
        Task { [weak self] in
            guard let artwork = try? await self?.service.spotifyArtwork(playlistId) else { return }
            guard let self, self.pageGeneration[browseId] == generation else { return }
            self.updatePage(browseId) {
                $0.thumbnailUrl = artwork.cover ?? $0.thumbnailUrl
                $0.wideHeaderUrl = artwork.wide
                $0.tallHeaderUrl = artwork.tall
            }
        }
        let tracks: [SpotifyLibraryTrack]
        do {
            tracks = try await service.spotifyTracks(playlistId) { [weak self] soFar in
                guard let self, self.pageGeneration[browseId] == generation else { return }
                self.updatePage(browseId) { $0.songs = .success(soFar.map(SpotifyPage.pendingSong)) }
            }
        } catch {
            // A page left while it loaded keeps what it had; coming back reads it again.
            guard !Task.isCancelled, pageGeneration[browseId] == generation else { return }
            updatePage(browseId) { $0.songs = .error(error.localizedDescription) }
            failedPages.insert(browseId)
            return
        }
        guard pageGeneration[browseId] == generation else { return }
        guard !tracks.isEmpty else {
            updatePage(browseId) { $0.songs = .error(L10n.spotifyEmptyTracks) }
            return
        }
        spotifyTracks[browseId] = tracks
        await matchSpotifyRows(browseId, generation: generation)
    }

    /// Matches every row still pending, six searches at a time, and swaps each in place: the
    /// matcher's song (taking the Spotify cover when it has none), or a missing row. No search
    /// starts once the page is reopened or left, and a row is replaced only while it is still that
    /// track's pending row in this run.
    private func matchSpotifyRows(_ browseId: String, generation: Int) async {
        guard let tracks = spotifyTracks[browseId] else { return }
        let rows = pages[browseId]?.songs.value ?? []
        let waiting = tracks.indices.filter { rows.indices.contains($0) && rows[$0].videoId == SpotifyPage.pendingPrefix + tracks[$0].id }
        let search: SpotifyImport.Search = { [service] query in try await service.searchSongs(query) }
        do {
            try await withThrowingTaskGroup(of: (Int, Song?).self) { group in
                var next = 0
                var running = 0
                while true {
                    while running < 6, next < waiting.count, pageGeneration[browseId] == generation, !Task.isCancelled {
                        let index = waiting[next]
                        let target = SpotifyPage.target(tracks[index])
                        group.addTask { (index, try await SpotifyImport.match(target, search: search)) }
                        next += 1
                        running += 1
                    }
                    guard let answer = try await group.next() else { return }
                    let (index, match) = answer
                    running -= 1
                    let track = tracks[index]
                    guard pageGeneration[browseId] == generation, !Task.isCancelled,
                          var current = pages[browseId]?.songs.value, current.indices.contains(index),
                          current[index].videoId == SpotifyPage.pendingPrefix + track.id else { continue }
                    if var match {
                        if match.thumbnailUrl == nil { match.thumbnailUrl = track.imageUrl }
                        current[index] = match
                    } else {
                        current[index] = SpotifyPage.missingSong(track)
                    }
                    updatePage(browseId) { $0.songs = .success(current) }
                }
            }
        } catch {
            // A YouTube network block or the page being left: the rows not yet matched stay pending,
            // and are matched when the page is shown again.
        }
    }

    /// A Spotify page shown again after it was left (a page pushed over it, another tab): read again
    /// if it was left before its tracks were all in, else its pending rows matched.
    func resumeSpotifyPage(_ browseId: String) async {
        guard SpotifyPage.isPage(browseId), let generation = pageGeneration[browseId],
              let songs = pages[browseId]?.songs, songs.errorMessage == nil else { return }
        if spotifyTracks[browseId] == nil {
            await openPage(browseId, seed: nil, type: .playlist)
        } else {
            await runSpotifyPage(browseId) { await matchSpotifyRows(browseId, generation: generation) }
        }
    }

    /// A Spotify page's tracks as an import takes them, under the page's name; nil until every
    /// track is read.
    func spotifyPlaylist(_ browseId: String) -> SpotifyPlaylistImporter.Playlist? {
        guard let tracks = spotifyTracks[browseId], let page = pages[browseId] else { return nil }
        return SpotifyPlaylistImporter.Playlist(name: page.title, tracks: tracks.map { .init(title: $0.title, artist: $0.artist) })
    }

    /// Saves the release to the library or takes it out — optimistic, rolled back if YouTube
    /// refuses; a page YouTube never offered to save has no control and this is a no-op.
    func toggleLibrary(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.library else { return }
        let target = !current.saved
        updatePage(browseId) { $0.library?.saved = target }
        do {
            try await service.setSaved(playlistId: current.playlistId, saved: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.library?.saved = current.saved }
        }
    }

    /// Subscribes to the artist or unsubscribes, the same way. Surviving a refresh is YouTube's:
    /// the page read afterwards states the new answer.
    func toggleSubscription(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.subscription else { return }
        let target = !current.subscribed
        updatePage(browseId) { $0.subscription?.subscribed = target }
        do {
            try await service.setSubscribed(channelId: current.channelId, subscribed: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.subscription?.subscribed = current.subscribed }
        }
    }

    // MARK: - Likes

    /// The open track menu's account state; nil while it is fetched.
    private(set) var songMenu: SongMenu?

    /// Loads the account state behind an opening track menu. A stated LIKE or DISLIKE is taken; the
    /// watch queue's silence is not read as "not liked" (MainViewModel's `loadSongMenu`).
    func loadSongMenu(_ videoId: String) async {
        menuGeneration += 1
        let mine = menuGeneration
        songMenu = nil
        guard service.isSignedIn else { return }
        do {
            let menu = try await service.songMenu(videoId: videoId)
            guard mine == menuGeneration else { return }
            songMenu = menu
            likeState.rememberStated(menu.likeStatus, for: videoId)
        } catch {
            if !(error is CancellationError) {
                collectionsLog.error("Failed loading song menu for \(videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// What a rating change does beyond the rating (MainViewModel's `setLike`): Liked Music is out of
    /// date; a song no longer liked leaves the lists that exist because it was; and clearing the
    /// heart also takes the song out of the library, since liking and saving are two flags on
    /// YouTube's side and clearing one would leave it saved with no way left to reach it.
    func ratingChanged(_ videoId: String, from previous: LikeStatus, to status: LikeStatus) async {
        guard service.isSignedIn, previous != status else { return }
        libraryStale = true
        if status != .like { dropFromLikedLists(videoId) }
        if previous == .like && status == .indifferent { await forgetFromLibrary(videoId) }
    }

    private func dropFromLikedLists(_ videoId: String) {
        if var page = library.value, page.likedSongs.contains(where: { $0.videoId == videoId }) {
            page.likedSongs.removeAll { $0.videoId == videoId }
            library = .success(page)
        }
        updatePage(YTMusicRepository.likedMusicBrowseId) { page in
            guard let songs = page.songs.value else { return }
            page.songs = .success(songs.filter { $0.videoId != videoId })
        }
    }

    @discardableResult
    private func forgetFromLibrary(_ videoId: String) async -> Bool {
        guard let menu = try? await service.songMenu(videoId: videoId), menu.inLibrary,
              let token = menu.removeFromLibraryToken else { return false }
        guard (try? await service.setLibraryStatus(token: token)) != nil else { return false }
        if songMenu != nil { songMenu?.inLibrary = false }
        return true
    }

    // MARK: - Replay

    /// Replay's headline cards at the top of the Library; empty until there is listening to show.
    private(set) var replayCards: [ReplayHeroCard] = []
    private(set) var replayMemberSince: String?

    func loadReplay() async {
        let loaded = await service.replayCards()
        replayCards = loaded.cards
        replayMemberSince = loaded.memberSince
    }

    // MARK: - History

    private var historyPage: LoadState<InnerTubeParser.HistoryPage> = .loading
    private var historyListener: String?
    private struct HistoryRemoval: Hashable {
        let listener: String
        let videoId: String
    }
    private var pendingRemovals: [HistoryRemoval: Task<Void, Never>] = [:]

    /// Hide pending rows without changing their order. Failed writes simply reveal them again.
    var history: LoadState<[Song]> {
        guard historyListener == service.listenerKey else { return .loading }
        guard let page = historyPage.value, let listener = historyListener else {
            return historyPage.map(\.songs)
        }
        let songs = page.songs.filter { pendingRemovals[HistoryRemoval(listener: listener, videoId: $0.videoId)] == nil }
        return songs.isEmpty ? .error(L10n.historyEmpty) : .success(songs)
    }

    func canRemoveFromHistory(_ song: Song) -> Bool {
        guard service.isSignedIn, let listener = historyListener, listener == service.listenerKey,
              historyPage.value?.removalTokens[song.videoId] != nil else { return false }
        return pendingRemovals[HistoryRemoval(listener: listener, videoId: song.videoId)] == nil
    }

    func removeFromHistory(_ song: Song) {
        guard canRemoveFromHistory(song), let listener = historyListener, let editor = service.historyEditor,
              let token = historyPage.value?.removalTokens[song.videoId] else { return }
        let removal = HistoryRemoval(listener: listener, videoId: song.videoId)
        pendingRemovals[removal] = Task {
            defer { pendingRemovals[removal] = nil }
            guard service.listenerKey == listener else { return }
            do {
                try await editor.removeFromHistory(token: token)
                guard historyListener == listener, var page = historyPage.value else { return }
                page.songs.removeAll { $0.videoId == song.videoId }
                page.removalTokens[song.videoId] = nil
                historyPage = .success(page)
            } catch {
                guard !(error is CancellationError), service.listenerKey == listener else { return }
                collectionsLog.error("History removal failed: \(error.localizedDescription, privacy: .private)")
                notify(L10n.removeFromHistoryFailed, AppSymbol.error)
            }
        }
    }

    /// Loaded on each visit: a page whose subject is what happened most recently must not open on
    /// the state it was in last time.
    func loadHistory() async {
        historyGeneration += 1
        let mine = historyGeneration
        historyListener = service.listenerKey
        guard service.isSignedIn else {
            historyPage = .error(L10n.historySignInRequired)
            return
        }
        let listener = historyListener
        historyPage = .loading
        // Reopening History during a write must not fetch the pre-removal list.
        for (removal, task) in pendingRemovals where removal.listener == listener {
            await task.value
        }
        guard mine == historyGeneration, listener == service.listenerKey, !Task.isCancelled else { return }
        let next: LoadState<InnerTubeParser.HistoryPage>
        do {
            let page: InnerTubeParser.HistoryPage
            if let editor = service.historyEditor {
                page = try await editor.historyPage()
            } else {
                page = InnerTubeParser.HistoryPage(songs: try await service.history())
            }
            next = page.songs.isEmpty ? .error(L10n.historyEmpty) : .success(page)
        } catch is CancellationError {
            return
        } catch {
            collectionsLog.error("History fetch failed: \(error.localizedDescription, privacy: .public)")
            next = .error(error.localizedDescription)
        }
        if mine == historyGeneration, listener == service.listenerKey { historyPage = next }
    }

    // MARK: - Whole releases

    /// A page or held Local Music group supplies its own rows. A local group shares the folder's
    /// browse ID, so the supplied songs are the only source for its playback actions.
    @ObservationIgnored var pageMenuContext: (browseId: String, songs: [Song])?

    /// Hands `action` the release's whole track list (MainActivity's `withBrowseSongs`): the rows
    /// already in hand, or the full listing fetched for a card whose page was never opened. Album
    /// rows are stamped with the album's name and every row with where it was queued from.
    func songs(for item: BrowseItem, known: [Song], sort: SongSort = .default) async -> Result<[Song], BrowseSongsError> {
        let songs: [Song]
        if !known.isEmpty, SpotifyPage.isPage(item.browseId) || (!incompletePages.contains(item.browseId) && !isPageLoading(item.browseId)) {
            songs = known
        } else if let playlist = devicePlaylists.playlist(item.browseId) {
            guard !playlist.songs.isEmpty else { return .failure(.message(L10n.spotifyImportEmptyPlaylist)) }
            songs = playlist.songs
        } else if let local = service.localSongs(item.browseId) {
            guard !local.isEmpty else { return .failure(.message(L10n.noTracksHere)) }
            songs = local
        } else if LocalBrowseID.isLocal(item.browseId) || SpotifyPage.isPage(item.browseId) {
            // A Spotify page's playable songs are only the ones its own rows have matched.
            return .failure(.message(L10n.noTracksHere))
        } else {
            do {
                let listener = service.listenerKey
                let complete = try await service.allSongs(item.browseId)
                try Task.checkCancellation()
                guard listener == service.listenerKey, !complete.isEmpty else {
                    return .failure(.message(L10n.couldntLoadTracks))
                }
                songs = complete.sortedForDetail(sort).withArtwork(item.thumbnailUrl)
            } catch {
                if !Task.isCancelled { collectionsLog.error("Loading release tracks failed: \(error.localizedDescription)") }
                let message = error.localizedDescription
                return .failure(.message(message.isEmpty ? L10n.couldntLoadTracks : message))
            }
        }
        return .success(songs.map { song in
            var stamped = song
            if item.type == .album, stamped.albumName == nil { stamped.albumName = item.title }
            stamped.playbackSource = item.title
            stamped.playbackSourceType = .browse
            stamped.playbackSourceId = item.browseId
            return stamped
        })
    }

    enum BrowseSongsError: Error, Equatable {
        case message(String)

        var text: String {
            switch self {
            case .message(let text): return text
            }
        }
    }

    @ObservationIgnored private var spotifyDownloads = Set<String>()

    func downloadSpotifyPlaylist(_ item: BrowseItem, sort: SongSort, sessionIsCurrent: () -> Bool) async {
        let id = item.browseId
        guard sessionIsCurrent(), spotifyDownloads.insert(id).inserted else { return }
        defer { spotifyDownloads.remove(id) }
        let generation = pageGeneration[id]
        while isMatchingSpotifyPage(id) {
            guard sessionIsCurrent(), !Task.isCancelled, generation == pageGeneration[id] else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        guard sessionIsCurrent(), generation == pageGeneration[id], let rows = pages[id]?.songs.value,
              !rows.contains(where: \.isSpotifyPending), !rows.playable.isEmpty else {
            notify(L10n.couldntLoadTracks, AppSymbol.error)
            return
        }
        if case .success(let matches) = await songs(for: item, known: rows.playable.sortedForDetail(sort), sort: sort),
           sessionIsCurrent(), !Task.isCancelled {
            downloadAll(matches, item: item)
            if matches.count < rows.count { notify(L10n.spotifyImportUnmatched(rows.count - matches.count), AppSymbol.error) }
        }
    }

    func downloadAll(_ songs: [Song], item: BrowseItem) {
        let rows = songs.withArtwork(item.thumbnailUrl)
        let target = item.type == .artist ? nil : DownloadTarget(
            id: item.browseId, title: item.title, subtitle: item.subtitle,
            thumbnailUrl: item.thumbnailUrl, playlist: item.type == .playlist
        )
        enqueueDownloads(rows, target)
    }

    /// One track (the song menu's Download row).
    func download(_ song: Song) {
        enqueueDownloads([song], nil)
    }
}

extension AppRoute {
    /// The browse id a page route shows, for closing a deleted playlist's page.
    var browseId: String? {
        switch self {
        case .album(let id, _), .playlist(let id, _), .artist(let id, _): return id
        default: return nil
        }
    }
}
