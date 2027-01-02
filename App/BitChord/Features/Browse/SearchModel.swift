import BitChordCore
import Foundation
import InnerTube
import os

private let searchModelLog = Logger(subsystem: "com.music.bitchord", category: "Search")

enum SearchSource: Int, CaseIterable, Hashable, Identifiable {
    case youtube
    case library
    case addons

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .youtube: return L10n.searchSourceYoutube
        case .library: return L10n.library
        case .addons: return L10n.searchSourceAddons
        }
    }

    var placeholder: String {
        switch self {
        case .youtube: return L10n.searchHint
        case .library: return L10n.searchLibraryHint
        case .addons: return L10n.searchAddonsHint
        }
    }

    var emptyMessage: String {
        switch self {
        case .youtube: return L10n.searchEmpty
        case .library: return L10n.searchLibraryEmpty
        case .addons: return L10n.searchAddonsEmpty
        }
    }
}

enum AddonSearchOutcome: Sendable {
    case noAddons
    case error(String)
    case results([Song], warning: String? = nil)
}

enum SearchScope: Equatable, Hashable, Identifiable {
    case catalog(SearchFilter)
    case library

    var id: String {
        switch self {
        case .catalog(let filter): return filter.rawValue
        case .library: return "LIBRARY"
        }
    }
}

/// Search's state (ports the search half of ui/MainViewModel.kt: `onQueryChange`, `submitSearch`,
/// `searchFor`, `onFilterChange`, the search / suggestion / typeahead pipelines and
/// `loadMoreSearchResults`).
///
/// Typing never runs a search: it asks for text completions (after 180 ms) and a handful of live
/// results (after 350 ms), shown while the field is mid-edit. A search runs only on a deliberate
/// act — the keyboard's Search key, a suggestion, a filter pill — and shows at once whatever an
/// earlier search already knows (the exact query, or the longest earlier query it extends), so the
/// spinner is only for something genuinely new. Every request carries an id; an answer to anything
/// but the newest is dropped, whether it succeeded or failed.
@MainActor
@Observable
final class SearchModel {
    static let youtubeFilters: [SearchFilter] = SearchFilter.allCases

    static var allScopes: [SearchScope] {
        [
            .catalog(.all),
            .library,
            .catalog(.songs),
            .catalog(.videos),
            .catalog(.albums),
            .catalog(.artists),
            .catalog(.playlists),
        ]
    }

    /// Which catalogue the Search tab is pointed at (YouTube Music, Local Library, or Addons).
    private(set) var searchSource: SearchSource = .youtube
    /// What is in the field.
    private(set) var query = ""
    private(set) var filter: SearchFilter = .all
    private(set) var scope: SearchScope = .catalog(.all)
    /// Nil until something has been searched (the page then shows recent searches).
    private(set) var results: LoadState<[SearchResult]>?
    private(set) var addonWarning: String?
    /// Nil until an Addons query has been submitted.
    private(set) var addonResults: LoadState<[Song]>?
    /// Whether `results` answer the query in the field. False while an earlier, shorter query's
    /// rows stand in for it until the real answer lands.
    private(set) var resultsAreFinal = false
    private(set) var loadingMore = false
    /// The typed text first, then YouTube's completions; non-empty only while the field is mid-edit.
    private(set) var suggestions: [String] = []
    /// Live media rows under the completions while typing.
    private(set) var typeahead: [SearchResult] = []
    /// Why the live rows for the typed text could not be fetched.
    private var typeaheadFailure: String?
    /// Bumped for every new request, so the list returns to the top.
    private(set) var scrollResetTrigger = 0

    @ObservationIgnored var catalog: BrowseCatalog?
    @ObservationIgnored var searchLibrary: (@MainActor (String) async -> [SearchResult])?
    @ObservationIgnored var searchAddons: (@MainActor (String, @MainActor ([Song]) -> Void) async -> AddonSearchOutcome)?
    @ObservationIgnored var onRecordAddonQuery: (@MainActor (String) -> Void)?
    @ObservationIgnored private var searchSubmitted = false
    @ObservationIgnored private var newestRequestId = 0
    @ObservationIgnored private var addonRequestId = 0
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var cache = SearchCache(capacity: SearchModel.cacheEntries)
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private var addonSearchTask: Task<Void, Never>?
    @ObservationIgnored private let suggestDelay: Duration
    @ObservationIgnored private let typeaheadDelay: Duration

