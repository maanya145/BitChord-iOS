import Foundation

// Ports the LyricsSource enum from data/lyrics/LyricsSource.kt. It lives in Core because
// AppSettings persists the enabled set and the order by these names, and needs the full list to
// tell a source the user switched off from one added by an upgrade. The Lyrics module maps each
// case to its provider implementation.

/// One lyrics database the user can switch on, off and reorder.
///
/// Declaration order is the default priority, and ``offered`` is that order less the hidden ones.
/// Stored by name (raw value), so this list can be rearranged without disturbing an order somebody
/// already chose. The Apple hosts lead because their catalogue carries the voices; BiniLyrics
/// goes before the other two because it answers to a recording rather than a name and is where the
/// ISRC the others use comes from. lrc.red is ahead of all of them: BiniLyrics' documents are its
/// files, so asking it directly is the same timing without the middleman, and no mirror going down
/// takes it with it.
public enum LyricsSource: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case lrcRed = "LRC_RED"
    case biniLyrics = "BINI_LYRICS"
    case betterLyrics = "BETTER_LYRICS"
    case betterLyricsPortato = "BETTER_LYRICS_PORTATO"
    case spicyLyrics = "SPICY_LYRICS"
    case lyricsPlus = "LYRICS_PLUS"
    case simpMusic = "SIMP_MUSIC"
    case unison = "UNISON"
    case youtubeTranscript = "YOUTUBE_TRANSCRIPT"
    case youtubeMusic = "YOUTUBE_MUSIC"
    case megalobiz = "MEGALOBIZ"
    case kuGou = "KUGOU"
    case lrcLib = "LRCLIB"
    case genius = "GENIUS"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .lrcRed: return "lrc.red"
        case .biniLyrics: return "BiniLyrics"
        case .betterLyrics: return "BetterLyrics"
        case .betterLyricsPortato: return "BetterLyrics Portato"
        case .spicyLyrics: return "SpicyLyrics"
        case .lyricsPlus: return "LyricsPlus"
        case .simpMusic: return "SimpMusic"
        case .unison: return "Unison"
        case .youtubeTranscript: return "YouTube captions"
        case .youtubeMusic: return "YouTube Music"
        case .megalobiz: return "Megalobiz"
        case .kuGou: return "KuGou"
        case .lrcLib: return "LRCLIB"
        case .genius: return "Genius"
        }
    }

    public var detail: String {
        switch self {
        case .lrcRed: return "Apple timings by recording, syllable by syllable"
        case .biniLyrics: return "The same Apple timings, matched on the recording itself"
        case .betterLyrics: return "Apple Music timings, word by word"
        case .betterLyricsPortato: return "QQ Music karaoke timings through BetterLyrics"
        case .spicyLyrics: return "Syllable and line timings via BetterLyrics"
        case .lyricsPlus: return "Syllable by syllable, on community mirrors"
        case .simpMusic: return "Matched on the video, so never the wrong edit"
        case .unison: return "Contributed by listeners, so it has what nobody licensed"
        case .youtubeTranscript: return "Timed captions matched to the exact playing video"
        case .youtubeMusic: return "Plain lyrics from the playing video's Lyrics tab"
        case .megalobiz: return "Community-made, whole-line LRC"
        case .kuGou: return "Whole lines, strong outside the English catalogue"
        case .lrcLib: return "Word and line timings, and always up"
        case .genius: return "Plain text fallback, massive web catalogue"
        }
    }

    /// Whether it can return per-word timings, or only whole lines.
    public var wordSynced: Bool {
        switch self {
        case .lrcRed, .biniLyrics, .betterLyrics, .betterLyricsPortato, .lyricsPlus, .simpMusic, .unison:
            return true
        case .spicyLyrics, .lrcLib:
            return true
        case .youtubeTranscript, .youtubeMusic, .megalobiz, .kuGou, .genius:
            return false
        }
    }

    /// Kept in code but off the list: not shown in the sources settings or the provider picker,
    /// and never asked, even by someone whose saved choices still name it. For a host that has
    /// stopped answering, so one that comes back is a flag away rather than a provider to write
    /// again. On 2026-12-06 SimpMusic's API answered 403 and Megalobiz's search 410.
    public var hidden: Bool {
        switch self {
        case .simpMusic, .megalobiz: return true
        default: return false
        }
    }

    /// Every source a listener can see and choose, in default priority.
    public static let offered = allCases.filter { !$0.hidden }

    /// A saved order brought up to date with this build: hidden and repeated sources dropped, and
    /// any source added since it was saved slotted in right after the one it is declared behind, or
    /// at the very top if nothing is declared ahead of it. So a new source lands where a fresh
    /// install puts it relative to its neighbours, rather than under every line-only fallback
    /// where it would never get to answer.
    public static func ordered(_ saved: [LyricsSource]) -> [LyricsSource] {
        var result: [LyricsSource] = []
        for source in saved where !source.hidden && !result.contains(source) { result.append(source) }
        for (index, source) in offered.enumerated() where !result.contains(source) {
            let before = offered[..<index].last { result.contains($0) }
            let at = before.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(source, at: at)
        }
        return result
    }

    /// The sources that existed before `lyrics_sources_seen` was written. Fixed forever: it
    /// describes what an old build could have saved, so it does not grow when this enum does.
    public static let legacySources: Set<LyricsSource> = [
        .lyricsPlus, .betterLyrics, .simpMusic, .kuGou, .lrcLib, .genius,
    ]
}
