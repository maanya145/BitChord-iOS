// Shared widget style enums for Home Screen and Lock Screen widgets, compiled into both the app and extension.

import Foundation

/// The visual style a user can pick for any home-screen BitChord widget.
enum WidgetStyle: String, CaseIterable, Codable, Sendable {
    /// Full-bleed album art with smooth blurred scrim (or blurred cover backdrop for Pill).
    case artwork
    /// Translucent album-tinted Liquid Glass card with BitChord badge and progress timeline.
    case glass
    /// Matte vinyl turntable & album sleeve aesthetic with spinning-style grooves and tonearm.
    case vinyl
    /// Deep OLED black minimal card with crimson BitChord accents and capsule controls.
    case minimal

    var displayName: String {
        switch self {
        case .artwork: return SharedStrings.widgetStyleArtwork
        case .glass: return SharedStrings.widgetStyleGlass
        case .vinyl: return SharedStrings.widgetStyleVinyl
        case .minimal: return SharedStrings.widgetStyleMinimal
        }
    }

    static let defaultsKey = "preferred_widget_style"

    /// Loads the active widget style stored in the shared App Group container.
    static func loadPreferred(from defaults: UserDefaults? = UserDefaults(suiteName: SharedConstants.appGroup)) -> WidgetStyle {
        guard let raw = defaults?.string(forKey: defaultsKey), let style = WidgetStyle(rawValue: raw) else {
            return .artwork
        }
        return style
    }

    /// Saves the preferred widget style into the shared App Group so Home Screen widgets follow app changes.
    func savePreferred(to defaults: UserDefaults? = UserDefaults(suiteName: SharedConstants.appGroup)) {
        defaults?.set(rawValue, forKey: Self.defaultsKey)
        defaults?.synchronize()
    }
}

/// Visual variant for Lock Screen widgets.
enum LockWidgetStyle: String, CaseIterable, Codable, Sendable {
    /// Native frosted ring/card with album thumbnail and progress track.
    case classic
    /// Vinyl disc / transport controls focus.
    case vinyl
    /// Compact header with 4-action transport deck (Previous / Play / Next / Like).
    case deck
    /// Telemetry bar with live audio meter, ticking timer, and bold progress track.
    case waveform
    /// Clean typographic focus leaving maximum width for long track & artist names.
    case minimal

    var displayName: String {
        switch self {
        case .classic: return SharedStrings.widgetStyleGlassRing
        case .vinyl: return SharedStrings.widgetStyleVinyl
        case .deck: return SharedStrings.widgetStyleControls
        case .waveform: return SharedStrings.widgetStyleMeter
        case .minimal: return SharedStrings.widgetStyleClean
        }
    }

    static let defaultsKey = "preferred_lock_widget_style"

    /// Loads the active Lock Screen widget style stored in the shared App Group container.
    static func loadPreferred(from defaults: UserDefaults? = UserDefaults(suiteName: SharedConstants.appGroup)) -> LockWidgetStyle {
        guard let raw = defaults?.string(forKey: defaultsKey), let style = LockWidgetStyle(rawValue: raw) else {
            return .classic
        }
        return style
    }

    /// Saves the preferred Lock Screen widget style into the shared App Group.
    func savePreferred(to defaults: UserDefaults? = UserDefaults(suiteName: SharedConstants.appGroup)) {
        defaults?.set(rawValue, forKey: Self.defaultsKey)
        defaults?.synchronize()
    }
}