    /// `SUGGEST_DEBOUNCE_MS`: long enough that "cold" isn't four lookups, short enough that the
    /// list is up before the next letter.
    nonisolated static let suggestDebounce: Duration = .milliseconds(180)
    /// `TYPEAHEAD_MEDIA_DEBOUNCE_MS`: a media lookup is heavier than a completion.
    nonisolated static let typeaheadDebounce: Duration = .milliseconds(350)
    /// `TYPEAHEAD_MAX_RESULTS`.
    static let typeaheadMaxResults = 8
    /// `SEARCH_CACHE_ENTRIES`.
    static let cacheEntries = 100
    /// How many completions show under the field (the typed text itself is left out; it's in the field).
    static let visibleSuggestions = 3

    private struct Session: Equatable {
        let key: String
        let requestId: Int
        let filter: SearchFilter
        var continuation: String?
    }

    init(catalog: BrowseCatalog? = nil, suggestDelay: Duration = SearchModel.suggestDebounce,
         typeaheadDelay: Duration = SearchModel.typeaheadDebounce) {
        self.catalog = catalog
        self.suggestDelay = suggestDelay
        self.typeaheadDelay = typeaheadDelay
    }

    /// The field is mid-edit: completions replace the results, and the filter pills hide.
    var isSuggesting: Bool { !suggestions.isEmpty }
    /// The completions to draw (the echo of the typed text dropped, at most three).
    var visibleSuggestions: [String] { Array(suggestions.dropFirst().prefix(Self.visibleSuggestions)) }
    /// Live rows show only alongside completions, never under committed results.
    var showsTypeahead: Bool { isSuggesting && !typeahead.isEmpty }
    /// Said in place of the list when typing has nothing to show because the lookup failed.
    var suggestionsFailure: String? {
        isSuggesting && visibleSuggestions.isEmpty && typeahead.isEmpty ? typeaheadFailure : nil
    }
    /// The filter pills: once there's a result set to narrow on YouTube (an empty or failed one
    /// included, so the control to leave it stays), and not while typing.
    var showsFilters: Bool { searchSource == .youtube && scope != .library && results != nil && !isSuggesting }

    // MARK: - Input

