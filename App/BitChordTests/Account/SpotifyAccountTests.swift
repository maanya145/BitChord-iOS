import BitChordCore
import InnerTube
import WebKit
import XCTest
@testable import BitChord

/// The Spotify group in Account & integrations (ports auth/SpotifyLoginScreen.kt and the Spotify
/// group of AccountAndScrobblingScreen.kt): which pages the sign-in may visit, which cookie it
/// keeps, the login browser it runs in, and the row with its Disconnect.
@MainActor
final class SpotifyAccountTests: XCTestCase {
    func testLoginHostAllowlistAcceptsOnlySpotifyAndIdentityProviders() {
        XCTAssertTrue(SpotifyAccount.isAllowedLoginHost(URL(string: "https://accounts.spotify.com/login")))
        XCTAssertTrue(SpotifyAccount.isAllowedLoginHost(URL(string: "https://open.spotify.com/")))
        XCTAssertTrue(SpotifyAccount.isAllowedLoginHost(URL(string: "https://accounts.google.com/o/oauth2")))
        XCTAssertTrue(SpotifyAccount.isAllowedLoginHost(URL(string: "https://appleid.apple.com/auth")))
        XCTAssertFalse(SpotifyAccount.isAllowedLoginHost(URL(string: "http://accounts.spotify.com/login")))
        XCTAssertFalse(SpotifyAccount.isAllowedLoginHost(URL(string: "https://evil-spotify.com/phish")))
        XCTAssertFalse(SpotifyAccount.isAllowedLoginHost(nil))
    }

    func testExtractsNonEmptySpDcCookie() {
        let other = cookie("sp_t", "abc", domain: ".spotify.com")
        let blank = cookie("sp_dc", "   ", domain: ".spotify.com")
        let valid = cookie("sp_dc", "test-cookie", domain: ".spotify.com")
        XCTAssertNil(SpotifyAccount.extractSpDcCookie(from: [other, blank]))
        XCTAssertEqual(SpotifyAccount.extractSpDcCookie(from: [other, valid]), "test-cookie")
    }

    /// Android reads only the cookies that apply to https://open.spotify.com; a look-alike domain
    /// must never hand its `sp_dc` over as the Spotify session.
    func testReadsSpDcOnlyFromSpotifysOwnDomain() {
        XCTAssertEqual(SpotifyAccount.extractSpDcCookie(from: [cookie("sp_dc", "test-cookie", domain: "open.spotify.com")]),
                       "test-cookie")
        for domain in ["evil-spotify.com", ".notspotify.com", "spotify.com.attacker.example", ".example.com"] {
            XCTAssertNil(SpotifyAccount.extractSpDcCookie(from: [cookie("sp_dc", "test-cookie", domain: domain)]), domain)
        }
    }

    /// The login page presents as Safari (Google's "Continue with Google" refuses browsers it
    /// can't place) and keeps nothing once it closes, so the next sign-in asks for the account again.
    func testTheLoginBrowserIdentifiesAsSafariAndKeepsNothing() {
        let configuration = SpotifyAccount.loginWebViewConfiguration()
        XCTAssertEqual(configuration.applicationNameForUserAgent, YouTubeWebLogin.safariApplicationName)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
    }

    /// The row reads "Tap to connect" until a cookie is stored, then "Connected" (and shows
    /// Disconnect). Disconnect empties the cookie, which Spotify Canvas reads too, as on Android.
    func testTheSpotifyRowSaysWhetherConnectedAndDisconnectForgetsTheCookie() {
        let settings = makeAccountTestSettings()
        XCTAssertFalse(SpotifyAccount.isConnected(settings))
        XCTAssertEqual(SpotifyAccount.subtitle(settings), L10n.tapToConnect)

        settings.spotifySpdcToken = "test-cookie"
        XCTAssertTrue(SpotifyAccount.isConnected(settings))
        XCTAssertEqual(SpotifyAccount.subtitle(settings), L10n.connected)

        SpotifyAccount.disconnect(settings)
        XCTAssertEqual(settings.spotifySpdcToken, "")
        XCTAssertFalse(SpotifyAccount.isConnected(settings))
        XCTAssertEqual(SpotifyAccount.subtitle(settings), L10n.tapToConnect)
    }

    private func cookie(_ name: String, _ value: String, domain: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"])!
    }
}
