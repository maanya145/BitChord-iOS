import BitChordCore
import InnerTube
import os
import PlaybackQueue
import Sources
import SwiftUI

private let searchScreenLog = Logger(subsystem: "com.music.bitchord", category: "Search")

/// Search (ports ui/screens/SearchScreen.kt and its wiring in MainActivity.kt).
///
/// The field and — while empty — the source switcher (`YouTube | Library | Addons`) stay pinned
/// under the bar, replaced by the category filter pills once YouTube results land; everything else
/// scrolls beneath them:
/// - while typing on YouTube: up to three completions (tap to search one, the arrow to put it in
///   the field and keep typing), then a divider and live results;
/// - while typing in Library: immediate filtering across downloaded, cached, local and saved items;
/// - in Addons: recent addon queries when empty, or concurrent search across every enabled addon;
/// - with nothing searched on YouTube: recent searches (up to 20, each removable, Clear for all),
///   or a line saying what to do;
/// - YouTube results: on All, the top-result card with Play and Playlist, then the hits grouped as
///   Songs, Artists, Albums, Playlists and More; on any other filter, one list. More load at the end.
///
/// A song starts a one-off from itself (Android's `playRadio`) and is remembered as a recent
/// search; swiping a song row queues it (play next or add to queue, per the setting); holding it
/// opens the song menu. An album, playlist or artist opens its page; holding an album or playlist
/// opens its menu.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(SearchHistory.self) private var history
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var search = SearchModel()
    @State private var pendingPlay: String?
    @State private var metered = false
    @State private var blockedAddonSong: Song?
    @FocusState private var fieldFocused: Bool
    /// Stands in for `fieldFocused` on iOS 17.
    @State private var searchPresented = false

    private static let addonSearchLimit = 20
    private static let addonSearchTimeout: Duration = .seconds(12)

    private var reduceMotion: Bool {
        systemReduceMotion || settings.reduceAnimation
    }

    private var activeQualityCeiling: AudioQuality {
        metered ? settings.audioQualityCellular : settings.audioQualityWifi
    }

    private func setFocus(_ focused: Bool) {
        fieldFocused = focused
        if #unavailable(iOS 18.0) {
            // Leaving the search (`searchPresented = false`) would clear the query, so only the keyboard goes.
            if focused {
                // Still presented after the keyboard went: the field itself takes the focus back.
                if searchPresented { Self.searchField()?.becomeFirstResponder() }
                searchPresented = true
            } else {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
    }

    /// This page's own system field: Library and Settings have one too.
    private static func searchField() -> UIView? {
        var views: [UIView] = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        while let view = views.popLast() {
            if let bar = view as? UINavigationBar, bar.topItem?.title != L10n.search { continue }
            if view is UISearchTextField { return view }
            views += view.subviews
        }
        return nil
    }

    private var headerBar: some View {
        VStack(spacing: 0) {
            if search.query.isEmpty {
                Picker(L10n.search, selection: Binding(get: { search.searchSource }, set: { search.setSearchSource($0) })) {
                    ForEach(SearchSource.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, BrowseMetrics.gutter)
                .padding(.bottom, 6)
                .transition(.opacity)
            }

            if search.showsFilters {
                SearchFilterPills(filter: search.filter) { search.onFilterChange($0) }
                    .transition(.opacity)
            }
        }
        .padding(.top, 4)
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: search.query.isEmpty)
        .zIndex(1)
    }

    private var resultsScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id(Self.topAnchor)
                content
                    .padding(.bottom, 16)
            }
            .collectionsListBottomInset()
            // Scrolling the suggestions or results puts the keyboard away, the standard iOS
            // behaviour. The field keeps the query, so tapping it brings the keyboard back.
            .scrollDismissesKeyboard(.immediately)
            // A new query starts at the top; that reset itself leaves the keyboard alone.
            .onChange(of: search.scrollResetTrigger) { _, _ in
                proxy.scrollTo(Self.topAnchor, anchor: .top)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            resultsScrollView
        }
        // Search has no big in-list heading to hand its title to — the field takes that space —
        // so the bar's title is always up, as on Android.
        .navigationTitle(L10n.search)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SystemSearchBar(text: queryBinding, prompt: search.searchSource.placeholder,
                                  focus: $fieldFocused, presented: $searchPresented))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) {
            setFocus(false)
            search.submit()
        }
        .background { SearchFieldRedraw() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    setFocus(false)
                    if !search.query.isEmpty {
                        search.onQueryChange("")
                    } else if search.searchSource != .youtube || search.scope == .library {
                        search.setSearchSource(.youtube)
                    } else {
                        model.router.leaveSearch()
                    }
                } label: {
                    Image(systemName: "chevron.backward")
                        .fontWeight(.semibold)
                }
                .accessibilityLabel(L10n.back)
                .accessibilityIdentifier("search.dismissKeyboard")
            }
        }
        .onAppear {
            wireSources()
            metered = model.network.status.isMetered == true
            #if DEBUG
            applyDebugLaunch()
            #endif
        }
        // One cold load per Library visit. Local matches can appear while it runs.
        .task(id: search.searchSource == .library ? model.accounts.listenerKey : nil) {
            guard search.searchSource == .library else { return }
            let store = CollectionsStore.shared(for: model)
            // Another listener's matches go at once; this one's follow when their pages land.
            search.libraryDidLoad()
            guard store.service.isSignedIn, store.ownLibrary == nil || store.ownPlaylists.isEmpty else { return }
            async let library: Void = store.loadLibraryIfNeeded()
            async let playlists: Void = store.loadPlaylistsIfNeeded()
            _ = await (library, playlists)
            guard !Task.isCancelled else { return }
            search.libraryDidLoad()
        }
        .task {
            for await status in model.network.statusUpdates() {
                metered = status.isMetered == true
            }
        }
        // Tapping the Search tab focuses the field and brings the keyboard up. `.task(id:)` runs
        // on appear — with the request the tab tap already made — as well as on every later tap,
        // the way Android's `LaunchedEffect(focusRequested)` does. `.onChange` alone missed the
        // first tap: the screen is created in the same update, so the request looked unchanged.
        .task(id: model.router.searchFocusRequest) { setFocus(true) }
        .task(id: model.router.pendingSearch) { consumePendingSearch() }
        .onChange(of: search.results) { _, _ in playPendingIfReady() }
        // The real answer can be the very rows already up as a preview, so `results` doesn't change.
        .onChange(of: search.resultsAreFinal) { _, _ in playPendingIfReady() }
        // A play handed over for a query is dropped once the field moves to another.
        .onChange(of: search.query) { _, query in
            if pendingPlay != query { pendingPlay = nil }
        }
        .alert(
            L10n.addonBlockedTitle,
            isPresented: Binding(
                get: { blockedAddonSong != nil },
                set: { if !$0 { blockedAddonSong = nil } }
            ),
            presenting: blockedAddonSong
        ) { _ in
            Button(L10n.gotIt, role: .cancel) { blockedAddonSong = nil }
        } message: { song in
            Text(addonBlockedMessage(for: song))
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.search")
    }

    private static let topAnchor = "search.top"

    private var queryBinding: Binding<String> {
        Binding(get: { search.query }, set: { search.onQueryChange($0) })
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let trimmed = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        // One container per phase (see HomeScreen: rows of different branches sharing ids in one
        // lazy stack keep drawing the old branch).
        if search.searchSource == .addons {
            addonsContent(trimmedQuery: trimmed)
        } else if search.searchSource == .library || search.scope == .library {
            libraryContent
        } else if search.isSuggesting {
            suggestionList
        } else if let results = search.results {
            switch results {
            case .loading:
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { BrowseRowSkeleton(index: $0, circular: search.filter == .artists) }
                }
            case .error(let message):
                BrowseMessage(message: message)
            case .success(let rows):
                resultList(rows)
            }
        } else if history.recent.isEmpty {
            BrowseMessage(message: L10n.searchEmpty)
        } else {
            recentSearches
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        if let results = search.results {
            switch results {
            case .loading:
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { BrowseRowSkeleton(index: $0, circular: false) }
                }
            case .error(let message):
                BrowseMessage(message: message)
            case .success(let rows):
                resultList(rows)
            }
        } else {
            BrowseMessage(message: L10n.searchLibraryEmpty)
        }
    }

    @ViewBuilder
    private func addonsContent(trimmedQuery: String) -> some View {
        if let results = search.addonResults {
            switch results {
            case .loading:
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { BrowseRowSkeleton(index: $0, circular: false) }
                }
            case .error(let message):
                BrowseMessage(message: message)
            case .success(let songs):
                if songs.isEmpty {
                    BrowseMessage(message: L10n.searchAddonsNoResults(trimmedQuery))
                } else {
                    addonResultList(songs)
                    if let warning = search.addonWarning {
                        Text(warning)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                }
            }
        } else if trimmedQuery.isEmpty, !history.addonRecent.isEmpty {
            recentAddonSearches
        } else {
            BrowseMessage(message: L10n.searchAddonsEmpty)
        }
    }

    private var suggestionList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 8)
            if let failure = search.suggestionsFailure { BrowseMessage(message: failure) }
            ForEach(search.visibleSuggestions, id: \.self) { term in
                SuggestionRow(term: term) {
                    // Picking one is done typing: the keyboard comes down with it.
                    setFocus(false)
                    search.searchFor(term)
                } onFill: {
                    search.onQueryChange(term)
                }
            }
            if search.showsTypeahead {
                Divider()
                    .padding(.horizontal, BrowseMetrics.gutter)
                let current = PlayingMatch.index(in: search.typeahead, current: model.player.currentSong, song: \.song)
                ForEach(Array(search.typeahead.enumerated()), id: \.element.id) { index, row in
                    switch row {
                    case .topTrack(let song), .track(let song):
                        TypeaheadSongRow(song: song, isCurrent: index == current) { playSong(song) } onMenu: {
                            model.router.present(.songActions(song))
                        }
                    case .browse(let item):
                        BrowseResultRow(item: item, onTap: { openBrowse(item) }, onMenu: nil)
                    }
                }
            }
        }
    }

    private var recentAddonSearches: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.recentSearches)
                    .font(BrowseFont.headline)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.clear) { history.clearAddonQueries() }
                    .font(BrowseFont.title)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("search.clearAddonHistory")
            }
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.vertical, 10)
            ForEach(history.addonRecent, id: \.self) { term in
                RecentAddonQueryRow(term: term) {
                    setFocus(false)
                    search.searchFor(term)
                } onRemove: {
                    history.removeAddonQuery(term)
                }
            }
        }
    }

    private func addonResultList(_ songs: [Song]) -> some View {
        let playable = songs.filter { !isAddonSongBlocked($0) }
        let current = PlayingMatch.index(in: songs, current: model.player.currentSong)
        // A row keeps its identity when the final order replaces the early one, so a swipe under
        // way stays with its song.
        var seen: [String: Int] = [:]
        let rows = songs.enumerated().map { index, song in
            seen[song.videoId, default: 0] += 1
            return (id: "\(song.videoId)#\(seen[song.videoId] ?? 0)", index: index, song: song)
        }
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.id) { _, index, song in
                let blocked = isAddonSongBlocked(song)
                SongRow(
                    song: song,
                    isCurrent: index == current,
                    showSourceQuality: true,
                    isBlocked: blocked,
                    onSwipeToQueue: {
                        if blocked {
                            blockedAddonSong = song
                        } else {
                            model.player.queueFromSwipe(song)
                        }
                    }
                ) {
                    if blocked {
                        blockedAddonSong = song
                    } else if let start = playable.firstIndex(where: { $0.videoId == song.videoId }) {
                        playAddonSongs(playable, startAt: start)
                    }
                }
                if index < songs.count - 1 {
                    Divider().padding(.leading, BrowseMetrics.rowDividerInset)
                }
            }
        }
    }

    private var recentSearches: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.recentSearches)
                    .font(BrowseFont.headline)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.clear) { history.clear() }
                    .font(BrowseFont.title)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("search.clearHistory")
            }
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.vertical, 10)
            ForEach(history.recent) { entity in
                RecentSearchRow(entity: entity) { openHistory(entity) } onRemove: {
                    history.remove(id: entity.id)
                }
            }
        }
    }

    private func resultList(_ rows: [SearchResult]) -> some View {
        let inLibrary = search.searchSource == .library || search.scope == .library
        let activeFilter = inLibrary ? SearchFilter.all : search.filter
        let top = rows.lazy.compactMap { row -> Song? in
            if case .topTrack(let song) = row { return song } else { return nil }
        }.first
        let sections = SearchSection.sections(rows, filter: activeFilter)
        let ordered = sections.flatMap(\.rows)
        let total = ordered.count
        // Rank the promoted result and the list together so the same hit only lights up once.
        let promoted = !inLibrary && activeFilter == .all ? top : nil
        let displayed = (promoted.map { [SearchResult.topTrack($0)] } ?? []) + ordered
        let current = PlayingMatch.index(in: displayed, current: model.player.currentSong, song: \.song)
        let offset = promoted == nil ? 0 : 1
        let librarySongs = inLibrary ? rows.compactMap(\.song) : []
        return LazyVStack(alignment: .leading, spacing: 0) {
            if let top = promoted {
                TopResultCard(song: top, isCurrent: current == 0) { playSong(top) } onPlaylist: {
                    history.record(SearchHistoryEntity(song: top))
                    model.router.present(.playlistPicker([top]))
                } onMenu: {
                    model.router.present(.songActions(top))
                }
            }
            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                if let title = section.title {
                    Text(title)
                        .font(BrowseFont.titleSmall)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, BrowseMetrics.gutter)
                        .padding(.top, 16)
                        .padding(.bottom, 6)
                }
                let before = sections[..<sectionIndex].reduce(0) { $0 + $1.rows.count }
                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                    resultRow(row, isCurrent: current == offset + before + index, librarySongs: librarySongs)
                        .onAppear { search.rowAppeared(at: before + index, of: total) }
                        .prefetchingCovers(after: before + index, in: ordered, covers: Self.cover)
                    if index < section.rows.count - 1 {
                        Divider().padding(.leading, BrowseMetrics.rowDividerInset)
                    }
                }
            }
            if search.loadingMore {
                ForEach(0..<3, id: \.self) { BrowseRowSkeleton(index: $0, circular: search.filter == .artists) }
            }
        }
    }

    @ViewBuilder
    private func resultRow(_ row: SearchResult, isCurrent: Bool, librarySongs: [Song]) -> some View {
        let inLibrary = search.searchSource == .library || search.scope == .library
        switch row {
        case .topTrack(let song):
            if search.filter != .all || inLibrary {
                SongRow(song: song, isCurrent: isCurrent) {
                    if inLibrary, let start = librarySongs.firstIndex(where: { $0.videoId == song.videoId }) {
                        playLibrarySongs(librarySongs, startAt: start)
                    } else {
                        playSong(song)
                    }
                }
            }
        case .track(let song):
            // The shared row: tap, the More button, long-press → song menu, swipe → queue.
            SongRow(song: song, isCurrent: isCurrent) {
                if inLibrary, let start = librarySongs.firstIndex(where: { $0.videoId == song.videoId }) {
                    playLibrarySongs(librarySongs, startAt: start)
                } else {
                    playSong(song)
                }
            }
        case .browse(let item):
            // Holding an artist does nothing, as on Android.
            BrowseResultRow(item: item, onTap: { openBrowse(item) },
                            onMenu: item.type == .artist ? nil : { model.router.present(.browseActions(item)) })
        }
    }

    // MARK: - Actions

    /// The cover a result row draws; the top result is its own card.
    private static func cover(_ row: SearchResult) -> [String?] {
        switch row {
        case .topTrack: []
        case .track(let song): [song.thumbnailUrl]
        case .browse(let item): [item.thumbnailUrl]
        }
    }

    /// Search hits are alternatives to each other, not a running order: play the one tapped as a
    /// one-off and let AutoPlay carry on from it.
    private func playSong(_ song: Song) { BrowseNavigator(app: model).playSearchHit(song) }

    private func playLibrarySongs(_ songs: [Song], startAt index: Int) {
        _ = model.player.play(songs, startAt: index, source: QueueSource(title: L10n.localMusic, type: .browse, id: "local:all"))
    }

    private func playAddonSongs(_ songs: [Song], startAt index: Int) {
        _ = model.player.play(songs, startAt: index, source: QueueSource(title: L10n.searchSourceAddons, type: .search))
    }

    private func openBrowse(_ item: BrowseItem) { BrowseNavigator(app: model).openSearchHit(item) }

    private func openHistory(_ entity: SearchHistoryEntity) { BrowseNavigator(app: model).openRecent(entity) }

    private func isAddonSongBlocked(_ song: Song) -> Bool {
        AddonSongQuality.isBlocked(song, registry: model.sourceRegistry, ceiling: activeQualityCeiling)
    }

    private func addonBlockedMessage(for song: Song) -> String {
        AddonSongQuality.blockedMessage(song, registry: model.sourceRegistry, ceiling: activeQualityCeiling, metered: metered)
    }

    /// A search handed over by a deep link or Siri: run it, and play the best match if asked.
    private func consumePendingSearch() {
        wireSources()
        guard let pending = model.router.pendingSearch else { return }
        model.router.pendingSearch = nil
        setFocus(false)
        search.searchFromOutside(pending.query)
        pendingPlay = pending.play ? pending.query : nil
        playPendingIfReady()
    }

    private func wireSources() {
        if search.catalog == nil { search.catalog = model.repository }
        if search.searchLibrary == nil {
            let app = model
            search.searchLibrary = { query in
                await Self.libraryMatches(for: query, in: app)
            }
        }
        if search.searchAddons == nil {
            let app = model
            search.searchAddons = { query, publish in
                await Self.addonMatches(for: query, in: app, publish: publish)
            }
        }
        if search.onRecordAddonQuery == nil {
            let history = self.history
            search.onRecordAddonQuery = { query in
                history.recordAddonQuery(query)
            }
        }
    }

    #if DEBUG
    private func applyDebugLaunch() {
        if let text = BrowseDebugLaunch.take("typing:") {
            search.onQueryChange(text)
            return
        }
        if BrowseDebugLaunch.take("searchLibrary") != nil {
            search.setSearchSource(.library)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                setFocus(false)
            }
            return
        }
        if BrowseDebugLaunch.take("searchAddonsDemo") != nil {
            for term in ["Daft Punk Lossless", "Random Access Memories", "Blinding Lights FLAC"] {
                history.recordAddonQuery(term)
            }
            search.setSearchSource(.addons)
            let sampleSongs = [
                Song(
                    videoId: SourceRegistry.trackKey(configId: "demo-addon", trackId: "1"),
                    title: "Instant Crush (feat. Julian Casablancas)",
                    artist: "Daft Punk",
                    thumbnailUrl: "https://i.ytimg.com/vi/khnokW3Mw24/hqdefault.jpg",
                    durationText: "5:37",
                    sourceQuality: .hiRes
                ),
                Song(
                    videoId: SourceRegistry.trackKey(configId: "demo-addon", trackId: "2"),
                    title: "Get Lucky (feat. Pharrell Williams)",
                    artist: "Daft Punk",
                    thumbnailUrl: "https://i.ytimg.com/vi/5NV6Rdv1a3I/hqdefault.jpg",
                    durationText: "6:09",
                    sourceQuality: .lossless
                ),
                Song(
                    videoId: SourceRegistry.trackKey(configId: "demo-addon", trackId: "3"),
                    title: "Giorgio by Moroder",
                    artist: "Daft Punk",
                    thumbnailUrl: "https://i.ytimg.com/vi/zhl-Cs1-sG4/hqdefault.jpg",
                    durationText: "9:04",
                    sourceQuality: .dolby
                ),
            ]
            search.searchAddons = { _, _ in .results(sampleSongs) }
            search.searchFor("Daft Punk")
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                setFocus(false)
            }
            return
        }
        if BrowseDebugLaunch.take("searchAddons") != nil {
            for term in ["Daft Punk Lossless", "Random Access Memories", "Blinding Lights FLAC"] {
                history.recordAddonQuery(term)
            }
            search.setSearchSource(.addons)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                setFocus(false)
            }
            return
        }
        if BrowseDebugLaunch.target == "search", BrowseDebugLaunch.take("search") != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                setFocus(false)
            }
            return
        }
    }
    #endif

    private enum SingleAddonSearchResult: Sendable {
        case songs([Song])
        case failed(String)
    }

    private static func addonMatches(for query: String, in model: AppModel, publish: @MainActor ([Song]) -> Void) async -> AddonSearchOutcome {
        let addons = model.sourceRegistry.active().compactMap { $0 as? AddonSource }
        guard !addons.isEmpty else { return .noAddons }
        let timeout = Self.addonSearchTimeout
        let limit = Self.addonSearchLimit
        var perAddon: [SingleAddonSearchResult] = Array(repeating: .songs([]), count: addons.count)
        await withTaskGroup(of: (Int, SingleAddonSearchResult).self) { group in
            for (index, addon) in addons.enumerated() {
                group.addTask {
                    let result = await Self.searchSingleAddon(addon, query: query, limit: limit, timeout: timeout)
                    return (index, result)
                }
            }
            var preview: [Song] = []
            var remaining = addons.count
            for await (index, result) in group {
                perAddon[index] = result
                remaining -= 1
                if remaining > 0, case .songs(let songs) = result, !songs.isEmpty {
                    preview.append(contentsOf: songs)
                    publish(preview)
                }
            }
        }
        let songLists = perAddon.compactMap { result -> [Song]? in
            guard case .songs(let songs) = result else { return nil }
            return songs
        }
        let failures = perAddon.compactMap { result -> String? in
            guard case .failed(let message) = result else { return nil }
            return message
        }
        let longest = songLists.map(\.count).max() ?? 0
        var merged: [Song] = []
        merged.reserveCapacity(songLists.reduce(0) { $0 + $1.count })
        for i in 0..<longest {
            for list in songLists where i < list.count {
                merged.append(list[i])
            }
        }
        if merged.isEmpty && !failures.isEmpty {
            return .error(failures.joined(separator: "\n"))
        }
        return .results(merged, warning: failures.isEmpty ? nil : failures.joined(separator: "\n"))
    }

    private nonisolated static func searchSingleAddon(
        _ addon: AddonSource,
        query: String,
        limit: Int,
        timeout: Duration
    ) async -> SingleAddonSearchResult {
        await withDeadline(timeout) { () async -> SingleAddonSearchResult? in
            switch await addon.searchOutcome(query, limit: limit, waitForAll: true, tier: nil) {
            case .success(let songs):
                return .songs(songs)
            case .failure(let error):
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                searchScreenLog.warning("Addon search failed for \(addon.displayName, privacy: .public): \(reason, privacy: .public)")
                return .failed(L10n.addonSearchError(addon.displayName, reason))
            }
        } ?? {
            searchScreenLog.warning("Addon search timed out for \(addon.displayName, privacy: .public)")
            return .failed(L10n.addonSearchTimeout(addon.displayName))
        }()
    }

    private static func libraryMatches(for query: String, in model: AppModel) async -> [SearchResult] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        async let localList = model.downloadLibrary.listSongs(includeImported: true)
        async let cachedList = model.offlineBackup.songs()

        let store = CollectionsStore.shared(for: model)

        let localSongs = await localList + (model.settings.localMusicMediaLibraryEnabled
            ? await LocalMediaLibrarySync.shared.refreshIfAuthorized(store: model.downloadLibrary.store, force: false)
            : [])
        let cachedSongs = await cachedList
        let isOnline = model.network.status.isOnline
        let libraryPage = store.ownLibrary

        func matches(_ values: [String?]) -> Bool {
            let searchable = values.compactMap { $0 }.filter { !$0.isEmpty }
            guard !searchable.isEmpty else { return false }
            return tokens.allSatisfy { token in
                searchable.contains { $0.localizedStandardContains(token) }
            }
        }

        var seenVideoIds = Set<String>()
        var songPool: [Song] = []
        for song in localSongs + cachedSongs + (libraryPage?.likedSongs ?? []) + (libraryPage?.librarySongs ?? []) {
            if seenVideoIds.insert(song.videoId).inserted {
                songPool.append(song)
            }
        }

        let leading = tokens.first ?? ""
        let matchedSongs = songPool
            .filter { matches([$0.title, $0.artist, $0.albumName]) }
            .sorted { lhs, rhs in
                let lhsPrefix = lhs.title.localizedStandardContains(leading) && lhs.title.lowercased().hasPrefix(leading.lowercased())
                let rhsPrefix = rhs.title.localizedStandardContains(leading) && rhs.title.lowercased().hasPrefix(leading.lowercased())
                if lhsPrefix != rhsPrefix { return lhsPrefix }
                let lhsLocal = lhs.localUri != nil
                let rhsLocal = rhs.localUri != nil
                if lhsLocal != rhsLocal { return lhsLocal }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }

        var seenBrowseIds = Set<String>()
        var browsePool: [BrowseItem] = []

        func appendBrowse(_ item: BrowseItem) {
            let normalizedId = item.browseId.hasPrefix(LocalBrowseID.playlistPrefix)
                ? String(item.browseId.dropFirst(LocalBrowseID.playlistPrefix.count))
                : item.browseId
            guard seenBrowseIds.insert(normalizedId).inserted else { return }
            browsePool.append(item)
        }

        if !isOnline {
            for collection in model.downloadLibrary.collectionsAmong(localSongs) {
                appendBrowse(BrowseItem(
                    browseId: LocalBrowseID.playlistPrefix + collection.id,
                    title: collection.title,
                    subtitle: collection.subtitle,
                    thumbnailUrl: collection.thumbnailUrl,
                    type: collection.playlist ? .playlist : .album
                ))
            }
        }
        for playlist in store.ownPlaylists {
            appendBrowse(BrowseItem(
                browseId: playlist.browseId,
                title: playlist.title,
                subtitle: playlist.subtitle,
                thumbnailUrl: playlist.thumbnailUrl,
                type: .playlist
            ))
        }
        if isOnline {
            for collection in model.downloadLibrary.collectionsAmong(localSongs) {
                appendBrowse(BrowseItem(
                    browseId: LocalBrowseID.playlistPrefix + collection.id,
                    title: collection.title,
                    subtitle: collection.subtitle,
                    thumbnailUrl: collection.thumbnailUrl,
                    type: collection.playlist ? .playlist : .album
                ))
            }
        }
        for shelf in libraryPage?.shelves ?? [] {
            for item in shelf.items {
                guard let browse = item.asBrowseItem(), !LocalBrowseID.isLocal(browse.browseId) else { continue }
                appendBrowse(browse)
            }
        }

        let matchedBrowse = browsePool
            .filter { matches([$0.title, $0.subtitle]) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        return matchedSongs.map(SearchResult.track) + matchedBrowse.map(SearchResult.browse)
    }

    private func playPendingIfReady() {
        guard let query = pendingPlay, query == search.query else { return }
        switch search.results {
        case .success(let rows):
            // A shorter query's rows shown meanwhile are not what was asked for.
            guard search.resultsAreFinal else { return }
            pendingPlay = nil
            if let first = rows.lazy.compactMap(\.song).first { playSong(first) }
        case .error:
            pendingPlay = nil
        default:
            break
        }
    }
}

