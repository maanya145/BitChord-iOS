import BitChordCore
import Foundation

// Ports SettingsSearch / SettingsGroupScope / SearchableSettingsGroup from ui/screens/SettingsSheet.kt.
//
// Android decided which rows answered the query while composing them; here the same decision is a
// value (`SettingsCatalog.groups`) the screen renders, so the filtering is testable without a view.

/// What is typed into the search field, and whether a group, a row, or anything at all answered.
///
/// A blank query matches everything, so the screen with the field untouched is the screen as it
/// was before there was a field.
struct SettingsSearch {
    /// Trimmed, because a trailing space is a typo rather than a search for something ending in one
    /// — and on a phone keyboard it is one keystroke away from every word typed.
    let needle: String

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBlank: Bool { needle.isEmpty }

    /// Whether any of `keywords` contains the query, ignoring case (and, as iOS search does,
    /// diacritics). The group header counts for every row beneath it: searching "playback" turns up
    /// the playback group entire, not nothing at all.
    func matches(_ keywords: [String?]) -> Bool {
        guard !needle.isEmpty else { return true }
        return keywords.contains { keyword in
            guard let keyword else { return false }
            return keyword.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Every row on the Settings screen, in Android's order.
///
/// Rows Android draws that iOS can't honour are left out, per PORTING.md §3: Output precision and
/// Prefer USB DAC (Android output rules), Stop music on close (iOS has
/// no task-removed callback for a playing audio app), the whole Performance group (ProMotion is the
/// system's) and the whole Local music group (MediaStore scanning; Files imports live on the
/// Downloads screen).
enum SettingsRowID: String, CaseIterable, Hashable {
    // No header: the account and the party.
    case account, listenTogether
    // Audio quality
    case source, networkProxy, onWifi, onMobileData, dolbyAtmos, youtubeAudioCodec, directSourceStream
    // Downloads
    case downloadQuality, downloadWifiOnly, exportCompatibleDownloads, downloadCanvas,
         keepLikedDownloaded, autoSyncPlaylists, syncedPlaylists, syncNow
    // Playback
    case pureAudio, preferMusicOnly, loudnessNormalization, loudnessOffOnSpeaker, crossfade, automix,
         automixSameAlbum, automixArtTransition, automixMiniArtTransition, karaoke, automixPerformance,
         skipSilence, hapticFeedback, sleepTimerFadeOut, bluetoothAutoPlay, spatialAudio, equalizer
    // Appearance
    case theme, portraitCoverArt, reduceAnimation, reduceDynamicBlur, fullScreenCoverArt, showTotalDuration,
         playerTheme, showListenTogetherButton, fullScreenDetailCover,
         lyricsCanvasBlur, disableArtistVideo, artistSignatures, signatureAPIURL, hideLyricsPreview,
         animatedCoverArt, animatedCoverCellular, spotifyCanvas, syncedLyrics, lyricsBlur,
         lyricsSources, translationLanguage
    // Content Preferences
    case customizeHome, homeSpeedDial, hideHomeChips, hideRecents, hideHomeVideos, hideTopPicks, hideHomeMoods, squareVideoThumbnails
    // Storage
    case cachedSongs, showCacheFolder, localMusicFolder, filterNonMusicAudio, appleMusicLibrary, songCacheLimit, clearSongCache, clearImageCache
    // Your data
    case googleDriveBackup, replay, workOutGenres, exportData, importData
    // Miscellaneous
    case playNextOnSwipe, dontRepeatSongs, hideVolumeBar, hidePlayerHandle, keepScreenOn,
         hideStatusBarInPlayer, showQueueHistory, hideSongStatus
    // Language
    case appLanguage
    // Widgets
    case widgets
    // Advanced
    case smartVersionAlignment, showBestPart, showNerdStats, appIcon, sendCrashReports, keepDiagnosticLog, shareDiagnosticLog
}

/// The grouped Settings pages opened from the main Settings Hub (Android `SettingsCategory`).
enum SettingsCategory: String, CaseIterable, Hashable, Identifiable {
    case downloads
    case playback
    case appearance
    case contentPreferences
    case storage
    case yourData
    case miscellaneous
    case language
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downloads: L10n.downloads
        case .playback: L10n.playback
        case .appearance: L10n.appearance
        case .contentPreferences: L10n.contentPreferences
        case .storage: L10n.storage
        case .yourData: L10n.yourData
        case .miscellaneous: L10n.miscellaneous
        case .language: L10n.language
        case .advanced: L10n.advancedOptions
        }
    }

    var symbol: String {
        switch self {
        case .downloads: "arrow.down.circle"
        case .playback: "play.circle"
        case .appearance: "circle.lefthalf.filled"
        case .contentPreferences: "slider.horizontal.3"
        case .storage: "internaldrive"
        case .yourData: "chart.bar.fill"
        case .miscellaneous: "ellipsis.circle"
        case .language: "globe"
        case .advanced: "wrench.and.screwdriver"
        }
    }
}

/// One searchable setting: what somebody might type looking for it, and whether it is drawn as
/// part of the row above it (Android's `divided = false`) rather than as a setting of its own.
struct SettingsRowSpec: Hashable, Identifiable {
    let id: SettingsRowID
    let keywords: [String]
    var isSubRow = false
}

/// One group of rows under an optional header.
struct SettingsGroupSpec: Hashable, Identifiable {
    let id: String
    var header: String?
    var rows: [SettingsRowSpec]
}

/// Settings and window capabilities shared by category pages and search results.
struct SettingsVisibility: Hashable {
    /// Automix picks its own overlap, so the crossfade slider goes while it is on.
    var automix = false
    /// The player uses a centered sleeve in wide iPad windows regardless of the saved preference.
    var fullScreenCoverArt = true
    var fullBleedArtwork = true
    /// The cellular and Spotify rows only mean something while animated covers are on.
    var animatedCanvas = true
    var artistSignatures = false
    /// The lyrics blur, sources and translation rows only mean something while synced lyrics are on.
    var syncedLyrics = true
    /// The app icon row only where the system can change the icon: not on Mac Catalyst, which
    /// keeps one Dock icon.
    var alternateIcons = true
    /// Sharing the log file only means something while it is being kept.
    var diagnosticLog = true
    /// Only in a build that has somewhere to send them.
    var crashReports = false
    /// Shows manual offline sync when liked-song or playlist auto-sync is enabled.
    var offlineSyncEnabled = false
}

/// The Settings screen's rows, grouped and filtered.
enum SettingsCatalog {
    /// Groups rendered on the main Settings Hub when no search query is entered (Account + Audio quality).
    static func hubGroups(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).filter { $0.id == "account" || $0.id == "audioQuality" }
    }

