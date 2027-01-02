import Foundation

/// The app's strings, for code that also runs in the extensions.
///
/// The string catalog (`Localizable.xcstrings`, keyed by the Android resource names) is compiled
/// into the app bundle only. An extension lives inside the app bundle (`BitChord.app/PlugIns/…`),
/// and may read its container's resources, so lookups go to the app bundle from wherever they run
/// rather than shipping a second copy of every translation. In the app this is what `L10n` does.
enum SharedStrings {
    /// The containing app's bundle: `Bundle.main` in the app, two levels up from an `.appex`.
    static var appBundle: Bundle { SharedConstants.hostAppBundle }

    /// The in-app language key (`LanguageBundle.overrideKey`). The app keeps it in its own defaults;
    /// the app mirrors it into the App Group under the same key (``WidgetLanguageMirror``) so the
    /// widget, which can't read the app's defaults, speaks the language the app does.
    static let languageOverrideKey = "app_language_override"

    static var isExtension: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

    /// The in-app language code, or nil to follow the system.
    static var languageOverride: String? {
        let defaults = isExtension ? UserDefaults(suiteName: SharedConstants.appGroup) : UserDefaults.standard
        return defaults?.string(forKey: languageOverrideKey)
    }

    /// The bundle lookups use: the app's in-app language when one is set, else the system's.
    static var bundle: Bundle {
        let app = appBundle
        if let code = languageOverride,
           let path = app.path(forResource: code, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        return app
    }

    private static var locale: Locale {
        languageOverride.map(Locale.init(identifier:)) ?? .current
    }

    static func tr(_ key: String, _ fallback: String) -> String {
        NSLocalizedString(key, tableName: "Localizable", bundle: bundle, value: fallback, comment: "")
    }

    static var widgetNothingPlayed: String { tr("widget_nothing_played", "Nothing played yet") }
    static var widgetPlay: String { tr("widget_play", "Play") }
    static var widgetPause: String { tr("widget_pause", "Pause") }
    static var widgetNext: String { tr("widget_next", "Next") }
    static var widgetPrevious: String { tr("widget_previous", "Previous") }
    static var widgetArtwork: String { tr("widget_artwork", "Album art") }
    static var widgetOpenBitChord: String { tr("widget_open_bitchord", "Open BitChord") }
    static var widgetSquareLabel: String { tr("widget_square_label", "Now playing 2×2") }
    static var widgetWideLabel: String { tr("widget_wide_label", "Now playing 4×2") }
    static var widgetPillLabel: String { tr("widget_pill_label", "Now playing 4×1") }
    static var widgetLargeLabel: String { tr("widget_large_label", "Now playing 4×4") }
    static var widgetLargeDescription: String { tr("widget_large_description", "Album art with the track, progress and all playback controls, on a large square.") }
    static var widgetNowPlayingLabel: String { tr("now_playing", "Now playing") }
    static var widgetLockScreenDescription: String { tr("widget_lock_screen_description", "The track on the Lock Screen, without playback controls. Tapping opens BitChord.") }
    static var widgetSquareDescription: String { tr("widget_square_description", "Album art with playback controls, in a square.") }
    static var widgetWideDescription: String { tr("widget_wide_description", "Album art with the track and playback controls, full width.") }
    static var widgetPillDescription: String { tr("widget_pill_description", "The track with Like, Shuffle and playback controls, in a single row.") }
    static var widgetLockCircularLabel: String { tr("widget_lock_circular_label", "Lock Screen circular") }
    static var widgetLockCircularDescription: String { tr("widget_lock_circular_description", "Album art with live progress ring and play/pause toggle.") }
    static var widgetLockRectangularLabel: String { tr("widget_lock_rectangular_label", "Lock Screen bar") }
    static var widgetLockRectangularDescription: String { tr("widget_lock_rectangular_description", "Track name, album art, live progress, and controls on the Lock Screen.") }
    static var widgetLockInlineLabel: String { tr("widget_lock_inline_label", "Lock Screen inline") }
    static var widgetLockInlineDescription: String { tr("widget_lock_inline_description", "Shows the current track right above your Lock Screen clock.") }
    static var widgetPreviewTitle: String { tr("widget_preview_title", "Song title") }
    static var widgetPreviewArtist: String { tr("widget_preview_artist", "Artist") }
    static var like: String { tr("like", "Like") }
    static var removeFromLiked: String { tr("remove_from_liked", "Remove from liked") }
    static var shuffleOn: String { tr("shuffle_on", "Shuffle on") }
    static var shuffleOff: String { tr("shuffle_off", "Shuffle off") }
    static var appName: String { tr("app_name", "BitChord") }

    static var widgetBuffering: String { tr("widget_buffering", "Buffering…") }
    static var widgetLoading: String { tr("widget_loading", "Loading…") }
    static var widgetMediaOutput: String { tr("widget_media_output", "Media output") }
    static func widgetMediaOutputLabel(_ value1: String) -> String {
        String(format: tr("widget_media_output_label", "Media output: %1$@"), locale: locale, value1)
    }
    static var widgetPhoneSpeaker: String { tr("widget_phone_speaker", "Phone speaker") }
    static var widgetPlaybackUnavailable: String { tr("widget_playback_unavailable", "Playback unavailable") }
    static func widgetSeekPercent(_ value1: Int) -> String {
        String(format: tr("widget_seek_percent", "Seek to %1$lld percent"), locale: locale, value1)
    }
    static var widgetSlotBottom: String { tr("widget_slot_bottom", "Bottom") }
    static var widgetSlotBottomLeft: String { tr("widget_slot_bottom_left", "Bottom left (2×2)") }
    static var widgetSlotBottomRight: String { tr("widget_slot_bottom_right", "Bottom right (2×2)") }
    static func widgetSlotBottomSize(_ value1: String) -> String {
        String(format: tr("widget_slot_bottom_size", "Bottom (%1$@)"), locale: locale, value1)
    }
    static var widgetSlotLeft: String { tr("widget_slot_left", "Left") }
    static var widgetSlotMiddle: String { tr("widget_slot_middle", "Middle") }
    static var widgetSlotMiddleLeft: String { tr("widget_slot_middle_left", "Middle left (2×2)") }
    static var widgetSlotMiddleRight: String { tr("widget_slot_middle_right", "Middle right (2×2)") }
    static func widgetSlotMiddleSize(_ value1: String) -> String {
        String(format: tr("widget_slot_middle_size", "Middle (%1$@)"), locale: locale, value1)
    }
    static var widgetSlotRight: String { tr("widget_slot_right", "Right") }
    static var widgetSlotTop: String { tr("widget_slot_top", "Top") }
    static var widgetSlotTopLeft: String { tr("widget_slot_top_left", "Top left (2×2)") }
    static var widgetSlotTopRight: String { tr("widget_slot_top_right", "Top right (2×2)") }
    static func widgetSlotTopSize(_ value1: String) -> String {
        String(format: tr("widget_slot_top_size", "Top (%1$@)"), locale: locale, value1)
    }
    static var widgetStyleArtwork: String { tr("widget_style_artwork", "Artwork") }
    static var widgetStyleClean: String { tr("widget_style_clean", "Clean") }
    static var widgetStyleControls: String { tr("widget_style_controls", "Controls") }
    static var widgetStyleGlass: String { tr("widget_style_glass", "Glass") }
    static var widgetStyleGlassRing: String { tr("widget_style_glass_ring", "Glass ring") }
    static var widgetStyleMeter: String { tr("widget_style_meter", "Meter") }
    static var widgetStyleMinimal: String { tr("widget_style_minimal", "Minimal") }
    static var widgetStyleVinyl: String { tr("widget_style_vinyl", "Vinyl") }
    static var widgetTrackLoading: String { tr("widget_track_loading", "Loading track…") }
    static var widgetTrackUnavailable: String { tr("widget_track_unavailable", "Track unavailable") }
}