/// The quality-ceiling rule every path into an Addons track answers to — the rows Search draws on
/// tap and swipe, and the menus those rows open — so no way around it queues a track the ceiling
/// refuses.
enum AddonSongQuality {
    static func isBlocked(_ song: Song, registry: SourceRegistry, ceiling: AudioQuality) -> Bool {
        guard let configId = SourceRegistry.parseTrackKey(song.videoId)?.configId,
              let kind = registry.config(configId)?.kind else {
            return false
        }
        return !ceiling.permits(kind)
    }

    static func blockedMessage(_ song: Song, registry: SourceRegistry, ceiling: AudioQuality, metered: Bool) -> String {
        let addonName = SourceRegistry.parseTrackKey(song.videoId)
            .flatMap { registry.config($0.configId)?.displayName }
            ?? L10n.searchSourceAddons
        return L10n.addonBlockedQuality(
            metered ? L10n.mobileData : L10n.wifi,
            ceiling.settingsLabel,
            addonName
        )
    }
}

/// The system search field under the bar, which stays in view while typing.
private struct SystemSearchBar: ViewModifier {
    @Binding var text: String
    let prompt: String
    let focus: FocusState<Bool>.Binding
    @Binding var presented: Bool

    func body(content: Content) -> some View {
        let placement = SearchFieldPlacement.navigationBarDrawer(displayMode: .always)
        if #available(iOS 18.0, *) {
            content
                .searchable(text: $text, placement: placement, prompt: Text(prompt))
                .searchFocused(focus)
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            content.searchable(text: $text, isPresented: $presented, placement: placement, prompt: Text(prompt))
        }
    }
}
