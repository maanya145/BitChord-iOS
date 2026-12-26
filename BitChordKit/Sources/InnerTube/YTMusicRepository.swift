import Foundation
import BitChordCore

// Ports data/YtMusicRepository.kt.

/// Finds a track's other version — the catalogue audio of a music video, or the video of a catalogue
/// track — among search candidates.
///
/// Android does this with `TrackMatcher` from the Sources module; InnerTube can't depend on that
/// module, so the app passes its matcher in.
public protocol SongVersionMatching: Sendable {
    /// The search queries to try, most specific first.
    func searchQueries(for song: Song) -> [String]
    /// The candidate that is really `song` (same recording), or nil.
    func bestMatch(among candidates: [Song], for song: Song) -> Song?
    /// The official catalogue audio for a music video when only runtime disagrees (videos carry
    /// visual intros and outros), or nil.
    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song?
}

extension SongVersionMatching {
    public func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? { nil }
}

/// The YouTube Music API as the app uses it: feeds, search, pages, library and account writes.
///
/// Android returned `Result<T>` from every call so the UI could show a real error; here calls are
/// `async throws` (``InnerTubeError`` for Innertube's own failures, `URLError` for transport), and
/// cancellation propagates as `CancellationError` rather than being reported as a failure. A call
/// whose session is rejected (HTTP 401/403) refreshes the session scope once and retries — cookies
/// rotate while the app is alive — but never loops and never signs the listener out.
public final class YTMusicRepository: Sendable {
    public let client: InnerTubeClient
    private let likeState: LikeState?
    private let searchLanguage: @Sendable () -> String?
    private let caches = RepositoryCaches()
    static let log = "InnerTube"

    /// - Parameters:
    ///   - client: the Innertube session to call through.
    ///   - likeState: where liked ids are seeded; nil means ``LikeState/shared``.
    ///   - searchLanguage: the current app language tag, including its script when available.
    public init(client: InnerTubeClient = .shared, likeState: LikeState? = nil,
                searchLanguage: @escaping @Sendable () -> String? = { nil }) {
        self.client = client
        self.likeState = likeState
        self.searchLanguage = searchLanguage
    }

    // MARK: - Home

    /// The core personalised feed, with FEmusic_home's own continuation for ``moreHome(token:)``.
    /// Deliberately independent from the optional shelves below, so it can be painted immediately.
    /// Signed in, the continuation keeps paging into mood mixes and more personalised shelves;
    /// signed out it comes back empty.
    public func home() async throws -> HomeFeed {
        try await home(category: nil)
    }

    /// The server supplies the exact parameters for each category in the Home header.
    public func home(category: HomeChip?) async throws -> HomeFeed {
        try await call(category == nil ? "home" : "home:chip") {
            let home = try await self.client.browse("FEmusic_home", params: category?.params)
            return HomeFeed(
                shelves: InnerTubeParser.parseHome(home, includeVideos: true),
                continuation: InnerTubeParser.continuationToken(home),
                chips: InnerTubeParser.parseHomeChips(home)
            )
        }
    }

    /// "Recently played", rendered independently at the top of the Home page. Nil signed out, and
    /// when the history is empty.
    public func homeRecentlyPlayed() async throws -> HomeShelf? {
        try await call("home:recent") { try await self.recentlyPlayed() }
    }

    /// Extra Home shelves, independently fetchable so each can appear as soon as it arrives.
    public func homeSupplement(browseId: String) async throws -> [HomeShelf] {
        try await call("home:\(browseId)") {
            InnerTubeParser.parseHome(try await self.client.browse(browseId), includeVideos: true)
        }
    }

    public static let homeSupplementBrowseIds = ["FEmusic_new_releases", "FEmusic_explore"]

    /// More Home shelves past ``home()``'s first page, following FEmusic_home's own continuation.
    /// "Recently played" and the supplements are one-shot and don't participate.
    public func moreHome(token: String) async throws -> HomeFeed {
        try await call("home:more") {
            let response = try await self.client.browseContinuation(token)
            return HomeFeed(
                shelves: InnerTubeParser.parseHomeContinuation(response),
                continuation: InnerTubeParser.continuationToken(response)
            )
        }
    }

    /// Signed-in listening history for Top Picks personalization; returns empty when signed out.
    public func recentHistory() async -> [Song] {
        guard await client.isSignedIn else { return [] }
        do {
            return try await fetchHistory()
        } catch {
            if !(error is CancellationError) {
                DebugLog.w(Self.log, "recentHistory failed: \(error.localizedDescription)")
            }
            return []
        }
    }

    /// Mixed for you shelf items (My Supermix, Discover Mix, New Release Mix) when signed in.
    public func mixedForYou() async throws -> [ShelfItem] {
        guard await client.isSignedIn else { return [] }
        return try await call("mixedForYou") {
            InnerTubeParser.parseTwoRowItemsDeep(try await self.client.browse("FEmusic_mixed_for_you"))
        }
    }

    /// Mixed for you items paired with English titles so non-English locales still group mixes reliably.
    public func mixedForYouKeyed() async throws -> [KeyedMix] {
        guard await client.isSignedIn else { return [] }
        return try await call("mixedForYouKeyed") {
            let needsEnglish = await !self.client.currentLanguage.lowercased().hasPrefix("en")
            async let shownTask: [ShelfItem] = InnerTubeParser.parseTwoRowItemsDeep(
                try await self.client.browse("FEmusic_mixed_for_you")
            )
            async let englishTask: [ShelfItem]? = needsEnglish ? self.fetchEnglishMixes() : nil
            let items = try await shownTask
            let englishTitles = await englishTask ?? []
            let byKey = Dictionary(
                englishTitles.map { ($0.browseId ?? $0.title, $0.title) },
                uniquingKeysWith: { first, _ in first }
            )
            return items.map { item in
                KeyedMix(item: item, englishTitle: byKey[item.browseId ?? item.title] ?? item.title)
            }
        }
    }

    private func fetchEnglishMixes() async -> [ShelfItem]? {
        do {
            return InnerTubeParser.parseTwoRowItemsDeep(
                try await client.browse("FEmusic_mixed_for_you", language: "en")
            )
        } catch {
            if !(error is CancellationError) {
                DebugLog.w(Self.log, "mixedForYou in English failed; sorting by shown titles: \(error.localizedDescription)")
            }
            return nil
        }
    }

