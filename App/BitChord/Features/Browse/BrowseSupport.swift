import BitChordCore
import Foundation
import InnerTube
import SwiftUI

// Shared plumbing for the Browse screens (Home, Explore, a mood/genre page, Search): the slice of
// YTMusicRepository they call, Android's `friendly()` error text, the page metrics of
// ui/components/Common.kt, and the few strings Android hard-codes in English.

/// What the Browse screens ask of YouTube Music.
///
/// A protocol only so the view models can be driven by a scripted catalogue in tests; the app
/// passes ``YTMusicRepository`` (which conforms as is), and the app-hosted tests also run the real
/// repository over a stubbed `URLSession`.
protocol BrowseCatalog: Sendable {
    func recentHistory() async -> [Song]
    func watchQueue(_ target: WatchTarget) async throws -> [Song]
    func artistLanding(browseId: String) async throws -> ArtistPage
    func home() async throws -> HomeFeed
    func homeRecentlyPlayed() async throws -> HomeShelf?
    func homeSupplement(browseId: String) async throws -> [HomeShelf]
    func moreHome(token: String) async throws -> HomeFeed
    func moodAndGenres() async throws -> [MoodGenreSection]
    func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf]
    func moodGenreArtwork(browseId: String, params: String?) async throws -> String?
    func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage
    func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage
    func searchSuggestions(input: String) async throws -> [String]
    func searchCompletions(input: String) async throws -> (queries: [String], rows: [SearchResult])
    func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage
}

extension BrowseCatalog {
    /// Catalogues with only text completions still use the separate media lookup.
    func searchCompletions(input: String) async throws -> (queries: [String], rows: [SearchResult]) {
        do {
            return (try await searchSuggestions(input: input), [])
        } catch {
            if !(error is CancellationError) { DebugLog.w("Search", "Could not load text suggestions", error: error) }
            throw error
        }
    }

    func playlistAsAudio(playlistId: String) async throws -> [Song] {
        guard let repo = self as? YTMusicRepository else { return [] }
        return try await repo.playlistAsAudio(playlistId: playlistId)
    }

    func mixedForYou() async throws -> [ShelfItem] {
        guard let repo = self as? YTMusicRepository else { return [] }
        return try await repo.mixedForYou()
    }

    func mixedForYouKeyed() async throws -> [KeyedMix] {
        guard let repo = self as? YTMusicRepository else {
            return try await mixedForYou().map { KeyedMix(item: $0, englishTitle: $0.title) }
        }
        return try await repo.mixedForYouKeyed()
    }

    func browseSongs(browseId: String) async throws -> YTMusicRepository.SongPage {
        guard let repo = self as? YTMusicRepository else {
            return YTMusicRepository.SongPage(songs: [], continuation: nil)
        }
        return try await repo.browseSongs(browseId: browseId)
    }
}

extension YTMusicRepository: BrowseCatalog {}

enum BrowseCatalogDefaults {
    /// MainViewModel's `HOME_SUPPLEMENT_BROWSE_IDS`, read from the repository that fetches them.
    static var homeSupplementBrowseIds: [String] { YTMusicRepository.homeSupplementBrowseIds }
}

/// MainViewModel's `Throwable.friendly()`: a failure as the listener should read it.
enum BrowseErrorText {
    static func friendly(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            // "Unable to resolve host" on Android: no connection or no DNS.
            case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                 .dataNotAllowed, .internationalRoamingOff:
                return L10n.noInternetConnection
            default:
                break
            }
        }
        if let innerTube = error as? InnerTubeError, case .httpStatus(let status, _) = innerTube,
           status == 401 || status == 403 {
            return L10n.youtubeRequestRejected
        }
        let message = error.localizedDescription
        return message.isEmpty ? L10n.somethingWentWrong : message
    }
}

/// Strings Android draws as English literals (SearchScreen.kt's "Top result", the section titles,
/// `SearchFilter.label`) and so has no resource for. They live in this folder's own string catalog
/// (Browse.xcstrings) rather than as literals, so they can be translated like everything else.
enum BrowseStrings {
    static func tr(_ key: String) -> String {
        // Android shows these in English whatever the language, and so does this table (English only).
        LanguageBundle.text(key, table: "Browse")
    }

    static var topResult: String { tr("search_top_result") }
    static var sectionMore: String { tr("search_section_more") }
    static var filterLibrary: String { tr("search_filter_library") }

    static var topPicksForYou: String { tr("top_picks_for_you") }
    static var topPickMadeForYou: String { tr("top_pick_made_for_you") }
    static var topPickMoodForYou: String { tr("top_pick_mood_for_you") }
    static var topPickYourStation: String { tr("top_pick_your_station") }
    static var topPickDiscoveryStation: String { tr("top_pick_discovery_station") }
    static var findYourMood: String { tr("find_your_mood") }
    static var hideTopPicks: String { tr("hide_top_picks") }
    static var hideTopPicksSubtitle: String { tr("hide_top_picks_subtitle") }
    static var radio: String { tr("radio") }
    static var mixesYours: String { tr("mixes_yours") }
    static var mixesNone: String { tr("mixes_none") }

    static func topPickFeaturing(_ artist: String) -> String {
        String(format: tr("top_pick_featuring"), locale: LanguageBundle.locale, artist)
    }

    static func topPickAndSimilar(_ artist: String) -> String {
        String(format: tr("top_pick_and_similar"), locale: LanguageBundle.locale, artist)
    }

    static func topPickNamedStation(_ name: String) -> String {
        String(format: tr("top_pick_named_station"), locale: LanguageBundle.locale, name)
    }