    /// Widgets card at the foot of the main
    /// Settings Hub above the colophon.
    static func appInfoGroup(visibility: SettingsVisibility) -> SettingsGroupSpec {
        let rows = allGroups(visibility: visibility)
            .filter { $0.id == "widgets" }
            .flatMap(\.rows)
        return SettingsGroupSpec(id: "appInfo", header: nil, rows: rows)
    }

    /// Groups for a single category sub-page, hiding the redundant section header because the
    /// navigation title already names the category (matching Android `search.inPage`).
    static func groups(for category: SettingsCategory, visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility)
            .filter { $0.id == category.rawValue }
            .map { group in
                var copy = group
                copy.header = nil
                return copy
            }
    }

    /// Every group that has a row answering `search`, with only those rows, in Android's order. An
    /// empty result is the "no settings match" state.
    static func groups(visibility: SettingsVisibility, search: SettingsSearch) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).compactMap { group in
            var filtered = group
            filtered.rows = group.rows.filter { search.matches([group.header] + $0.keywords) }
            return filtered.rows.isEmpty ? nil : filtered
        }
    }

    /// Every group and row that exists for these switches, before any search.
    static func allGroups(visibility v: SettingsVisibility) -> [SettingsGroupSpec] {
        func row(_ id: SettingsRowID, _ title: String, _ extra: String..., sub: Bool = false) -> SettingsRowSpec {
            SettingsRowSpec(id: id, keywords: [title] + extra, isSubRow: sub)
        }
        var playback = [
            row(.pureAudio, L10n.pureAudioMode, "output", "usb", "dac", "bit-perfect", "sample rate", "bypass", "DSP"),
            row(.preferMusicOnly, L10n.preferMusicOnly, "video", "audio", "music video"),
            row(.loudnessNormalization, L10n.loudnessNormalization, L10n.loudnessOffOnSpeaker,
                "loudness", "volume", "normalize", "replaygain", "lufs", "speaker"),
            row(.loudnessOffOnSpeaker, L10n.loudnessOffOnSpeaker, L10n.loudnessNormalization,
                "loudness", "speaker", "normalize", sub: true),
        ]
        if !v.automix {
            playback.append(row(.crossfade, L10n.crossfade, "fade", "gapless"))
        }
        if v.automix {
            // Android draws the switch and its sub-rows as one, found by any of their words.
            playback += [
                row(.automix, L10n.automix, L10n.automixSameAlbum, L10n.automixArtTransition, L10n.automixMiniArtTransition,
                    "crossfade", "smart fade", "mix", "beta", "album", "gapless", "cover"),
                row(.automixSameAlbum, L10n.automixSameAlbum, L10n.automix,
                    "crossfade", "smart fade", "mix", "beta", "album", "gapless", sub: true),
                row(.automixArtTransition, L10n.automixArtTransition, L10n.automix, "cover", "mix", "beta", sub: true),
                row(.automixMiniArtTransition, L10n.automixMiniArtTransition, L10n.automix, "cover", "mix", "beta", sub: true),
            ]
        } else {
            playback.append(row(.automix, L10n.automix, "crossfade", "smart fade", "mix", "beta"))
        }
        playback += [
            row(.karaoke, L10n.tr("karaoke_setting"), "karaoke", "sing", "stems", "vocals", "lyrics", "beta"),
            row(.automixPerformance, L10n.automixPerformance, "cpu", "battery"),
            row(.skipSilence, L10n.skipSilence, "silence"),
            row(.hapticFeedback, L10n.hapticFeedback, L10n.hapticFeedbackSubtitle,
                "haptics", "vibration", "vibrate", "touch", "feedback", "buzz"),
            row(.sleepTimerFadeOut, L10n.sleepTimerFadeOut, L10n.sleepTimer, "sleep timer", "fade out", "fade-out"),
            row(.bluetoothAutoPlay, L10n.bluetoothAutoPlay, L10n.bluetoothAutoPlaySubtitle,
                "bluetooth", "autoplay", "auto play", "resume", "airpods", "headphones", "speaker"),
            row(.spatialAudio, L10n.spatialAudio, "surround", "3d"),
            row(.equalizer, L10n.equalizer, "eq", "bass", "treble"),
        ]

        var appearance = [
            row(.theme, L10n.theme, "dark mode", "light mode"),
            row(.playerTheme, L10n.playerTheme, L10n.legacyMeshGradient, L10n.playerThemeSimple, L10n.playerThemeDefault, L10n.playerThemeLegacy,
                "player", "background", "mesh", "gradient", "legacy", "simple", "blur"),
            row(.reduceAnimation, L10n.reduceAnimation, "motion"),
            row(.reduceDynamicBlur, L10n.reduceDynamicBlur, "blur", "performance"),
            row(.showListenTogetherButton, L10n.showListenTogetherButton, L10n.listenTogether, "player", "party", "jam"),
        ]
        if v.fullScreenCoverArt {
            appearance.append(row(.fullScreenCoverArt, L10n.fullScreenCoverArt, "artwork", "player", "portrait", "4:3", "3:4"))
            if v.fullBleedArtwork {
                appearance.append(row(.portraitCoverArt, L10n.portraitCoverArt, "4:3", "3:4", "portrait", "artwork", "cover"))
            }
        }
        appearance += [
            row(.fullScreenDetailCover, L10n.fullScreenDetailCover, "artwork", "album", "playlist", "cover"),
            row(.showTotalDuration, L10n.showTotalDuration, "seek bar", "remaining time", "duration", "song length"),
            // Carries the keywords of the rows that only appear once it is on, so searching
            // "spotify" with animated covers off turns up the switch that brings that row back.
            row(.animatedCoverArt, L10n.animatedCoverArt, "canvas", "video", "spotify", L10n.disableSpotifyCanvas),
        ]
        if v.animatedCanvas {
            appearance += [
                row(.animatedCoverCellular, L10n.animatedCoverCellular, "canvas", "cellular", sub: true),
                row(.spotifyCanvas, L10n.integrateSpotifyCanvas, "spotify", "canvas", L10n.disableSpotifyCanvas,
                    L10n.spotifyCanvasAutoHide, L10n.prioritizeSpotifyCanvas, sub: true),
                row(.lyricsCanvasBlur, L10n.lyricsCanvasBlur, "lyrics", "canvas", "blur", "background", sub: true),
            ]
        }
        appearance.append(row(.disableArtistVideo, L10n.disableArtistVideo, L10n.disableArtistVideoSubtitle,
                              "artist", "video", "motion", "loop", "top picks"))
        appearance.append(row(.artistSignatures, L10n.tr("artist_signatures"), "autograph", L10n.tr("artist_signatures_url")))
        if v.artistSignatures {
            appearance.append(row(.signatureAPIURL, L10n.tr("artist_signatures_url"), L10n.tr("artist_signatures"), sub: true))
        }
        appearance.append(row(.syncedLyrics, L10n.syncedLyrics, "lyrics", "translation", "lrclib"))
        if v.syncedLyrics {
            appearance += [
                row(.hideLyricsPreview, L10n.hideLyricsPreview, "lyrics preview", "player", "progress bar", sub: true),
                row(.lyricsBlur, L10n.blurUnfocusedLyrics, "lyrics", "blur"),
                row(.lyricsSources, L10n.lyricsSources, "lyrics", "lrclib"),
                row(.translationLanguage, L10n.translationLanguage, "lyrics", "translate"),
            ]
        }

        return [
            SettingsGroupSpec(id: "account", header: nil, rows: [
                // The row opens the scrobbling screen, so the services it signs into are worth
                // typing even though none is named on the row.
                row(.account, L10n.accountIntegrations, "scrobbling", "last.fm", "listenbrainz", L10n.tr("spotify_sign_in")),
                row(.listenTogether, L10n.listenTogether, "jam", "party", "sync", "friends"),
            ]),
            SettingsGroupSpec(id: "audioQuality", header: L10n.audioQuality, rows: [
                row(.source, L10n.source, L10n.sourcesSubtitle, L10n.tr("addon_proxy"), "addon", "lossless", "proxy", "http", "socks5"),
                row(.networkProxy, L10n.tr("network_proxy"), "http", "socks5", "routing", "youtube"),
                row(.onWifi, L10n.onWifi, "wi-fi", "streaming quality"),
                row(.onMobileData, L10n.onMobileData, "cellular", "streaming quality"),
                row(.dolbyAtmos, L10n.dolbyAtmos, "surround", "e-ac-3"),
                row(.youtubeAudioCodec, L10n.youtubeAudioCodec, L10n.youtubeAudioCodecSubtitle, "opus", "aac", "webm", "m4a", "format", "codec", "youtube"),
                row(.directSourceStream, L10n.directSourceStream, L10n.directSourceStreamSubtitle, "addon", "lossless", "atmos", "youtube", "fallback"),
            ]),
            SettingsGroupSpec(id: "downloads", header: L10n.downloads, rows: [
                row(.downloadQuality, L10n.downloadQuality, "offline", "lossless"),
                row(.downloadWifiOnly, L10n.downloadWifiOnly, "wi-fi", "cellular", sub: true),
                row(.exportCompatibleDownloads, L10n.exportCompatibleDownloads, L10n.exportCompatibleDownloadsSubtitle,
                    "aac", "m4a", "opus", "youtube", "format", "codec", "export"),
                row(.downloadCanvas, L10n.downloadCanvas, "canvas", "offline", "animated", "video"),
                row(.keepLikedDownloaded, L10n.keepLikedDownloaded, "liked", "hearts", "offline", "auto download"),
                row(.autoSyncPlaylists, L10n.autoSyncPlaylists, L10n.playlistSyncBackground, "playlists", "sync", "offline", "auto download", "background"),
                row(.syncedPlaylists, L10n.syncedPlaylists, "playlists", "auto sync", "offline", sub: true),
            ] + (v.offlineSyncEnabled ? [row(.syncNow, L10n.syncDownloadsNow, "sync", "liked", "playlists", sub: true)] : [])),
            SettingsGroupSpec(id: "playback", header: L10n.playback, rows: playback),
            SettingsGroupSpec(id: "appearance", header: L10n.appearance, rows: appearance),
            SettingsGroupSpec(id: "contentPreferences", header: L10n.contentPreferences, rows: [
                row(.customizeHome, L10n.customizeHome, L10n.customizeHomeSubtitle,
                    "home", "feed", "sections", "reorder", "layout", "visibility"),
                row(.homeSpeedDial, L10n.speedDial, L10n.speedDialSubtitle, L10n.shelfListenAgain,
                    "speed dial", "listen again", "most played", "grid", "feed", "home"),
                row(.hideHomeChips, L10n.hideHomeChips, "chips", "categories", "filters", "mood", "genre", "feed", "home"),
                row(.hideRecents, L10n.hideRecents, "recent", "history", "feed", "home"),
                row(.hideHomeVideos, L10n.hideHomeVideos, L10n.hideHomeVideosSubtitle, "video", "feed", "home"),
                row(.hideTopPicks, BrowseStrings.hideTopPicks, "top picks", "recommendations", "feed", "home"),
                row(.hideHomeMoods, L10n.hideHomeMoods, "mood", "feed", "home"),
                row(.squareVideoThumbnails, L10n.squareVideoThumbnails, L10n.squareVideoThumbnailsSubtitle,
                    "video", "thumbnail", "cover", "artwork", "player"),
            ]),
            SettingsGroupSpec(id: "storage", header: L10n.storage, rows: [
                row(.cachedSongs, DownloadsText.offlineBackup, DownloadsText.offlineBackupSubtitle, "cache", "offline", "songs"),
                row(.showCacheFolder, DownloadsText.showCacheFolder, DownloadsText.showCacheFolderSubtitle, "library", "folder", "cache"),
                row(.localMusicFolder, L10n.localMusicFolder, DownloadsText.localFolderSubtitle, "local music", "folder", "sync", "files"),
                row(.filterNonMusicAudio, L10n.filterNonMusicAudio, L10n.filterNonMusicAudioSubtitle, "local music", "folder", "podcast", "recording", "wav"),
                row(.appleMusicLibrary, DownloadsText.appleMusicLibrary, DownloadsText.appleMusicLibrarySubtitle, "local music", "apple music", "media library", "sync"),
                row(.songCacheLimit, L10n.songCacheLimit, "cache", "space", "unlimited"),
                row(.clearSongCache, L10n.clearSongCache, "cache", "free space"),
                row(.clearImageCache, L10n.clearImageCache, "cache", "artwork", "free space"),
            ]),
            SettingsGroupSpec(id: "yourData", header: L10n.yourData, rows: (DriveAuthSession.isConfigured ? [
                row(.googleDriveBackup, L10n.driveBackupTitle, "google", "drive", "cloud", "backup", "sync", "replay"),
            ] : []) + [
                row(.replay, L10n.replay, "stats", "history", "wrapped"),
                row(.workOutGenres, L10n.workOutGenres, "genre", "replay", "MusicBrainz"),
                row(.exportData, L10n.exportData, "backup"),
                row(.importData, L10n.importData, "backup", "restore"),
            ]),
            SettingsGroupSpec(id: "widgets", header: L10n.widgets, rows: [
                row(.widgets, L10n.widgets, "home screen", "lock screen", "standby", "stand by", "dynamic island",
                    "artwork", "glass", "vinyl", "minimal", "now playing"),
            ]),
            SettingsGroupSpec(id: "miscellaneous", header: L10n.miscellaneous, rows: [
                row(.playNextOnSwipe, L10n.playNextOnSwipe, "swipe", "queue"),
                row(.dontRepeatSongs, L10n.dontRepeatSongs, "radio", "suggestions"),
                row(.hideVolumeBar, L10n.hideVolumeBar, "volume", "player"),
                row(.hidePlayerHandle, L10n.hidePlayerHandle, L10n.hidePlayerHandleSubtitle,
                    "handle", "dash", "pill", "grabber", "player", "drag indicator"),
                row(.keepScreenOn, L10n.keepScreenOn, L10n.keepScreenOnSubtitle,
                    "awake", "display", "timeout", "auto-lock", "auto lock", "autolock", "player"),
                row(.hideStatusBarInPlayer, L10n.hideStatusBarInPlayer, L10n.hideStatusBarInPlayerSubtitle,
                    "status bar", "immersive", "fullscreen", "full screen", "player", "clock", "battery", "signal"),
                row(.showQueueHistory, L10n.showQueueHistory, "player", "queue", "history", "previously played"),
                row(.hideSongStatus, L10n.hideSongStatus, "player", "playing from", "played by"),
            ]),
            SettingsGroupSpec(id: "language", header: L10n.language, rows: [
                row(.appLanguage, L10n.appLanguage, "locale", "translate"),
            ]),
            SettingsGroupSpec(id: "advanced", header: L10n.advancedOptions, rows: [
                row(.smartVersionAlignment, L10n.smartVersionAlignment, "alignment", "sync", "waveform", "video", "audio", "skit", "intro"),
                row(.showBestPart, L10n.showBestPart, "best part", "chorus", "skip", "replayed", "highlight"),
                row(.showNerdStats, L10n.showNerdStats, "debug", "bitrate", "codec"),
            ] + (v.crashReports ? [row(.sendCrashReports, L10n.sendCrashReports, "crash", "bug report", "support", "privacy")] : [])
              + [row(.keepDiagnosticLog, L10n.keepDiagnosticLog, "debug", "logs", "bug report", "support")]
              + (v.diagnosticLog ? [row(.shareDiagnosticLog, L10n.shareDiagnosticLog, "debug", "logs", "bug report", "support", "export")] : [])
              + (v.alternateIcons ? [row(.appIcon, L10n.appIcon, "icon", "launcher", "logo")] : [])),
        ]
    }
}