    /// Tracks of a playlist, artist radio, or artist shuffle target (`next`).
    public func watchQueue(_ target: WatchTarget) async throws -> [Song] {
        try await call("watch:\(target.playlistId)") {
            let response = try await self.client.next(
                playlistId: target.playlistId,
                videoId: target.videoId,
                params: target.params
            )
            return InnerTubeParser.parseWatchQueue(response)
        }
    }

    /// Editorial playlist fetched through `next` with paired official videos mapped to audio tracks.
    public func playlistAsAudio(playlistId: String) async throws -> [Song] {
        try await call("watchAudio:\(playlistId)") {
            let response = try await self.client.nextPlaylist(playlistId)
            return InnerTubeParser.parseWatchQueue(response, preferAudio: true)
        }
    }

    /// Artist landing page (shallow fetch for Home Top Picks without expanding every album carousel).
    public func artistLanding(browseId: String) async throws -> ArtistPage {
        try await call("artistLanding:\(browseId)") {
            InnerTubeParser.parseArtistPage(try await self.client.browse(browseId))
        }
    }

    /// The lead shelf: the account's listening history, newest first.
    ///
    /// YouTube's home already carries a "Listen again", but it ranks by how *often* something has
    /// been played rather than how recently, so it keeps leading with last month's favourites for
    /// days after a change of mood. The history feed reflects a play the moment it's registered.
    private func recentlyPlayed() async throws -> HomeShelf? {
        let songs: [Song]
        if await client.isSignedIn {
            songs = try await fetchHistory()
        } else {
            songs = []
        }
        let recent = Array(songs.distinct(by: \.videoId).prefix(Self.recentLimit))
        if recent.isEmpty { return nil }
        return HomeShelf(
            title: Self.recentTitle,
            items: recent.map { ShelfItem(title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl,
                                          videoId: $0.videoId, browseId: nil, isVideo: $0.isVideo) }
        )
    }

    /// The raw fetch behind the recents shelf and ``history()``: one row per track, newest first.
    /// A track played three times today is three rows in the feed; the dedupe costs the times, which
    /// is fine for "what you have been listening to".
    private func fetchHistory() async throws -> [Song] {
        InnerTubeParser.collectSongsDeep(try await client.browse(Self.historyBrowseId)).distinct(by: \.videoId)
    }

    /// The account's listening history, in the order YouTube Music keeps it — the page opened when
    /// the recents shelf's twenty is not enough.
    public func history() async throws -> [Song] {
        try await call("history") { try await self.fetchHistory() }
    }

