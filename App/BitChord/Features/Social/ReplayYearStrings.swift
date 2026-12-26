// Localized copy and plural helpers for the Replay year stories.

import BitChordCore
import Foundation
import Replay

enum ReplayYearStrings {
    private static let english: Bundle = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main

    private static func tr(_ key: String) -> String {
        let fallback = english.localizedString(forKey: key, value: key, table: "ReplayYear")
        return LanguageBundle.current.localizedString(forKey: key, value: fallback, table: "ReplayYear")
    }

    static var building: String { tr("replay_year_building") }
    static var openerStart: String { tr("replay_year_opener_start") }
    static var openerEnd: String { tr("replay_year_opener_end") }
    static var openerDetail: String { tr("replay_year_opener_detail") }

    static var minutesStart: String { tr("replay_year_minutes_start") }
    static func minutesWord(count: Int) -> String {
        tr(count == 1 ? "replay_year_minutes_word_one" : "replay_year_minutes_word_other")
    }
    static var minutesDaysStart: String { tr("replay_year_minutes_days_start") }
    static var minutesDaysEnd: String { tr("replay_year_minutes_days_end") }
    static func minutesDaysValue(_ value: String) -> String {
        String(format: tr("replay_year_minutes_days_value"), locale: LanguageBundle.locale, value)
    }
    static func minutesHoursValue(_ value: String) -> String {
        String(format: tr("replay_year_minutes_hours_value"), locale: LanguageBundle.locale, value)
    }

    static var busiestStart: String { tr("replay_year_busiest_start") }
    static func busiestMinutes(_ formatted: String) -> String {
        String(format: tr("replay_year_busiest_minutes"), locale: LanguageBundle.locale, formatted)
    }
    static func busiestSong(_ title: String) -> String {
        String(format: tr("replay_year_busiest_song"), locale: LanguageBundle.locale, title)
    }

    static var clockStart: String { tr("replay_year_clock_start") }

    static func personality(_ p: ReplayListeningPersonality) -> (title: String, detail: String) {
        switch p {
        case .nightOwl: return (tr("replay_year_night_owl"), tr("replay_year_night_owl_detail"))
        case .earlyBird: return (tr("replay_year_early_bird"), tr("replay_year_early_bird_detail"))
        case .goldenHour: return (tr("replay_year_golden_hour"), tr("replay_year_golden_hour_detail"))
        case .daytime: return (tr("replay_year_daytime"), tr("replay_year_daytime_detail"))
        case .allDay: return (tr("replay_year_all_day"), tr("replay_year_all_day_detail"))
        }
    }

    static var genresStart: String { tr("replay_year_genres_start") }
    static var artistStart: String { tr("replay_year_artist_start") }
    static func minutesTogether(_ formatted: String) -> String {
        String(format: tr("replay_year_minutes_together"), locale: LanguageBundle.locale, formatted)
    }
    static var topArtists: String { tr("replay_year_top_artists") }
    static var songStart: String { tr("replay_year_song_start") }
    static func playedTimes(count: Int, formatted: String) -> String {
        String(
            format: tr(count == 1 ? "replay_year_played_times_one" : "replay_year_played_times_other"),
            locale: LanguageBundle.locale,
            formatted
        )
    }
    static var topSongs: String { tr("replay_year_top_songs") }
    static var albums: String { tr("replay_year_albums") }
    static var months: String { tr("replay_year_months") }
    static var discoveryStart: String { tr("replay_year_discovery_start") }

    static func songsWord(count: Int) -> String {
        tr(count == 1 ? "replay_year_songs_word_one" : "replay_year_songs_word_other")
    }

    static func artistsWord(count: Int) -> String {
        tr(count == 1 ? "replay_year_artists_word_one" : "replay_year_artists_word_other")
    }

    static func albumsWord(count: Int) -> String {
        tr(count == 1 ? "replay_year_albums_word_one" : "replay_year_albums_word_other")
    }

    static func summaryTitle(_ year: String) -> String {
        String(format: tr("replay_year_summary_title"), locale: LanguageBundle.locale, year)
    }
    static var summaryArtists: String { tr("replay_year_summary_artists") }
    static var summarySongs: String { tr("replay_year_summary_songs") }
    static var summaryMinutes: String { tr("replay_year_summary_minutes") }
    static var mute: String { tr("replay_year_mute") }
    static var unmute: String { tr("replay_year_unmute") }
}
