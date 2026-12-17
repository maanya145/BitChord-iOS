import Foundation

/// When the welcome pages (OnboardingScreen.kt: the Listen Together name, then YouTube sign-in)
/// are shown, and which of them.
enum Welcome {
    enum Page: Hashable { case name, signIn }

    static let doneKey = "welcome_done"

    /// Decides once, at launch, before the build records itself: a first launch is due the
    /// welcome, an update from a build that had none is not (Android shows an update the pages
    /// once; here the listener already has their settings, and a name if they wanted one).
    /// Later launches leave the answer alone, so an interrupted first run still gets its pages.
    static func settle(hadPriorLaunch: Bool, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: doneKey) == nil else { return }
        defaults.set(hadPriorLaunch, forKey: doneKey)
    }

    static func isDue(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: doneKey) as? Bool == false
    }

    static func finish(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: doneKey)
    }

    /// A listener who is already signed in is only asked for a name.
    static func pages(signedIn: Bool) -> [Page] {
        signedIn ? [.name] : [.name, .signIn]
    }

    /// What a sign-in that arrives while the pages are up should do. An interactive sign-in, or a
    /// saved session restoring on the sign-in page, ends the welcome. A restore seen from the name
    /// page only drops the sign-in page, keeping the typed name.
    enum Restore: Equatable { case finish, keepNamePage }

    static func restore(whenSignedIn signingIn: Bool, on page: Page) -> Restore {
        signingIn || page == .signIn ? .finish : .keepNamePage
    }
}