    static func topPickNewFrom(_ artist: String) -> String {
        String(format: tr("top_pick_new_from"), locale: LanguageBundle.locale, artist)
    }

    static func replayYearOpen(_ year: String) -> String {
        String(format: tr("replay_year_open"), locale: LanguageBundle.locale, year)
    }

    static func moodTitle(_ mood: TopPickMood) -> String {
        tr("mood_\(mood.rawValue.lowercased())")
    }

    static func moodLine(_ mood: TopPickMood) -> String {
        tr("mood_\(mood.rawValue.lowercased())_line")
    }

    static func filterLabel(_ filter: SearchFilter) -> String {
        switch filter {
        case .all: return tr("search_filter_all")
        case .songs: return L10n.songs
        case .videos: return tr("search_filter_videos")
        case .albums: return L10n.albums
        case .artists: return L10n.artists
        case .playlists: return L10n.playlists
        }
    }
}

/// Page metrics from ui/components/Common.kt, in points.
enum BrowseMetrics {
    /// `PAGE_GUTTER`: every heading, row and shelf lines up on it. The app's own gutter rather than
    /// Android's 10 dp, so these pages line up with the shared rows (SongRow) and every other tab.
    static let gutter: CGFloat = AppTheme.gutter
    /// `SHELF_CARD_WIDTH`.
    static let shelfCardWidth: CGFloat = 150
    /// Space between cards in a shelf.
    static let cardSpacing: CGFloat = 14
    /// `HERO_CARD_RATIO` (width / height).
    static let heroCardRatio: CGFloat = 0.92
    /// Space under a shelf (`padding(bottom = 26.dp)`).
    static let shelfBottom: CGFloat = 26
    /// Where a divider under a search row starts (`ROW_DIVIDER_INSET`).
    static let rowDividerInset: CGFloat = gutter + 60

    /// `heroCardWidth`: 70% of the row, never past 320 pt, so the next card peeks in.
    static func heroCardWidth(_ available: CGFloat) -> CGFloat { min(available * 0.70, 320) }

    /// `trackColumnWidth`: 88% of the row, never past 400 pt.
    static func trackColumnWidth(_ available: CGFloat) -> CGFloat { min(available * 0.88, 400) }
}

/// The Material type roles the Android screens use, as Dynamic Type text styles so they scale with
/// the reader's text size (Theme.kt's sizes are the default-size equivalents).
@MainActor
enum BrowseFont {
    /// `headlineMedium`: section headings.
    static var headline: Font { AppTheme.Typeface.styled(.title2, .bold) }
    /// `titleLarge`: hero card and top-result titles.
    static var titleLarge: Font { AppTheme.Typeface.styled(.title3, .bold) }
    /// `titleMedium`: row and card titles.
    static var title: Font { AppTheme.Typeface.styled(.body, .semibold) }
    /// `titleSmall`: the "Show all" link and search section titles.
    static var titleSmall: Font { AppTheme.Typeface.styled(.subheadline, .semibold) }
    /// `bodyMedium`: subtitles.
    static let body = Font.subheadline
    /// `labelLarge`: filter pills and the "Top result" label.
    static var label: Font { AppTheme.Typeface.styled(.subheadline, .semibold) }
}

extension ShelfItem {
    /// MainActivity's `shelfSong`: the track a card stands for, credited to the artist alone
    /// ("Song • Chelsea Wolfe" → "Chelsea Wolfe"), or nil when the card is a collection.
    var shelfSong: Song? {
        guard let videoId, !videoId.isEmpty else { return nil }
        return Song(videoId: videoId, title: title, artist: InnerTubeParser.artistFromSubtitle(subtitle),
                    thumbnailUrl: thumbnailUrl, isVideo: isVideo)
    }

    /// The page a collection card opens, typed from its browse id (MainViewModel.browseTypeOf).
    var shelfBrowseItem: BrowseItem? {
        guard let browseId, !browseId.isEmpty else { return nil }
        return BrowseItem(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnailUrl,
                          type: BrowseType.of(browseId: browseId))
    }
}

/// A search history entry for what was tapped (MainActivity's `recordEntity` payloads).
extension SearchHistoryEntity {
    init(song: Song) {
        self.init(id: song.videoId, title: song.title, subtitle: song.artist, artworkUrl: song.thumbnailUrl,
                  entityType: .track, isVideo: song.isVideo)
    }

    init(item: BrowseItem) {
        let type: EntityType = switch item.type {
        case .album: .album
        case .artist: .artist
        // MainActivity files anything else as a track, which a later tap then tries to play by its
        // browse id; a page is what it is, so it's filed as one.
        case .playlist, .other: .playlist
        }
        self.init(id: item.browseId, title: item.title, subtitle: item.subtitle, artworkUrl: item.thumbnailUrl, entityType: type)
    }
}

/// Artwork cropped to exactly `width` × `height`.
///
/// The shared ArtworkImage fills with `scaledToFill` and so takes the size of a non-square
/// picture (a video's 16:9 thumbnail) rather than its frame, spilling past the row's gutter. Here
/// the frame is set first and the picture cropped to it.
struct CroppedArtwork: View {
    let raw: String?
    let pixels: Int
    let width: CGFloat
    var height: CGFloat?
    var cornerRadius: CGFloat = AppTheme.artCorner
    var placeholderSymbol: String = AppSymbol.musicNote

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .frame(width: width, height: height ?? width)
            .overlay { ArtworkImage(raw, pixels: pixels, cornerRadius: 0, placeholderSymbol: placeholderSymbol) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
