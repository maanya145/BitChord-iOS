import Foundation

/// Code compiled into the app, the widget extension and the Share Extension.
enum SharedConstants {
    /// The App Group the project declares for the app and its extensions.
    static let declaredAppGroup = "group.com.music.bitchord"

    /// The App Group this install was actually signed with, shared by the app and its extensions (the
    /// now-playing snapshot, the share inbox). A sideloader re-signs under its own team and renames
    /// the group (AltStore, SideStore and iloader append the team id), and a group the process isn't
    /// entitled to still opens a `UserDefaults` suite, just a private one: the app wrote the widget's
    /// snapshot where the widget could never read it, and the widget sat on "Nothing played yet".
    static let appGroup = resolveAppGroup(signed: provisionedAppGroups(), altStore: Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String])

    /// The first of `signed` (the groups in this bundle's provisioning profile, which every re-signer
    /// writes) then `altStore` (AltStore's record of its rename) that is ours; else the profile's only
    /// group, however a re-signer named it; else the declared one.
    static func resolveAppGroup(signed: [String]?, altStore: [String]?) -> String {
        ((signed ?? []) + (altStore ?? [])).first { $0 == declaredAppGroup || $0.hasPrefix(declaredAppGroup + ".") }
            ?? (signed?.count == 1 ? signed?.first : nil)
            ?? declaredAppGroup
    }

    /// The App Groups in `embedded.mobileprovision`: a signed plist inside a CMS envelope, whose XML
    /// is stored as plain text. Nil for an App Store build, which carries no profile.
    static func provisionedAppGroups(profile url: URL? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")) -> [String]? {
        guard let url, let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return nil }
        return entitlements["com.apple.security.application-groups"] as? [String]
    }

    /// Containing host `.app` bundle (resolves two levels up from `.appex` extensions).
    static var hostAppBundle: Bundle {
        let main = Bundle.main
        guard main.bundleURL.pathExtension == "appex" else { return main }
        let appURL = main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: appURL) ?? main
    }

    /// True when the active App Group container and shared UserDefaults are accessible at runtime.
    static var isAppGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil &&
        UserDefaults(suiteName: appGroup) != nil
    }

    /// The app's own URL scheme (`CFBundleURLSchemes` in BitChord-Info.plist).
    static let urlScheme = "bitchord"

    /// Opens the full player: the widget's tap target (Android's `PlayerDeepLink.EXTRA_OPEN_PLAYER`).
    static let openPlayerURL = URL(string: "bitchord://player")!

    /// Opens the native Audio Output sheet (AirPods, AirPlay, speaker, pipeline) from widget buttons.
    static let audioOutputURL = URL(string: "bitchord://audio-output")!

    /// The class the app registers under this Objective-C name to serve the widget's buttons and
    /// Siri. Looked up at run time because the widget and Share Extension are compiled from the same
    /// Shared sources but don't contain it (see ``SystemIntentBridge``).
    static let intentHandlerClassName = "BitChordSystemIntentHandler"
}
