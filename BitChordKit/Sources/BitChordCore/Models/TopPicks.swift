// Models for Home's "Top Picks for You" portrait cards, Find Your Mood tiles, and watch queues.

import Foundation

/// A YouTube Music watch queue target sent to the `next` endpoint when a station card is tapped.
public struct WatchTarget: Codable, Hashable, Sendable {
    public var playlistId: String
    public var videoId: String?
    public var params: String?

    public init(playlistId: String, videoId: String? = nil, params: String? = nil) {
        self.playlistId = playlistId
        self.videoId = videoId
        self.params = params
    }
}

/// The card variants in Home's "Top Picks for You" portrait shelf.
public enum TopPickKind: String, Codable, Hashable, Sendable, CaseIterable {
    case latestRelease = "LATEST_RELEASE"
    case personalStation = "PERSONAL_STATION"
    case mood = "MOOD"
    case artistAndSimilar = "ARTIST_AND_SIMILAR"
    case featuredArtist = "FEATURED_ARTIST"
    case newReleaseMix = "NEW_RELEASE_MIX"
    case discoveryStation = "DISCOVERY_STATION"
}

/// The 28 Apple Music–style moods and activities backed by YouTube Music mood categories.
public enum TopPickMood: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    // Core "Find Your Mood" moods
    case energy = "ENERGY"
    case relax = "RELAX"
    case feelingBlue = "FEELING_BLUE"
    case feelGood = "FEEL_GOOD"
    case focus = "FOCUS"
    case heartbreak = "HEARTBREAK"
    case love = "LOVE"

    // Moods & activities grid
    case afterHours = "AFTER_HOURS"
    case aloneTime = "ALONE_TIME"
    case chill = "CHILL"
    case commuting = "COMMUTING"
    case eatingCooking = "EATING_COOKING"
    case evening = "EVENING"
    case fitness = "FITNESS"
    case gaming = "GAMING"
    case home = "HOME"
    case morning = "MORNING"
    case motivation = "MOTIVATION"
    case outdoors = "OUTDOORS"
    case party = "PARTY"
    case sleep = "SLEEP"
    case social = "SOCIAL"
    case sports = "SPORTS"
    case summertime = "SUMMERTIME"
    case holiday = "HOLIDAY"
    case weekend = "WEEKEND"
    case wellbeing = "WELLBEING"
    case work = "WORK"

    public static let categoryBrowseId = "FEmusic_moods_and_genres_category"

    private static let chillCategory = "ggMPOg1uX1JOQWZFeDByc2Jm"
    private static let commuteCategory = "ggMPOg1uX044Z2o5WERLckpU"
    private static let energizeCategory = "ggMPOg1uX2lRZUZiMnNrQnJW"
    private static let feelGoodCategory = "ggMPOg1uXzZQbDB5eThLRTQ3"
    private static let focusCategory = "ggMPOg1uX0NvNGNhWThMYWRh"
    private static let gamingCategory = "ggMPOg1uX3NmUVV4Vzl3WGQ0"
    private static let partyCategory = "ggMPOg1uX0pmQ0s2V0JRclZs"
    private static let romanceCategory = "ggMPOg1uX0FzQ2FhZWtUY211"
    private static let sadCategory = "ggMPOg1uX0JLQ0gySWZKZVY1"
    private static let sleepCategory = "ggMPOg1uX1MxaFQ3Z0JMZkN4"
    private static let workoutCategory = "ggMPOg1uX09LWkhnTjRGRUJh"

    public var id: String { rawValue }

    /// The first seven moods shown in the "Find Your Mood" row on Home.
    public var isCoreMood: Bool {
        switch self {
        case .energy, .relax, .feelingBlue, .feelGood, .focus, .heartbreak, .love:
            return true
        default:
            return false
        }
    }

    public static var coreMoods: [TopPickMood] {
        allCases.filter(\.isCoreMood)
    }

    /// YouTube Music `FEmusic_moods_and_genres_category` `params` identifier.
    public var params: String {
        switch self {
        case .energy, .motivation, .sports: return Self.energizeCategory
        case .relax, .afterHours, .aloneTime, .chill, .eatingCooking, .evening, .home, .wellbeing:
            return Self.chillCategory
        case .feelingBlue, .heartbreak: return Self.sadCategory
        case .feelGood, .morning, .summertime, .holiday: return Self.feelGoodCategory
        case .focus, .work: return Self.focusCategory
        case .love: return Self.romanceCategory
        case .commuting: return Self.commuteCategory
        case .fitness, .outdoors: return Self.workoutCategory
        case .gaming: return Self.gamingCategory
        case .party, .social, .weekend: return Self.partyCategory
        case .sleep: return Self.sleepCategory
        }
    }

    /// Shelf title substrings used to pick the best playlist shelf inside shared YouTube categories.
    public var shelfWords: [String] {
        switch self {
        case .relax: return ["unwind", "peaceful", "relaxing", "laidback"]
        case .feelingBlue: return ["sad", "melanchol", "lonely"]
        case .heartbreak: return ["heartbreak", "breakup", "break-up", "broken", "heartache"]
        case .afterHours: return ["deep grooves", "electronic", "jazz", "r&b"]
        case .aloneTime: return ["mellow", "acoustic", "laidback"]
        case .chill: return ["chill", "chilled"]
        case .eatingCooking: return ["coffee", "soul", "jazz", "r&b"]
        case .evening: return ["unwind", "acoustic", "laidback", "jazz"]
        case .fitness: return ["gym", "cardio", "essentials"]
        case .home: return ["coffee shop", "chill pop", "laidback"]
        case .morning: return ["happy", "confident", "pop"]
        case .motivation: return ["motivation", "power", "beast"]
        case .outdoors: return ["outdoor", "running"]
        case .social: return ["party today", "chill party", "throwback"]
        case .sports: return ["beast", "power", "hip-hop"]
        case .summertime: return ["dance", "kicking back", "feel-good pop"]
        case .holiday: return ["throwback", "happy"]
        case .weekend: return ["party today", "dance"]
        case .wellbeing: return ["mindfulness", "meditation", "yoga"]
        case .work: return ["flow", "instrumental", "reading"]
        default: return []
        }
    }
}

/// One card of Home's "Top Picks for You" row.
public struct TopPick: Codable, Hashable, Sendable, Identifiable {
    public var kind: TopPickKind
    public var title: String
    public var subtitle: String
    public var artistName: String?
    public var artistBrowseId: String?
    public var images: [String]
    public var browseId: String?
    public var watch: WatchTarget?
    public var mood: TopPickMood?
    public var exclude: [String]
    public var hints: [String]

    public init(
        kind: TopPickKind,
        title: String = "",
        subtitle: String = "",
        artistName: String? = nil,
        artistBrowseId: String? = nil,
        images: [String] = [],
        browseId: String? = nil,
        watch: WatchTarget? = nil,
        mood: TopPickMood? = nil,
        exclude: [String] = [],
        hints: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artistName = artistName
        self.artistBrowseId = artistBrowseId
        self.images = images
        self.browseId = browseId
        self.watch = watch
        self.mood = mood
        self.exclude = exclude
        self.hints = hints
    }

    public var id: String {
        "\(kind.rawValue)|\(title)|\(artistBrowseId ?? browseId ?? mood?.rawValue ?? "")"
    }
}
