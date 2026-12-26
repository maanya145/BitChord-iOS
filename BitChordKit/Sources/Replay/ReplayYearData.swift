// Year-in-review story data model, slide eligibility, listening personality classification, and clip planner.

import BitChordCore
import Foundation

/// One calendar month's top track within a year summary.
public struct ReplayMonthTop: Hashable, Sendable, Identifiable {
    public var month: ReplayMonth
    public var song: ReplayRankedSong
    public var id: String { month.key }

    public init(month: ReplayMonth, song: ReplayRankedSong) {
        self.month = month
        self.song = song
    }
}

/// Complete calendar-year aggregation driving the Replay year story.
public struct ReplayYearData: Hashable, Sendable {
    public var year: Int
    public var summary: ReplaySummary
    /// Milliseconds listened per calendar date (`"YYYY-MM-DD"`).
    public var dayMs: [String: Int64]
    public var monthTops: [ReplayMonthTop]
    public var busiestDaySong: Song?

    public init(
        year: Int,
        summary: ReplaySummary,
        dayMs: [String: Int64] = [:],
        monthTops: [ReplayMonthTop] = [],
        busiestDaySong: Song? = nil
    ) {
        self.year = year
        self.summary = summary
        self.dayMs = dayMs
        self.monthTops = monthTops
        self.busiestDaySong = busiestDaySong
    }
}

/// Ordered cards of the Replay year story (`YearSlide`).
public enum ReplayYearSlide: Int, CaseIterable, Hashable, Sendable, Identifiable {
    case opener = 0
    case minutes = 1
    case busiestDay = 2
    case clock = 3
    case genres = 4
    case artistReveal = 5
    case topArtists = 6
    case songReveal = 7
    case topSongs = 8
    case albums = 9
    case months = 10
    case discovery = 11
    case summary = 12

    public var id: Int { rawValue }

    /// Moment inside the card when its hero reveal lands, in milliseconds.
    public var revealAtMs: Int64 {
        switch self {
        case .artistReveal: return 3_400
        case .songReveal: return 3_000
        case .opener: return 1_200
        default: return 1_600
        }
    }

    /// Irregular hue step around the colour wheel per card.
    public var hueDegrees: Double {
        Self.hues[rawValue]
    }

    private static let hues: [Double] = [0, 40, 75, 120, 160, 205, 235, 270, 300, 330, 20, 100, 180]
}

/// Time-of-day listening archetype derived from 24-hour distribution.
public enum ReplayListeningPersonality: Hashable, Sendable {
    case nightOwl
    case earlyBird
    case goldenHour
    case daytime
    case allDay
}

/// Resolved story run and clip assignments built once when opening the Replay year story.
public struct ReplayYearModel: Sendable {
    public let data: ReplayYearData
    public let personality: ReplayListeningPersonality?
    public let slides: [ReplayYearSlide]
    public let clips: [ReplayYearSlide: Song]

    private static let topReserved = 5

    public var year: Int { data.year }
    public var summary: ReplaySummary { data.summary }

    public init(data: ReplayYearData, facts: (any ReplayArtistFactsReading)? = nil) {
        self.data = data
        let resolvedPersonality = Self.personalityOf(hours: data.summary.hourOfDay)
        self.personality = resolvedPersonality
        let eligible = ReplayYearSlide.allCases.filter { Self.isEligible($0, data: data, personality: resolvedPersonality) }
        self.slides = eligible
        self.clips = Self.planClips(for: eligible, data: data, facts: facts)
    }

