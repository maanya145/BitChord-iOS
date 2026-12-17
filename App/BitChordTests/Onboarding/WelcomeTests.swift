import XCTest
@testable import BitChord

/// The welcome pages come once, to a new install only, and a listener already signed in is not
/// asked to sign in.
final class WelcomeTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let suite = "bitchord.welcome.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testAFreshInstallIsShownTheWelcomeUntilItIsFinished() throws {
        let defaults = try defaults()
        Welcome.settle(hadPriorLaunch: false, defaults: defaults)
        XCTAssertTrue(Welcome.isDue(defaults: defaults))
        // The first launch records its build and may be killed before the pages are done: the
        // next launch still sees a fresh install's answer, not an update.
        Welcome.settle(hadPriorLaunch: true, defaults: defaults)
        XCTAssertTrue(Welcome.isDue(defaults: defaults))

        Welcome.finish(defaults: defaults)
        XCTAssertFalse(Welcome.isDue(defaults: defaults))
        Welcome.settle(hadPriorLaunch: false, defaults: defaults)
        XCTAssertFalse(Welcome.isDue(defaults: defaults))
    }

    func testAnUpdatedInstallIsNeverShownTheWelcome() throws {
        let defaults = try defaults()
        Welcome.settle(hadPriorLaunch: true, defaults: defaults)
        XCTAssertFalse(Welcome.isDue(defaults: defaults))
    }

    func testSignedInListenersSkipOnlyTheSignInPage() {
        XCTAssertEqual(Welcome.pages(signedIn: false), [.name, .signIn])
        XCTAssertEqual(Welcome.pages(signedIn: true), [.name])
    }

    func testASignInRestoringFromTheNamePageKeepsThatPage() {
        XCTAssertEqual(Welcome.restore(whenSignedIn: false, on: .name), .keepNamePage)
    }

    func testASignInRestoringOnTheSignInPageFinishes() {
        XCTAssertEqual(Welcome.restore(whenSignedIn: false, on: .signIn), .finish)
    }

    func testAnInteractiveSignInAlwaysFinishes() {
        XCTAssertEqual(Welcome.restore(whenSignedIn: true, on: .name), .finish)
        XCTAssertEqual(Welcome.restore(whenSignedIn: true, on: .signIn), .finish)
    }

    func testAPlaylistPagesTrackCoversAreReadInOrderAndOnce() {
        let art = "https://is1-ssl.mzstatic.com/image/thumb"
        let page = """
        {"artwork":{"url":"\(art)/Features/v4/e1/playlist.png/{w}x{h}cc.{f}"}},
        {"artwork":{"url":"\(art)/Music221/v4/e2/one.jpg/{w}x{h}bb.{f}"}},
        {"artwork":{"url":"\(art)/Music211/v4/08/two.rgb.jpg/{w}x{h}bb.{f}"}},
        {"artwork":{"url":"\(art)/Music221/v4/e2/one.jpg/{w}x{h}bb.{f}"}}
        """
        XCTAssertEqual(
            WelcomeCovers.artwork(inPlaylistPage: page, pixels: 600).map(\.absoluteString),
            ["\(art)/Music221/v4/e2/one.jpg/600x600bb.jpg", "\(art)/Music211/v4/08/two.rgb.jpg/600x600bb.jpg"]
        )
        XCTAssertEqual(WelcomeCovers.artwork(inPlaylistPage: "<html></html>", pixels: 600), [])
    }
}
