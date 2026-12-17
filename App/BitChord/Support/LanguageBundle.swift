import Foundation
import os
import SwiftUI

/// The language the UI is shown in.
///
/// iOS normally owns the per-app language (Settings › BitChord › Language), and that path
/// keeps working: with no override set, lookups go through the main bundle like any app.
/// Android lets people pick the language inside the app too, so an override is kept in
/// UserDefaults and lookups are redirected to that language's `.lproj` without a relaunch.
enum LanguageBundle {
    /// UserDefaults key holding the chosen localization identifier ("he", "zh-Hans"...); absent = follow the system.
    static let overrideKey = "app_language_override"

    /// Every localization the app ships, in the order the language picker lists them.
    static let supported = ["en", "de", "es", "fr", "he", "hi", "id", "it", "ja", "pl", "pt", "ru", "th", "tr", "vi", "zh-Hans"]

    /// Read once, then kept: every string lookup and layout-direction read in a SwiftUI body
    /// goes through ``override``, and a preferences read each time showed up in an iPad freeze.
    /// The setter below is the only writer of the key.
    private static let cached = OSAllocatedUnfairLock(initialState: UserDefaults.standard.string(forKey: overrideKey))

    static var override: String? {
        get { cached.withLock { $0 } }
        set {
            let code = newValue.flatMap { supported.contains($0) ? $0 : nil }
            cached.withLock { cached in
                cached = code
                if let code {
                    UserDefaults.standard.set(code, forKey: overrideKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: overrideKey)
                }
            }
        }
    }

    /// Bundle that string lookups should use.
    static var current: Bundle {
        guard let code = override,
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    private static let english: Bundle = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main

    /// A string in the current language. One with no translation yet shows in English, as on
    /// Android, instead of as its key.
    static func text(_ key: String, table: String) -> String {
        let text = current.localizedString(forKey: key, value: key, table: table)
        return text == key ? english.localizedString(forKey: key, value: key, table: table) : text
    }

    /// Locale used for number formatting in localized strings.
    static var locale: Locale {
        override.map(Locale.init(identifier:)) ?? .current
    }

    /// Hebrew is the one right-to-left language shipped; SwiftUI mirrors the layout from this.
    static var layoutDirection: LayoutDirection {
        layoutDirection(override: override, preferred: Locale.preferredLanguages)
    }

    /// Judged on the language the strings actually come from (`AppLanguage.current`): a system
    /// language the app doesn't ship, such as Arabic, shows English text and must not mirror it.
    static func layoutDirection(override: String?, preferred: [String]) -> LayoutDirection {
        let code = AppLanguage.current(override: override, preferred: preferred).code
        return Locale.Language(identifier: code).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }
}