    func onQueryChange(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            searchSubmitted = false
            suggestions = []
            typeahead = []
            results = nil
            addonResults = nil
            resultsAreFinal = false
            newestRequestId += 1
            addonRequestId += 1
            session = nil
            loadingMore = false
            scrollResetTrigger += 1
            suggestTask?.cancel()
            previewTask?.cancel()
            addonSearchTask?.cancel()
            return
        }
        if searchSource == .library || scope == .library {
            searchSubmitted = true
            suggestions = []
            typeahead = []
            suggestTask?.cancel()
            previewTask?.cancel()
            newestRequestId += 1
            suggestTask = Task {
                try? await Task.sleep(for: suggestDelay)
                guard !Task.isCancelled else { return }
                runSearch()
            }
            return
        }
        if searchSource == .addons {
            addonRequestId += 1
            addonSearchTask?.cancel()
            addonResults = nil
            searchSubmitted = false
            suggestions = []
            typeahead = []
            suggestTask?.cancel()
            previewTask?.cancel()
            return
        }
        searchSubmitted = false
        newestRequestId += 1
        session = nil
        loadingMore = false
        resultsAreFinal = false
        requestCompletions(for: newValue)
    }

    /// The Search key: runs what's in the field.
    func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchSubmitted = true
        suggestTask?.cancel()
        previewTask?.cancel()
        suggestions = []
        typeahead = []
        if searchSource == .addons {
            runAddonSearch(trimmed)
        } else {
            runSearch(refresh: true)
        }
    }

    /// A term picked from a list (a suggestion): as deliberate as submitting, so it searches now.
    func searchFor(_ term: String) {
        query = term
        submit()
    }

    /// A search handed over from outside the screen (a link, Siri): whatever pill was up before
    /// doesn't narrow it. One request, for the unfiltered query.
    func searchFromOutside(_ term: String) {
        searchSource = .youtube
        scope = .catalog(.all)
        filter = .all
        searchFor(term)
    }

    func setSearchSource(_ source: SearchSource) {
        guard source != searchSource else { return }
        searchSource = source
        suggestTask?.cancel()
        previewTask?.cancel()
        suggestions = []
        typeahead = []
        scrollResetTrigger += 1
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch source {
        case .youtube:
            scope = .catalog(filter)
            if trimmed.isEmpty {
                results = nil
                resultsAreFinal = false
            } else {
                submit()
            }
        case .library:
            scope = .library
            if trimmed.isEmpty {
                results = nil
                resultsAreFinal = false
            } else {
                searchSubmitted = true
                runSearch()
            }
        case .addons:
            scope = .catalog(filter)
            if trimmed.isEmpty {
                addonResults = nil
            } else {
                submit()
            }
        }
    }

    func onFilterChange(_ value: SearchFilter) {
        onScopeChange(.catalog(value))
    }

    func onScopeChange(_ value: SearchScope) {
        guard value != scope || (value != .library && searchSource != .youtube) else { return }
        scope = value
        switch value {
        case .catalog(let nextFilter):
            searchSource = .youtube
            filter = nextFilter
        case .library:
            searchSource = .library
        }
        suggestTask?.cancel()
        previewTask?.cancel()
        suggestions = []
        typeahead = []
        searchSubmitted = true
        runSearch()
    }

    // MARK: - Searching

    private func runAddonSearch(_ trimmedQuery: String) {
        onRecordAddonQuery?(trimmedQuery)
        addonSearchTask?.cancel()
        addonRequestId += 1
        let id = addonRequestId
        scrollResetTrigger += 1
        guard let searchAddons else {
            addonResults = .error(L10n.searchAddonsNone)
            return
        }
        addonWarning = nil
        addonResults = .loading
        addonSearchTask = Task {
            let outcome = await searchAddons(trimmedQuery) { songs in
                guard !Task.isCancelled, id == addonRequestId else { return }
                addonResults = .success(songs)
            }
            guard !Task.isCancelled, id == addonRequestId else { return }
            switch outcome {
            case .noAddons:
                addonResults = .error(L10n.searchAddonsNone)
            case .error(let message):
                addonResults = .error(message)
            case .results(let songs, let warning):
                addonWarning = warning
                addonResults = .success(songs)
            }
        }
    }

    func libraryDidLoad() {
        guard searchSource == .library, !query.isEmpty else { return }
        runSearch(resetScroll: false)
    }

    private func runSearch(refresh: Bool = false, resetScroll: Bool = true) {
        let query = self.query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            newestRequestId += 1
            session = nil
            loadingMore = false
            results = nil
            resultsAreFinal = false
            return
        }
        newestRequestId += 1
        let id = newestRequestId
        if resetScroll { scrollResetTrigger += 1 }
        session = nil
        loadingMore = false
        if scope == .library || searchSource == .library {
            guard let searchLibrary else {
                results = .error(L10n.searchLibraryNoResults(trimmed))
                resultsAreFinal = true
                return
            }
            if results == nil { results = .loading }
            resultsAreFinal = false
            Task {
                let matched = await searchLibrary(query)
                guard id == newestRequestId else { return }
                results = matched.isEmpty ? .error(L10n.searchLibraryNoResults(trimmed)) : .success(matched)
                resultsAreFinal = true
            }
            return
        }
        let filter = self.filter
        let key = Self.cacheKey(trimmed, filter)
        // Something to look at immediately: the exact answer if this query ran before, else the
        // closest earlier one. Only fall back to the skeleton with neither.
        let exact = cache.get(key)
        let shown = exact?.rows ?? cache.prefixMatch(trimmed, filter: filter)
        results = shown.map { .success($0) } ?? .loading
        // Only a filter change can finish from cache. Resubmitting refreshes account ranking.
        resultsAreFinal = exact != nil && !refresh
        if let exact, !refresh {
            session = Session(key: key, requestId: id, filter: filter, continuation: exact.continuation)
            return
        }
        guard let catalog else { return }
        Task {
            let outcome: Result<InnerTubeParser.SearchPage, Error>
            do {
                outcome = .success(try await catalog.searchPage(query: trimmed, filter: filter))
            } catch {
                outcome = .failure(error)
            }
            // A search that has been superseded doesn't land, whatever its outcome.
            guard id == newestRequestId else { return }
            switch outcome {
            case .success(let page):
                if page.rows.isEmpty {
                    results = .error(L10n.noResults)
                } else {
                    let rows = Self.rankedSongs(page.rows, query: trimmed, filter: filter)
                    cache.put(key, SearchCache.Entry(rows: rows, continuation: page.continuation))
                    session = Session(key: key, requestId: id, filter: filter, continuation: page.continuation)
                    results = .success(rows)
                    resultsAreFinal = true
                }
            case .failure(let error):
                searchModelLog.warning("YouTube search failed: \(error.localizedDescription, privacy: .public)")
                if let exact {
                    session = Session(key: key, requestId: id, filter: filter, continuation: exact.continuation)
                    resultsAreFinal = true
                } else {
                    results = .error(BrowseErrorText.friendly(error))
                }
            }
        }
    }

    /// The next page, only once the list reaches its end.
    func loadMore() async {
        guard searchSource == .youtube, let session, let token = session.continuation, !loadingMore, let catalog else { return }
        loadingMore = true
        let next = try? await catalog.searchContinuation(token: token, filter: session.filter)
        guard self.session == session, session.requestId == newestRequestId else { return }
        if let next {
            let current = results?.value ?? []
            var seen = Set<String>()
            let merged = (current + next.rows).filter { seen.insert(Self.identity($0)).inserted }
            let nextContinuation = (merged.count > current.count && next.continuation != token) ? next.continuation : nil
            cache.put(session.key, SearchCache.Entry(rows: merged, continuation: nextContinuation))
            self.session?.continuation = nextContinuation
            results = .success(merged)
        }
        loadingMore = false
    }

    /// Whether another page can be asked for.
    var canLoadMore: Bool { searchSource == .youtube && session?.continuation != nil && !loadingMore }

    /// How many rows from the end a row coming into view asks for the next page: half of a page of
    /// about 20, so it lands before the reader gets there. Android waits until the last visible row
    /// is within four of the end, and a quick scroll then reaches the bottom with the page in flight.
    static let pagingLead = 10

    /// The row at `index` of `total` came into view.
    func rowAppeared(at index: Int, of total: Int) {
        guard index >= total - Self.pagingLead, canLoadMore else { return }
        Task { await loadMore() }
    }

    // MARK: - Completions and typeahead

    /// Whether a list for `input` is still wanted: not once the field moved on or searched.
    private func stillWanted(_ input: String) -> Bool { query == input && !searchSubmitted }

    private func requestCompletions(for input: String) {
        suggestTask?.cancel()
        previewTask?.cancel()
        guard searchSource == .youtube, let catalog else { return }
        suggestions = [input]
        typeahead = []
        typeaheadFailure = nil
        let mediaDeadline = ContinuousClock.now.advanced(by: typeaheadDelay)
        suggestTask = Task {
            do {
                try await Task.sleep(for: suggestDelay)
                guard stillWanted(input) else { return }
                let response = try await catalog.searchCompletions(input: input)
                guard !Task.isCancelled, stillWanted(input) else { return }
                suggestions = [input] + response.queries.filter { $0.caseInsensitiveCompare(input) != .orderedSame }
                if !response.rows.isEmpty {
                    previewTask?.cancel()
                    try await Task.sleep(until: mediaDeadline, clock: .continuous)
                    guard !Task.isCancelled, stillWanted(input) else { return }
                    typeahead = Array(response.rows.prefix(Self.typeaheadMaxResults))
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                searchModelLog.warning("Search suggestions failed: \(error.localizedDescription, privacy: .public)")
                if stillWanted(input) { typeaheadFailure = BrowseErrorText.friendly(error) }
            }
        }
        previewTask = Task {
            do {
                try await Task.sleep(until: mediaDeadline, clock: .continuous)
                guard !Task.isCancelled, stillWanted(input) else { return }
                let cards = try await catalog.searchTypeahead(input: input).rows
                guard !Task.isCancelled, stillWanted(input) else { return }
                typeahead = Array(cards.prefix(Self.typeaheadMaxResults))
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                searchModelLog.warning("Search preview failed: \(error.localizedDescription, privacy: .public)")
                if stillWanted(input) { typeaheadFailure = BrowseErrorText.friendly(error) }
            }
        }
    }

    // MARK: - Helpers

    /// Language qualifiers in a query describe the song, independently of the app's UI language.
    private static let languageNames: Set<String> = {
        let english = Locale(identifier: "en")
        return Set(Locale.LanguageCode.isoLanguageCodes.compactMap { code in
            guard code.identifier.count == 2 else { return nil }
            return english.localizedString(forLanguageCode: code.identifier)?.lowercased()
        })
    }()

    /// Keep the server's order unless it promoted an unrelated song over a full title match.
    /// A transliteration can double a different letter ("bindass" vs "bindaas").
    private static func rankedSongs(_ rows: [SearchResult], query: String, filter: SearchFilter) -> [SearchResult] {
        guard filter == .all || filter == .songs, let first = rows.first, let top = first.song else { return rows }
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        func normalized(_ text: String) -> String {
            text.replacingOccurrences(of: #"([a-z])\1+"#, with: "$1", options: .regularExpression)
        }
        var terms = words(query)
        while let last = terms.last, last == "song" || languageNames.contains(last) {
            terms.removeLast()
        }
        let title = normalized(terms.joined(separator: " "))
        guard title.count >= 4 else { return rows }
        let promoted = normalized(words(top.title + " " + top.artist).joined(separator: " "))
        guard !" \(promoted) ".contains(" \(title) ") else { return rows }
        // Only consider nearby catalogue songs. Never replace a browse card or a video.
        guard let index = rows.indices.dropFirst().prefix(8).first(where: { index in
            guard case .track(let song) = rows[index], !song.isVideo else { return false }
            return normalized(words(song.title).joined(separator: " ")) == title
        }), let match = rows[index].song else { return rows }
        var ranked = rows
        ranked.remove(at: index)
        if case .topTrack = first {
            ranked[0] = .track(top)
            ranked.insert(.topTrack(match), at: 0)
        } else {
            ranked.insert(.track(match), at: 0)
        }
        return ranked
    }

    static func cacheKey(_ query: String, _ filter: SearchFilter) -> String { "\(filter.rawValue):\(query)" }

    static func identity(_ row: SearchResult) -> String {
        switch row {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }
}

/// An LRU of search answers (Android's `LruCache<String, SearchCacheEntry>`).
struct SearchCache {
    struct Entry: Equatable {
        var rows: [SearchResult]
        var continuation: String?
    }

    let capacity: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func get(_ key: String) -> Entry? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry
    }

    mutating func put(_ key: String, _ entry: Entry) {
        entries[key] = entry
        touch(key)
        while order.count > capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }

    /// The rows of the longest earlier query (same filter) that `query` starts with.
    func prefixMatch(_ query: String, filter: SearchFilter) -> [SearchResult]? {
        let prefix = "\(filter.rawValue):"
        return entries
            .filter { key, _ in
                guard key.hasPrefix(prefix) else { return false }
                let earlier = String(key.dropFirst(prefix.count))
                return query.lowercased().hasPrefix(earlier.lowercased())
            }
            .max { $0.key.count < $1.key.count }?
            .value.rows
    }

    private mutating func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// Ports `searchSections`: the unfiltered page split by kind so its mix reads at a glance; any
/// other filter is one untitled run.
struct SearchSection: Identifiable {
    let title: String?
    let rows: [SearchResult]
    var id: String { title ?? "all" }

    static func sections(_ rows: [SearchResult], filter: SearchFilter) -> [SearchSection] {
        guard filter == .all else { return [SearchSection(title: nil, rows: rows)] }
        func browse(_ type: BrowseType) -> [SearchResult] {
            rows.filter { if case .browse(let item) = $0 { return item.type == type } else { return false } }
        }
        let tracks = rows.filter { if case .track = $0 { return true } else { return false } }
        return [
            SearchSection(title: L10n.songs, rows: tracks),
            SearchSection(title: L10n.artists, rows: browse(.artist)),
            SearchSection(title: L10n.albums, rows: browse(.album)),
            SearchSection(title: L10n.playlists, rows: browse(.playlist)),
            SearchSection(title: BrowseStrings.sectionMore, rows: browse(.other)),
        ].filter { !$0.rows.isEmpty }
    }
}