    /// Month-gated visibility of the REPLAY'XX pill on Home: December only (1st-31st) on Android.
    public static func yearShown(on date: Date = Date(), calendar: Calendar = .current) -> Int? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let month = gregorian.component(.month, from: date)
        guard month == 12 else { return nil }
        return gregorian.component(.year, from: date)
    }

    private static func isEligible(
        _ slide: ReplayYearSlide,
        data: ReplayYearData,
        personality: ReplayListeningPersonality?
    ) -> Bool {
        let summary = data.summary
        switch slide {
        case .busiestDay: return summary.busiestDay != nil && summary.busiestDayMs > 0
        case .clock: return personality != nil
        case .genres: return !summary.genres.isEmpty
        case .artistReveal: return !summary.artists.isEmpty
        case .songReveal: return !summary.songs.isEmpty
        case .topArtists: return summary.artists.count >= 3
        case .topSongs: return summary.songs.count >= 3
        case .albums: return summary.albums.count >= 3
        case .months: return data.monthTops.count >= 2
        default: return true
        }
    }

    /// Top song credited primarily to `artist` (excluding `avoid`), matching `ReplayYear.topSongBy`.
    public static func topSongBy(
        songs: [ReplayRankedSong],
        artist: String,
        avoid: Set<String>
    ) -> Song? {
        let want = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for ranked in songs {
            guard !avoid.contains(ranked.song.videoId) else { continue }
            let lead = (replayLeadArtist(of: ranked.song.artist) ?? ranked.song.artist)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if lead == want { return ranked.song }
        }
        return nil
    }

    /// Classifies hourly listening totals (`24` entries) into one time-of-day archetype.
    public static func personalityOf(hours: [Int64]) -> ReplayListeningPersonality? {
        let total = Double(hours.reduce(0, +))
        guard total > 0 else { return nil }
        func share(_ range: ClosedRange<Int>) -> Double {
            let sum = range.reduce(Int64(0)) { acc, h in
                acc + (h < hours.count ? hours[h] : 0)
            }
            return Double(sum) / total
        }
        let night = share(22...23) + share(0...3)
        let morning = share(5...9)
        let evening = share(17...21)
        let daytime = share(10...16)
        if night >= 0.30 { return .nightOwl }
        if morning >= 0.30 { return .earlyBird }
        if evening >= 0.40 { return .goldenHour }
        if daytime >= 0.50 { return .daytime }
        return .allDay
    }

    private static func planClips(
        for slides: [ReplayYearSlide],
        data: ReplayYearData,
        facts: (any ReplayArtistFactsReading)?
    ) -> [ReplayYearSlide: Song] {
        let songs = data.summary.songs
        let first = songs.first?.song
        let topIds = Set(songs.prefix(topReserved).map(\.song.videoId))
        var used = Set<String>()
        if let first { used.insert(first.videoId) }

        func claim(_ song: Song?) -> Song? {
            guard let song else { return nil }
            used.insert(song.videoId)
            return song
        }

        func by(_ artist: String?) -> Song? {
            guard let artist else { return nil }
            return topSongBy(songs: songs, artist: artist, avoid: used)
                ?? topSongBy(songs: songs, artist: artist, avoid: [])
        }

        let artistReveal = claim(by(data.summary.artists.first?.title))
        let topArtists = claim(by(data.summary.artists.dropFirst().first?.title))
        let topSongs = claim(songs.dropFirst().prefix(topReserved - 1).first { !used.contains($0.song.videoId) }?.song)

        let rest = Array(songs.dropFirst(topReserved).map(\.song))
            + Array(songs.dropFirst().prefix(topReserved - 1).reversed().map(\.song))

        func free(_ song: Song?) -> Song? {
            guard let song, !used.contains(song.videoId), !topIds.contains(song.videoId) else { return nil }
            return song
        }

        func nextFree() -> Song? {
            claim(rest.first { !used.contains($0.videoId) })
        }

        func prefer(_ song: Song?) -> Song? {
            claim(free(song)) ?? nextFree()
        }

        let topGenre = data.summary.genres.first?.title
        let genreArtist = topGenre.flatMap { genre in
            data.summary.artists.first { artist in
                (facts?.replayGenres(for: artist.title) ?? []).contains(genre)
            }?.title
        }
        let topAlbum = data.summary.albums.first?.title
        func byOutsideTop(_ artist: String?) -> Song? {
            guard let artist else { return nil }
            return topSongBy(songs: songs, artist: artist, avoid: used.union(topIds))
        }

        var planned: [ReplayYearSlide: Song] = [:]
        if let first {
            planned[.songReveal] = first
            planned[.summary] = first
        }
        if let artistReveal { planned[.artistReveal] = artistReveal }
        if let topArtists { planned[.topArtists] = topArtists }
        if let topSongs { planned[.topSongs] = topSongs }

        if slides.contains(.busiestDay), let picked = prefer(data.busiestDaySong) {
            planned[.busiestDay] = picked
        }
        if slides.contains(.genres), let picked = prefer(byOutsideTop(genreArtist)) {
            planned[.genres] = picked
        }
        if slides.contains(.albums) {
            let albumSong = songs.first { $0.song.albumName == topAlbum && free($0.song) != nil }?.song
            if let picked = prefer(albumSong) { planned[.albums] = picked }
        }
        if slides.contains(.months) {
            let monthSong = data.monthTops.reversed().first { free($0.song.song) != nil }?.song.song
            if let picked = prefer(monthSong) { planned[.months] = picked }
        }
        for slide in slides where planned[slide] == nil {
            if let fallback = nextFree() { planned[slide] = fallback }
        }
        return planned
    }
}