    /// History screen only. Recents and recommendation callers never need account actions.
    public func historyPage() async throws -> InnerTubeParser.HistoryPage {
        do {
            return try await call("history:page") {
                InnerTubeParser.parseHistory(try await self.client.browse(Self.historyBrowseId))
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    public func removeFromHistory(token: String) async throws {
        do {
            try await call("history:remove") { try await self.client.sendFeedback(token: token) }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Account listening history for the Recents feed (CarPlay's browse tree); empty signed out.
    public func recents() async throws -> [Song] {
        try await call("recents") {
            if await self.client.isSignedIn, let history = try? await self.fetchHistory(), !history.isEmpty {
                return history
            }
            return []
        }
    }

    /// Recommended discovery tracks for Quick Picks, excluding `excludedIds` (the recents).
    ///
    /// Tried in order until something is left: a "quick picks"/"mix"/"recommend" shelf on Home; every
    /// Home shelf but the first and anything history-flavoured; any Home track; New releases; and
    /// finally whatever was found even if all of it was excluded.
    public func quickPicks(excluding excludedIds: Set<String> = []) async throws -> [Song] {
        try await call("quickPicks") {
            let shelves = (try? await self.client.browse("FEmusic_home")).map(InnerTubeParser.parseHome) ?? []
            func songs(_ shelves: [HomeShelf], excluding: Set<String>) -> [Song] {
                shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        guard let id = item.videoId, !excluding.contains(id) else { return nil }
                        return Song(videoId: id, title: item.title, artist: InnerTubeParser.artistFromSubtitle(item.subtitle), thumbnailUrl: item.thumbnailUrl)
                    }
                }
            }
            if let shelf = shelves.first(where: { shelf in
                ["quick", "pick", "mix", "recommend"].contains { shelf.title.range(of: $0, options: .caseInsensitive) != nil }
            }) {
                let picks = songs([shelf], excluding: excludedIds)
                if !picks.isEmpty { return picks }
            }
            let candidates = shelves.count > 1
                ? shelves.dropFirst().filter { shelf in
                    !["recent", "history", "listen again"].contains { shelf.title.range(of: $0, options: .caseInsensitive) != nil }
                }
                : shelves
            let fromHome = songs(Array(candidates), excluding: excludedIds).distinct(by: \.videoId)
            if !fromHome.isEmpty { return fromHome }

            let allHome = songs(shelves, excluding: []).distinct(by: \.videoId)
            let unique = allHome.filter { !excludedIds.contains($0.videoId) }
            if !unique.isEmpty { return unique }

            let explore = (try? await self.shelves(of: "FEmusic_new_releases")) ?? []
            let fromExplore = songs(explore, excluding: excludedIds).distinct(by: \.videoId)
            if !fromExplore.isEmpty { return fromExplore }

            return allHome.isEmpty ? fromExplore : allHome
        }
    }

    static let historyBrowseId = "FEmusic_history"
    static let recentTitle = "Recents"
    /// Enough to scroll through, short of turning the shelf into the history page.
    static let recentLimit = 20

    private func shelves(of browseId: String) async throws -> [HomeShelf] {
        InnerTubeParser.parseHome(try await client.browse(browseId))
    }

    // MARK: - Explore

    /// The server-defined mood and genre categories shown on Explore.
    public func moodAndGenres() async throws -> [MoodGenreSection] {
        try await call("moods-and-genres") {
            InnerTubeParser.parseMoodAndGenres(try await self.client.browse("FEmusic_moods_and_genres"))
        }
    }

    /// The playlist shelves behind one mood/genre category. Cached: the result also supplies the
    /// category tile's artwork, so a tap on a category whose cover already appeared costs nothing.
    public func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf] {
        let key = "\(browseId):\(params ?? "")"
        if let cached = await caches.moodGenre(key) { return cached }
        let shelves = try await call("mood-genre:\(browseId)") {
            InnerTubeParser.parseHome(try await self.client.browse(browseId, params: params))
        }
        await caches.storeMoodGenre(shelves, for: key)
        return shelves
    }

    /// A category card borrows the first real cover from the playlists it opens.
    public func moodGenreArtwork(browseId: String, params: String?) async throws -> String? {
        try await moodGenreShelves(browseId: browseId, params: params)
            .lazy.flatMap(\.items).compactMap(\.thumbnailUrl).first
    }

    // MARK: - Search

    /// Fetches only the first search page. Publishing it immediately keeps search responsive; the
    /// UI asks ``searchContinuation(token:filter:)`` for later pages as the list nears its end.
    public func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:\(filter.rawValue)") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.search(query, params: filter.params, language: self.searchLanguage()),
                includeVideos: filter == .videos
            ))
        }
    }

    /// The next page of a search, only when the result list needs it.
    public func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:continuation") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.searchContinuation(token, language: self.searchLanguage()),
                includeVideos: filter == .videos
            ))
        }
    }

    /// The first, most relevant page only — for callers that need candidates rather than a
    /// scrolling result screen (autoplay fallbacks, version matching).
    public func search(query: String, filter: SearchFilter) async throws -> [SearchResult] {
        try await searchPage(query: query, filter: filter).rows
    }

    /// What YouTube Music would suggest completing `input` to. Unfiltered on purpose: a suggestion
    /// is a query, and which tab it runs against is the user's to pick afterwards.
    public func searchSuggestions(input: String) async throws -> [String] {
        try await call("suggest") {
            InnerTubeParser.parseSearchSuggestions(try await self.client.searchSuggestions(input, language: self.searchLanguage()))
        }
    }

    /// Live media results for the typeahead phase, so the dropdown can show playable cards beside
    /// the text completions. Deliberately unauthenticated (see
    /// ``InnerTubeClient/searchTypeahead(_:)``); confirmed searches go through
    /// ``searchPage(query:filter:)`` and are recorded properly.
    /// The first page of a filtered search made with no account, for matching many tracks at once
    /// (a Spotify import): the queries stay out of the account's search history, and the account's
    /// listening and language don't reorder the page.
    public func searchSignedOut(query: String, filter: SearchFilter) async throws -> [SearchResult] {
        try await call("search:\(filter.rawValue):signed-out") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.searchSignedOut(query, params: filter.params),
                includeVideos: filter == .videos
            )).rows
        }
    }

    /// Read both suggestion sections in a single request. This endpoint can rank cards
    /// for the current account without recording each partial query as a submitted search.
    public func searchCompletions(input: String) async throws -> (queries: [String], rows: [SearchResult]) {
        try await call("suggest") {
            let response = try await self.client.searchSuggestions(input, language: self.searchLanguage())
            return (InnerTubeParser.parseSearchSuggestions(response), InnerTubeParser.parseSearchPage(response).rows)
        }
    }

    /// Anonymous fallback for prefixes without media cards in the suggestions response.
    public func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage {
        try await call("typeahead") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(try await self.client.searchTypeahead(input, language: self.searchLanguage())))
        }
    }

    private static func deduplicated(_ page: InnerTubeParser.SearchPage) -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: page.rows.distinct(by: identityKey), continuation: page.continuation)
    }

    private static func identityKey(_ result: SearchResult) -> String {
        switch result {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }

    // MARK: - Versions (song ↔ music video)

    public func cachedAudioVersion(videoId: String) async -> Song? { await caches.audioVersion(videoId) }
    public func cachedVideoVersion(videoId: String) async -> Song? { await caches.videoVersion(videoId)?.song }

    /// The catalogue (audio-only) release of a music-video upload, found the way the "Switch to
    /// audio" toggle in the official app lands on it: searching the title and artist and taking the
    /// closest song match through `matcher`.
    ///
    /// Returns `song` unchanged when it isn't a video, or when nothing better turns up — playing the
    /// video's own audio beats guessing at a substitute (a Telugu folk video once resolved to an
    /// unrelated devotional track from exactly this path). An answer is remembered either way, so
    /// the prefetcher and the eventual player switch agree on the same rendition; a lookup whose
    /// search failed is not an answer and is asked again. Search already drops video rows outside
    /// the Videos filter, so every candidate is audio-only.
    public func resolveAudio(for song: Song, using matcher: some SongVersionMatching) async -> Song {
        guard song.isVideo else { return song }
        if let cached = await caches.audioVersion(song.videoId) { return cached }
        if let audio = await officialVersion(of: song, wantAudio: true) {
            await caches.storeAudioVersion(audio, for: song.videoId)
            return audio
        }
        // A search that throws is not an answer, so its empty list must not become the remembered
        // miss either: an offline moment would otherwise keep every video in the lookahead as its
        // own audio for the rest of the session. A song with no usable title asks nothing, and is
        // likewise not an answer.
        let queries = matcher.searchQueries(for: song)
        var everyQueryAnswered = !queries.isEmpty
        for query in queries {
            guard !Task.isCancelled else { return song }
            guard let results = try? await search(query: query, filter: .songs) else {
                everyQueryAnswered = false
                continue
            }
            let candidates = results.compactMap { result -> Song? in
                if case .track(let found) = result { return found }
                return nil
            }
            if let match = matcher.bestMatch(among: candidates, for: song) {
                DebugLog.d(Self.log, "audio switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
            // Music-video timing is visual timing, not the audio release's timing, so the manual
            // switch may use the exact official song/artist match despite a long intro or outro.
            if let match = matcher.bestOfficialAudio(forVideo: song, among: candidates) {
                DebugLog.d(Self.log, "audio switch: accepted video/runtime drift '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
            DebugLog.d(Self.log, "audio switch: \(results.count) rows, \(candidates.count) songs for '\(query)', first: "
                + candidates.prefix(2).map { "'\($0.title)' by '\($0.artist)' \($0.durationText ?? "?")" }.joined(separator: ", "))
        }
        guard !Task.isCancelled else { return song }
        DebugLog.w(Self.log, "audio switch: no official song match for '\(song.title)' by '\(song.artist)'")
        if everyQueryAnswered {
            await caches.storeAudioVersion(song, for: song.videoId)
        }
        return song
    }

    /// The inverse of ``resolveAudio(for:using:)``: the music video of a catalogue track, or nil when
    /// there isn't one (remembered, unless the search itself failed).
    public func resolveVideo(for song: Song, using matcher: some SongVersionMatching) async -> Song? {
        guard !song.isVideo else { return nil }
        if let cached = await caches.videoVersion(song.videoId) { return cached.song }
        if let video = await officialVersion(of: song, wantAudio: false) {
            await caches.storeVideoVersion(video, for: song.videoId)
            return video
        }
        // As in ``resolveAudio(for:using:)``: a miss is only worth remembering when there was a
        // query and every query actually answered.
        let queries = matcher.searchQueries(for: song)
        var everyQueryAnswered = !queries.isEmpty
        for query in queries {
            guard let results = try? await search(query: query, filter: .videos) else {
                everyQueryAnswered = false
                continue
            }
            let candidates = results.compactMap { result -> Song? in
                if case .track(let found) = result { return found }
                return nil
            }
            if let match = matcher.bestMatch(among: candidates, for: song) {
                DebugLog.d(Self.log, "video switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeVideoVersion(match, for: song.videoId)
                return match
            }
        }
        DebugLog.w(Self.log, "video switch: no video match for '\(song.title)' by '\(song.artist)'")
        if everyQueryAnswered {
            await caches.storeVideoVersion(nil, for: song.videoId)
        }
        return nil
    }

    /// The other version of `song` as YouTube Music pairs it (the pairing behind its own Song/Video
    /// switch), or nil when it offers none. Asked before any search, because this is an answer
    /// rather than a guess: the search can land on a same-titled cover or a different release.
    ///
    /// Signed out, YouTube pairs nothing, so the request is not made at all.
    private func officialVersion(of song: Song, wantAudio: Bool) async -> Song? {
        guard await client.isSignedIn, !Task.isCancelled else { return nil }
        guard let next = try? await client.next(videoId: song.videoId),
              let pair = InnerTubeParser.parseVersionPair(next, videoId: song.videoId, wantAudio: wantAudio)
        else {
            DebugLog.d(Self.log, "version pair: YouTube pairs nothing with '\(song.title)'")
            return nil
        }
        DebugLog.d(Self.log, "version pair: '\(song.title)' -> '\(pair.title)' (\(pair.videoId))")
        return pair
    }

    // MARK: - Account

    /// Signed-in profile for the settings header.
    public func account() async throws -> Account {
        try await call("account") {
            guard let account = InnerTubeParser.parseAccount(try await self.client.accountMenu()) else {
                throw InnerTubeError.missingData("No account details")
            }
            return account
        }
    }

    /// The channels this login can act as — its own, plus any brand channels.
    ///
    /// Two endpoints are asked in turn because either can come back with no `accountItem` at all, and
    /// the two do not fail together. An empty list from the first is not an answer — it is a shape
    /// the parser didn't recognise — so it is treated the same as a failure.
    public func accountChannels() async throws -> [AccountChannel] {
        try await call("channels") {
            do {
                let viaInnertube = InnerTubeParser.parseAccountChannels(try await self.client.accountsList())
                if !viaInnertube.isEmpty { return viaInnertube }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                DebugLog.w(Self.log, "accounts_list unavailable: \(error.localizedDescription)")
            }
            return InnerTubeParser.parseAccountChannels(try await self.client.accountSwitcher())
        }
    }

    // MARK: - Library

    /// Liked Music: the `LM` auto-playlist, addressed as a playlist browse id. Also the page a track
    /// has to disappear from the moment it stops being liked.
    public static let likedMusicBrowseId = "VLLM"
    /// Songs explicitly added to the library — distinct from Liked Music.
    static let librarySongsBrowseId = "FEmusic_liked_videos"
    /// Saved and own playlists; also what the "add to playlist" picker lists.
    static let libraryPlaylistsBrowseId = "FEmusic_liked_playlists"
    /// What the playlists shelf is called in a ``LibraryPage`` — the one shelf anything else looks for
    /// by name (the create tile leads it; rename and delete reach into it).
    public static let playlistsShelfTitle = "Playlists"
    /// Library shelves in display order.
    public static let libraryFeeds: [(title: String, browseId: String)] = [
        (playlistsShelfTitle, libraryPlaylistsBrowseId),
        ("Albums", "FEmusic_liked_albums"),
        ("Artists", "FEmusic_library_corpus_track_artists"),
        ("Subscriptions", "FEmusic_library_corpus_artists"),
        ("Podcasts", "FEmusic_library_non_music_audio_list"),
    ]
    /// A runaway feed can't hold a background load open forever.
    public static let maxPages = 10

    // Full sync can exceed the preview limit. Bound even feeds that issue a fresh
    // token on every page, without passing a partial playlist to offline sync.
    private static let maxListingPages = 250

    /// The whole library in one shot — requires a signed-in session.
    ///
    /// YouTube Music has no single "my library" feed: Liked Music is the `LM` auto-playlist, library
    /// songs are a separate feed, and every saved collection has its own browse id. They're fetched
    /// in parallel, and a feed that fails or is simply empty is dropped rather than failing the page.
    ///
    /// Liked Music is read one page at a time: the first page fills the Library tab and seeds
    /// ``LikeState``; the rest is synced in the background with ``syncLikedMusic(from:loadNext:)``
    /// using ``LibraryPage/likedContinuation``, so a liked track past the first page still reads as
    /// liked without holding this page open.
    public func library() async throws -> LibraryPage {
        try await call("library") {
            async let liked = try? self.browseSongs(browseId: Self.likedMusicBrowseId)
            async let added = (try? self.songsPaged(Self.librarySongsBrowseId)) ?? []
            let shelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, feed) in Self.libraryFeeds.enumerated() {
                    group.addTask {
                        (index, HomeShelf(title: feed.title, items: (try? await self.itemsPaged(feed.browseId)) ?? []))
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.items.isEmpty }
            }
            let likedPage = await liked
            let likedSongs = likedPage?.songs ?? []
            let likedIds = Set(likedSongs.map(\.videoId))
            await self.seedLiked(likedIds)
            return LibraryPage(
                likedSongs: likedSongs,
                // Thumbs-up'd tracks are also in the library feed; only what Liked Music doesn't
                // already cover is worth a second section.
                librarySongs: await added.filter { !likedIds.contains($0.videoId) },
                shelves: shelves,
                likedContinuation: likedPage?.continuation
            )
        }
    }

    /// Finishes syncing the liked collection into ``LikeState``, following `firstToken` page by page
    /// until the feed runs dry.
    ///
    /// Deliberately unbounded, unlike ``maxPages``: it seeds only video ids, so a long Liked Music
    /// library stays cheap, and stopping at a page cap would leave every liked track past that page
    /// reading as "not liked" (kushagrasinghx/BitChord#219). Guards only against a token repeating: a page
    /// pointing back at one already read would otherwise spin forever. A failed page (nil) ends the
    /// sync quietly; cancellation stops it before the next page is seeded.
    ///
    /// - Parameter loadNext: reads one page; defaults to ``moreSongs(token:)`` with failures read as
    ///   the end of the feed. Injectable so the loop is testable.
    public func syncLikedMusic(
        from firstToken: String?,
        loadNext: (@Sendable (String) async -> SongPage?)? = nil
    ) async {
        guard let firstToken else { return }
        let load = loadNext ?? { [self] token in try? await self.moreSongs(token: token) }
        var seen = Set<String>()
        var next: String? = firstToken
        while let token = next, seen.insert(token).inserted {
            guard let page = await load(token) else { return }
            if Task.isCancelled { return }
            await seedLiked(Set(page.songs.map(\.videoId)))
            next = page.continuation
        }
    }

    private func seedLiked(_ ids: Set<String>) async {
        let target = likeState
        await MainActor.run { (target ?? LikeState.shared).seedLiked(ids) }
    }

    /// The playlists a track can be added to. Paged, because accounts with long playlist collections
    /// otherwise lose everything past YouTube's first library-feed response.
    public func userPlaylists() async throws -> [UserPlaylist] {
        try await call("playlists") {
            InnerTubeParser.parseUserPlaylists(try await self.itemsPaged(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every playlist in the library, Liked Music and saved playlists included (first page).
    public func libraryPlaylists() async throws -> [ShelfItem] {
        try await call("libraryPlaylists") {
            InnerTubeParser.parseLibraryItems(try await self.client.browse(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every card behind a feed or "more" browse id (an artist's full Albums or Singles shelf, a
    /// library feed), following continuations up to ``maxPages`` — the "Show all" page.
    public func shelfItems(browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        try await call("items:\(browseId)") { try await self.itemsPaged(browseId, params: params) }
    }

    // MARK: - Pages

    /// One page of a browse feed's tracks, and the token for the page after it.
    public struct SongPage: Hashable, Sendable {
        public var songs: [Song]
        public var continuation: String?
        /// Only ever non-empty for a playlist page — see ``InnerTubeParser/parsePlaylistShelf(_:)``.
        public var suggested: [Song]
        /// Whether the release is in the library. Only the first page can answer — a continuation
        /// carries rows and nothing else — so it is nil from ``moreSongs(token:)`` and must not
        /// overwrite what ``browseSongs(browseId:)`` established.
        public var library: LibraryState?
        /// Whether this page's playlist is one the account made rather than saved. Nil for an album,
        /// a continuation, or a page that doesn't say.
        public var owned: Bool?
        /// What the page calls itself — needed by callers that opened it with nothing but a browse
        /// id (a tapped link). Nil on a continuation.
        public var header: InnerTubeParser.BrowseHeader?
        /// The editorial blurb for the release, when it has one. Nil on a continuation.
        public var description: String?

        public init(
            songs: [Song],
            continuation: String?,
            suggested: [Song] = [],
            library: LibraryState? = nil,
            owned: Bool? = nil,
            header: InnerTubeParser.BrowseHeader? = nil,
            description: String? = nil
        ) {
            self.songs = songs
            self.continuation = continuation
            self.suggested = suggested
            self.library = library
            self.owned = owned
            self.header = header
            self.description = description
        }
    }

    /// The first page of an album/playlist's tracks, and nothing more. Following every continuation
    /// before returning meant a long playlist spent up to ten round trips on a spinner; the rest
    /// arrives through ``moreSongs(token:)`` behind a page that is already being read.
    public func browseSongs(browseId: String) async throws -> SongPage {
        try await call("browse:\(browseId)") {
            let response = try await self.client.browse(browseId)
            var page = browseId.hasPrefix("MPREb") ? try await self.albumPage(response) : Self.page(of: response)
            // Only a playlist has an owner in the sense that matters, and only its own first
            // response can be asked.
            if browseId.hasPrefix("VL") { page.owned = InnerTubeParser.parsePlaylistOwned(response) }
            return page
        }
    }

    /// Joins an album's metadata page to its authoritative track listing. Catalogue album pages
    /// sometimes carry only a handful of preview rows; their header play action names a backing
    /// playlist containing every track, so songs and paging come from there while the richer album
    /// header and controls come from the album response.
    private func albumPage(_ albumResponse: InnerTubeJSON) async throws -> SongPage {
        let metadata = Self.page(of: albumResponse)
        guard let playlistId = InnerTubeParser.parseAlbumPlaylistId(albumResponse) else { return metadata }
        var tracks = Self.page(of: try await client.browse("VL\(playlistId.removingPrefix("VL"))"))
        tracks.library = metadata.library
        tracks.header = metadata.header
        tracks.description = metadata.description
        return tracks
    }

    /// The page ``SongPage/continuation`` points at.
    public func moreSongs(token: String) async throws -> SongPage {
        try await call("browse:more") {
            let page = Self.page(of: try await self.client.browseContinuation(token))
            guard !page.songs.isEmpty || page.continuation != nil else {
                throw InnerTubeError.missingData("Couldn't load the rest of the tracks. Please try again.")
            }
            return page
        }
    }

    /// Whether `browseId` is a playlist the account made — asked on its own by whatever needs it
    /// without a page open (holding a playlist card offers Rename and Delete, and the card itself
    /// cannot say whether either applies).
    public func playlistOwned(browseId: String) async throws -> Bool? {
        try await call("owner:\(browseId)") { InnerTubeParser.parsePlaylistOwned(try await self.client.browse(browseId)) }
    }

    static func page(of response: InnerTubeJSON) -> SongPage {
        let library = InnerTubeParser.parseLibraryState(response)
        let header = InnerTubeParser.parseBrowseHeader(response)
        // A playlist page is scoped to its own shelf so its suggestions never read as songs the user
        // added. Anything else (album, library, history, or a continuation delivered as
        // onResponseReceivedActions) falls back to the layout-agnostic walk.
        if let shelf = InnerTubeParser.parsePlaylistShelf(response) {
            return SongPage(songs: shelf.songs, continuation: shelf.continuation, suggested: shelf.suggested, library: library, header: header)
        }
        return SongPage(
            // One response can name the same track twice — an album page with a "you might also
            // like" shelf, say.
            songs: InnerTubeParser.collectSongsDeep(response).distinct(by: \.videoId),
            continuation: InnerTubeParser.continuationToken(response),
            library: library,
            header: header,
            description: InnerTubeParser.parseDescription(response)
        )
    }

    /// Whole-release actions and offline sync need every page, including the first page's metadata.
    public func completeListing(browseId: String) async throws -> SongPage {
        do {
            try Task.checkCancellation()
            var listing = try await browseSongs(browseId: browseId)
            var seen = Set<String>()
            var ids = Set(listing.songs.map(\.videoId))
            while let token = listing.continuation {
                try Task.checkCancellation()
                // The first page did not require a continuation token.
                guard seen.count + 1 < Self.maxListingPages else {
                    throw InnerTubeError.missingData("This playlist is too long to load in full.")
                }
                guard !token.isEmpty, seen.insert(token).inserted else {
                    throw InnerTubeError.missingData("Couldn't load the rest of the tracks. Please try again.")
                }
                let next = try await moreSongs(token: token)
                listing.songs.append(contentsOf: next.songs.filter { ids.insert($0.videoId).inserted })
                listing.continuation = next.continuation
            }
            try Task.checkCancellation()
            return listing
        } catch {
            if !Task.isCancelled { DebugLog.w(Self.log, "Failed to load complete track list", error: error) }
            throw error
        }
    }

    /// A menu action must fail before enqueueing anything if the listing is incomplete.
    public func allSongs(browseId: String) async throws -> [Song] {
        do {
            let songs = try await completeListing(browseId: browseId).songs
            if songs.isEmpty { throw InnerTubeError.missingData("No tracks here") }
            return songs
        } catch {
            if !Task.isCancelled { DebugLog.w(Self.log, "Release unavailable", error: error) }
            throw error
        }
    }

    /// Best-effort library and artist previews can use partial results up to ``maxPages``.
    func songsPaged(_ browseId: String) async throws -> [Song] {
        var order: [String] = []
        var byId: [String: Song] = [:]
        var response = try await client.browse(browseId)
        if browseId.hasPrefix("MPREb"), let playlistId = InnerTubeParser.parseAlbumPlaylistId(response) {
            response = try await client.browse("VL\(playlistId.removingPrefix("VL"))")
        }
        var page = 1
        while true {
            // Same shelf-scoping as page(of:): a playlist (Liked Music and the library songs feed
            // included) is read from its own shelf so a trailing suggestions shelf never joins in.
            let shelf = InnerTubeParser.parsePlaylistShelf(response)
            for song in shelf?.songs ?? InnerTubeParser.collectSongsDeep(response) {
                if byId.updateValue(song, forKey: song.videoId) == nil { order.append(song.videoId) }
            }
            guard let token = shelf?.continuation ?? InnerTubeParser.continuationToken(response), page < Self.maxPages else { break }
            page += 1
            guard let next = try? await client.browseContinuation(token) else { break }
            try Task.checkCancellation()
            response = next
        }
        return order.compactMap { byId[$0] }
    }

    /// Every saved library card behind a feed browse id, following continuations. Library shelves
    /// often stop at about twenty-five rows unless their continuation is followed; these are
    /// background loads, so collecting the full bounded set beats a shelf that looks complete and
    /// silently is not.
    func itemsPaged(_ browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        var order: [String] = []
        var byKey: [String: ShelfItem] = [:]
        var response = try await client.browse(browseId, params: params)
        var page = 1
        while true {
            let parsed = InnerTubeParser.parseLibraryItemPage(response)
            for item in parsed.items {
                let key = item.browseId ?? item.videoId ?? "\(item.title)\n\(item.subtitle)"
                if byKey[key] == nil {
                    byKey[key] = item
                    order.append(key)
                }
            }
            guard let token = parsed.continuation, page < Self.maxPages else { break }
            page += 1
            guard let next = try? await client.browseContinuation(token) else { break }
            try Task.checkCancellation()
            response = next
        }
        return order.compactMap { byKey[$0] }
    }

    /// Artist page. The landing page only lists ~5 songs, so the linked "Top songs" playlist is
    /// fetched to fill the list out, and every release shelf with a "more" link (Albums, Singles &
    /// EPs) is fetched in full.
    public func artistPage(browseId: String) async throws -> ArtistPage {
        try await call("artist:\(browseId)") {
            var page = InnerTubeParser.parseArtistPage(try await self.client.browse(browseId))
            let moreSongs = page.moreSongsBrowseId
            async let fullSongs: [Song]? = self.fullSongList(moreSongs)
            let sections = page.sections
            let fullShelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, shelf) in sections.enumerated() {
                    group.addTask {
                        guard let more = shelf.moreBrowseId,
                              let items = try? await self.itemsPaged(more, params: shelf.moreParams),
                              !items.isEmpty else { return (index, shelf) }
                        var full = shelf
                        full.items = items
                        return (index, full)
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            if let songs = await fullSongs, !songs.isEmpty { page.songs = songs }
            page.sections = fullShelves
            return page
        }
    }

    private func fullSongList(_ playlistBrowseId: String?) async -> [Song]? {
        guard let playlistBrowseId else { return nil }
        return try? await songsPaged(playlistBrowseId)
    }

    // MARK: - Radio and track metadata

    /// What YouTube Music would play on after `videoId`. Feeds AutoPlay; the seed track itself comes
    /// back first, so callers filter what they already have.
    public func radio(videoId: String) async throws -> [Song] {
        try await call("radio:\(videoId)") { InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId)) }
    }

    /// The artist and album pages a track links out to. Search rows carry them, but home cards and
    /// anything sitting in a queue often don't; a track's own watch queue entry always names both.
    public func trackLinks(videoId: String) async throws -> Song {
        try await call("links:\(videoId)") {
            guard let song = InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId)).first(where: { $0.videoId == videoId }) else {
                throw InnerTubeError.missingData("no watch entry for \(videoId)")
            }
            return song
        }
    }

    /// What YouTube says about this exact upload, for the Song info sheet. The counts and dates are
    /// youtube.com's own `next` answer, asked anonymously as the WEB client (Best Part's `webNext`)
    /// so the listener's history is untouched; that call failing throws, and the sheet offers
    /// Retry. The credits are the credits page (`MPTC<videoId>`, Android's `fetchCredits`), asked
    /// alongside; a failure there only leaves the credits out.
    public func songInfo(videoId: String) async throws -> SongInfo {
        guard Self.youtubeVideoId.matches(videoId) else { throw InnerTubeError.missingData("YouTube video ID") }
        async let credits = try? await client.browse("MPTC\(videoId)")
        var info = try InnerTubeParser.parseSongInfo(try await client.webNext(videoId: videoId))
        let creditsPage = await credits
        info.credits = creditsPage.map(InnerTubeParser.parseSongCredits) ?? []
        return info
    }

    /// Extended metadata, engagement counts, and structured credits (fetched anonymously via `webNext`
    /// plus `next` fallback so signed-in watch history is untouched).
    public func mediaInfo(videoId: String) async -> MediaDetails? {
        guard Self.youtubeVideoId.matches(videoId) else { return nil }
        if let cached = await caches.mediaDetails(videoId) {
            return cached
        }
        async let webTask = fetchWebNextLogged(videoId: videoId)
        async let musicTask = fetchMusicNextLogged(videoId: videoId)
        let (webJson, musicJson) = await (webTask, musicTask)
        guard webJson != nil || musicJson != nil else { return nil }
        let details = InnerTubeParser.parseMediaDetails(videoId: videoId, webNext: webJson, musicNext: musicJson)
        await caches.storeMediaDetails(details, for: videoId)
        return details
    }

    private func fetchWebNextLogged(videoId: String) async -> InnerTubeJSON? {
        do {
            return try await client.webNext(videoId: videoId)
        } catch {
            if !(error is CancellationError) {
                DebugLog.w(Self.log, "mediaInfo webNext failed for \(videoId)", error: error)
            }
            return nil
        }
    }

    private func fetchMusicNextLogged(videoId: String) async -> InnerTubeJSON? {
        do {
            return try await client.next(videoId: videoId)
        } catch {
            if !(error is CancellationError) {
                DebugLog.w(Self.log, "mediaInfo next failed for \(videoId)", error: error)
            }
            return nil
        }
    }

    /// The lyrics YouTube Music's Lyrics tab shows for exactly this video: `next` → the Lyrics tab's
    /// browse id → `browse`. Plain lines (the tab is untimed); nil when the track has no lyrics, the
    /// id isn't a YouTube video id, or any step fails — a lyrics source answers "none", it doesn't
    /// throw.
    public func lyrics(videoId: String) async -> YouTubeMusicLyrics? {
        guard Self.youtubeVideoId.matches(videoId) else { return nil }
        guard let next = try? await client.next(videoId: videoId),
              let endpoint = InnerTubeParser.lyricsEndpoint(next),
              let page = try? await client.browse(endpoint.browseId, params: endpoint.params),
              let lines = InnerTubeParser.parseLyrics(page) else { return nil }
        return YouTubeMusicLyrics(lines: lines, source: InnerTubeParser.parseLyricsSource(page))
    }

    /// Timed caption cues for the video, a last-resort lyrics source; nil when there are none or the
    /// request fails.
    public func transcriptLyrics(videoId: String) async -> [InnerTubeTranscriptCue]? {
        guard Self.youtubeVideoId.matches(videoId),
              let response = try? await client.transcript(videoId: videoId) else { return nil }
        return InnerTubeParser.parseTranscript(response)
    }

    /// A YouTube video id, as opposed to anything else that can be a media id (a local file's URI, a
    /// source's own key).
    static let youtubeVideoId = TextPattern(#"[A-Za-z0-9_-]{11}"#)

    // MARK: - Writes

    /// The account's own state for one track — rating and library membership. A lookup rather than
    /// something cached with the song: the feedback tokens are per-row, and a queued track carries
    /// an id and little else. Fetched when a menu is opened, the only moment the answer is looked at.
    public func songMenu(videoId: String) async throws -> SongMenu {
        try await call("menu:\(videoId)") {
            guard let menu = InnerTubeParser.parseSongMenu(try await self.client.next(videoId: videoId), videoId: videoId) else {
                throw InnerTubeError.missingData("no menu for \(videoId)")
            }
            return menu
        }
    }

    public func rate(videoId: String, status: LikeStatus) async throws {
        try await call("rate:\(videoId)") { try await self.client.rate(videoId: videoId, status: status) }
    }

    /// Adds or removes a track from the library; `token` (from ``SongMenu``) says which.
    public func setLibraryStatus(token: String) async throws {
        try await call("library:feedback") { try await self.client.sendFeedback(token: token) }
    }

    /// Saves an album or playlist to the library, or removes it. `playlistId` is the one the page
    /// named — see ``LibraryState``.
    public func setSaved(playlistId: String, saved: Bool) async throws {
        try await call("library:\(playlistId)") { try await self.client.ratePlaylist(playlistId: playlistId, saved: saved) }
    }

    /// Subscribes to an artist's channel, or unsubscribes. `channelId` is the one the page's own
    /// subscribe button named — see ``SubscriptionState``.
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try await call("subscription:\(channelId)") { try await self.client.setSubscribed(channelId: channelId, subscribed: subscribed) }
    }

    /// Creates a playlist, optionally seeded with `videoIds`; returns its id.
    public func createPlaylist(title: String, privacy: PlaylistPrivacy, videoIds: [String] = []) async throws -> String {
        try await call("playlist:create") { try await self.client.createPlaylist(title: title, privacy: privacy, videoIds: videoIds) }
    }

    /// Adds tracks to a playlist; returns video id → the set-video-id YouTube minted, for splicing
    /// the row into a playlist on screen (its "remove" needs it).
    @discardableResult
    public func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        try await call("playlist:add") { try await self.client.addToPlaylist(playlistId: playlistId, videoIds: videoIds) }
    }

    public func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        try await call("playlist:remove") { try await self.client.removeFromPlaylist(playlistId: playlistId, entries: entries) }
    }

    public func playlistMetadata(playlistId: String) async throws -> PlaylistMetadata {
        do {
            return try await call("playlist:details") {
                let page = try await self.client.browse("VL" + playlistId.removingPrefix("VL"))
                guard let metadata = InnerTubeParser.parsePlaylistMetadata(page, playlistId: playlistId) else {
                    throw InnerTubeError.missingData("No editable playlist header")
                }
                return metadata
            }
        } catch {
            // Treat a cancelled transport as a dismissed editor, even when it reports a URL error.
            try Task.checkCancellation()
            throw error
        }
    }

    public func updatePlaylist(playlistId: String, from original: PlaylistMetadata, to draft: PlaylistMetadata) async throws {
        do {
            try await call("playlist:edit") {
                try await self.client.updatePlaylist(
                    playlistId: playlistId,
                    title: draft.title == original.title ? nil : draft.title,
                    description: draft.description == original.description ? nil : draft.description,
                    privacy: draft.privacy == original.privacy ? nil : draft.privacy
                )
            }
        } catch {
            // Treat a cancelled transport as a dismissed editor, even when it reports a URL error.
            try Task.checkCancellation()
            throw error
        }
    }

    public func renamePlaylist(playlistId: String, title: String) async throws {
        try await call("playlist:rename") { try await self.client.renamePlaylist(playlistId: playlistId, title: title) }
    }

    /// Reordering needs every occurrence, including repeats hidden by the normal browse feed.
    public func playlistEntries(browseId: String) async throws -> [Song] {
        do {
            return try await call("playlist:entries") {
                var response = try await self.client.browse(browseId)
                var songs: [Song] = []
                var seen = Set<String>()
                var tokens = Set<String>()
                for page in 1...Self.maxPages {
                    try Task.checkCancellation()
                    guard let shelf = InnerTubeParser.parsePlaylistShelf(response, preservingEntries: true) else {
                        throw InnerTubeError.missingData("Incomplete playlist")
                    }
                    for song in shelf.songs {
                        guard let id = song.setVideoId, !id.isEmpty else {
                            throw InnerTubeError.missingData("Missing playlist entry ID")
                        }
                        if seen.insert(id).inserted { songs.append(song) }
                    }
                    guard let token = shelf.continuation else { return songs }
                    guard page < Self.maxPages, tokens.insert(token).inserted else { break }
                    response = try await self.client.browseContinuation(token)
                }
                throw InnerTubeError.missingData("Incomplete playlist")
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "Unable to read playlist order") }
            throw error
        }
    }

    public func movePlaylistItems(playlistId: String, moves: [PlaylistMove]) async throws {
        do {
            try await call("playlist:reorder") {
                try await self.client.movePlaylistItems(playlistId: playlistId, moves: moves)
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "Unable to save playlist order") }
            throw error
        }
    }

    public func moveInPlaylist(playlistId: String, setVideoId: String, successorSetVideoId: String?) async throws {
        try await call("playlist:move") {
            try await self.client.moveInPlaylist(
                playlistId: playlistId,
                setVideoId: setVideoId,
                successorSetVideoId: successorSetVideoId
            )
        }
    }

    public func deletePlaylist(playlistId: String) async throws {
        try await call("playlist:delete") { try await self.client.deletePlaylist(playlistId: playlistId) }
    }

    // MARK: - Plumbing

    private func call<T: Sendable>(_ label: String, _ block: @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await block()
            DebugLog.d(Self.log, "\(label) ok")
            return value
        } catch let error as InnerTubeError where error.isAuthRejection {
            // Context cookies can rotate while the app is alive. Refresh once and retry.
            guard await client.isSignedIn else {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
            DebugLog.w(Self.log, "\(label) rejected; refreshing active session context once")
            await client.refreshSessionScope()
            do {
                return try await block()
            } catch {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)") }
            throw error
        }
    }
}

/// The Lyrics tab's text for one video.
public struct YouTubeMusicLyrics: Hashable, Sendable {
    /// Non-blank lines, in order. The tab is untimed.
    public var lines: [String]
    /// The credit line under the lyrics ("Source: Musixmatch"), when present.
    public var source: String?

    public init(lines: [String], source: String?) {
        self.lines = lines
        self.source = source
    }
}

/// The repository's in-memory caches, behind an actor so concurrent screens can share them.
private actor RepositoryCaches {
    private var moodGenreShelves: [String: [HomeShelf]] = [:]
    /// Includes unchanged video fallbacks as well as matches: the queue prefetcher asks before a
    /// track becomes current, and remembering its answer makes the player switch use the exact
    /// rendition whose bytes were warmed.
    private var audioVersions: [String: Song] = [:]
    /// Video lookups from audio tracks; a stored nil means "no video found".
    private var videoVersions: [String: VideoLookup] = [:]
    private var mediaDetailsCache: [String: MediaDetails] = [:]

    struct VideoLookup { let song: Song? }

    func moodGenre(_ key: String) -> [HomeShelf]? { moodGenreShelves[key] }
    func storeMoodGenre(_ shelves: [HomeShelf], for key: String) {
        if moodGenreShelves[key] == nil { moodGenreShelves[key] = shelves }
    }
    func audioVersion(_ id: String) -> Song? { audioVersions[id] }
    func storeAudioVersion(_ song: Song, for id: String) { audioVersions[id] = song }
    func videoVersion(_ id: String) -> VideoLookup? { videoVersions[id] }
    func storeVideoVersion(_ song: Song?, for id: String) { videoVersions[id] = VideoLookup(song: song) }
    func mediaDetails(_ id: String) -> MediaDetails? { mediaDetailsCache[id] }
    func storeMediaDetails(_ details: MediaDetails, for id: String) { mediaDetailsCache[id] = details }
}

/// A playlist entry and the entry to place it before. A nil successor means the end.
public struct PlaylistMove: Sendable {
    let setVideoId: String
    let before: String?

    /// The target contains indices into the original playlist. Keep a longest increasing
    /// subsequence in place and move the remaining entries from the end toward the front.
    public static func plan(entries: [Song], order: [Int]) throws -> [PlaylistMove] {
        let ids = entries.compactMap(\.setVideoId)
        guard ids.count == entries.count, !ids.contains(""), Set(ids).count == ids.count,
              order.count == ids.count, Set(order) == Set(ids.indices) else {
            throw InnerTubeError.invalidResponse("Invalid playlist order")
        }
        var tails: [Int] = []
        var previous = Array<Int?>(repeating: nil, count: order.count)
        for index in order.indices {
            var low = 0
            var high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if order[tails[mid]] < order[index] { low = mid + 1 } else { high = mid }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var keep = tails.last
        var moves: [PlaylistMove] = []
        var successor: String?
        for index in order.indices.reversed() {
            let id = ids[order[index]]
            if index == keep {
                keep = previous[index]
            } else {
                moves.append(PlaylistMove(setVideoId: id, before: successor))
            }
            successor = id
        }
        return moves
    }
}
