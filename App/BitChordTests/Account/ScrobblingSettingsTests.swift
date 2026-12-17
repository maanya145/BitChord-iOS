import BitChordCore
import Integrations
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING §2.9 "Scrobbling": ListenBrainz by token, Last.fm through its web page, the
/// switches that ask for credentials first, signing out of Last.fm, and the timing options.
@MainActor
final class ScrobblingSettingsTests: XCTestCase {
    func testTurningAScrobblerOnWithoutCredentialsAsksForThemFirst() {
        let settings = makeAccountTestSettings()
        XCTAssertEqual(AccountScrobbling.listenBrainzSwitch(to: true, settings: settings), .openLogin)
        XCTAssertEqual(AccountScrobbling.lastfmSwitch(to: true, settings: settings), .openLogin)
        XCTAssertEqual(AccountScrobbling.listenBrainzSwitch(to: false, settings: settings), .set(false))
        XCTAssertEqual(AccountScrobbling.listenBrainzSubtitle(settings), L10n.enterTokenToEnable)
        XCTAssertEqual(AccountScrobbling.lastfmSubtitle(settings), L10n.tapToSignIn)

        settings.listenBrainzToken = "lb-token"
        XCTAssertEqual(AccountScrobbling.listenBrainzSwitch(to: true, settings: settings), .set(true))
        settings.listenBrainzEnabled = true
        XCTAssertEqual(AccountScrobbling.listenBrainzSubtitle(settings), L10n.connected)
    }

    /// ListenBrainz gets a finished listen for a track that played to its end, never for a skip,
    /// as on Android. A skip now reports how far it got, so without the check it read as a listen.
    func testListenBrainzSubmitsAFinishedListenOnlyForATrackThatEnded() async throws {
        let stub = HTTPRecordingStub { _ in .json("{\"status\":\"ok\"}") }
        let settings = makeAccountTestSettings()
        settings.listenBrainzToken = "lb-token"
        settings.listenBrainzEnabled = true
        let observer = ScrobblingObserver(settings: settings, session: stub.session)
        let skipped = Song(videoId: "lbSkipped", title: "Skipped", artist: "Artist", durationText: "3:00")
        let ended = Song(videoId: "lbEnded", title: "Ended", artist: "Artist", durationText: "3:00")
        let next = Song(videoId: "lbNext", title: "Next", artist: "Artist", durationText: "3:00")
        let singles = { stub.requests.filter { String(decoding: $0.body, as: UTF8.self).contains("\"single\"") } }

        observer.playback(didStart: next, durationMs: 180_000, isPlaying: true, previous: skipped, previousListened: false, previousPositionMs: 10_000)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(singles().isEmpty, "a skip ten seconds in is not a listen")

        observer.playback(didStart: next, durationMs: 180_000, isPlaying: true, previous: ended, previousListened: true, previousPositionMs: 180_000)
        let deadline = Date().addingTimeInterval(5)
        while singles().isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(singles().count, 1, "a track that played to its end is")
    }

    func testALastfmSignInStoresTheSessionAndTurnsScrobblingOn() {
        let settings = makeAccountTestSettings()
        AccountScrobbling.didSignInToLastfm(LastFMSessionInfo(username: "maya", sessionKey: "sk-1"), settings: settings)
        XCTAssertEqual(settings.lastfmSessionKey, "sk-1")
        XCTAssertEqual(settings.lastfmUsername, "maya")
        XCTAssertTrue(settings.lastfmEnabled)
        XCTAssertTrue(AccountScrobbling.lastfmActive(settings), "the sub-switches and timing group show")
        XCTAssertEqual(AccountScrobbling.lastfmSubtitle(settings), L10n.signedInAs("maya"))
        XCTAssertEqual(AccountScrobbling.lastfmSwitch(to: false, settings: settings), .set(false))
    }

    func testTappingTheSignedInLastfmRowSignsOutAndSwitchesEverythingOff() {
        let settings = makeAccountTestSettings()
        AccountScrobbling.didSignInToLastfm(LastFMSessionInfo(username: "maya", sessionKey: "sk-1"), settings: settings)
        settings.lastfmScrobbleEnabled = true
        settings.lastfmNowPlaying = true
        XCTAssertFalse(AccountScrobbling.tapLastfmRow(settings: settings), "signing out opens nothing")
        XCTAssertEqual(settings.lastfmSessionKey, "")
        XCTAssertEqual(settings.lastfmUsername, "")
        XCTAssertFalse(settings.lastfmEnabled)
        XCTAssertFalse(settings.lastfmScrobbleEnabled)
        XCTAssertFalse(settings.lastfmNowPlaying)
        XCTAssertTrue(AccountScrobbling.tapLastfmRow(settings: settings), "signed out, the row asks for the login")
    }

    func testAFailedLoginSaysWhatLastfmSaid() {
        XCTAssertEqual(AccountScrobbling.loginErrorMessage(LastFMError(code: 4, message: "Invalid credentials")),
                       "Invalid credentials")
        XCTAssertEqual(AccountScrobbling.loginErrorMessage(LastFMError(code: 4, message: " ")).isEmpty, false)
    }

    /// Android's sliders: 15–120 s in fives, 10–100 % in tens, 30–300 s in tens.
    func testTheTimingOptionsStepLikeAndroid() {
        XCTAssertEqual(AccountScrobbling.minDurationStep, 5, accuracy: 0.0001)
        XCTAssertEqual(AccountScrobbling.minDurationRange, 15...120)
        XCTAssertEqual(AccountScrobbling.delayPercentStep, 0.1, accuracy: 0.0001)
        XCTAssertEqual(AccountScrobbling.maxDelayRange, 30...300)
        XCTAssertEqual(AccountScrobbling.maxDelayStep, 10)
        XCTAssertEqual(AccountScrobbling.percentLabel(0.5), "50%")
        XCTAssertEqual(AccountScrobbling.secondsLabel(180), "180s")
    }

    func testTheDiscordRowSaysWhetherPresenceIsShared() {
        let settings = makeAccountTestSettings()
        XCTAssertEqual(AccountScrobbling.discordSubtitle(settings), L10n.tapToConnect)
        settings.discordToken = "t"
        XCTAssertEqual(AccountScrobbling.discordSubtitle(settings), L10n.sharingListens)
        settings.setDiscordAccount(username: "maya", name: "Maya", avatar: nil)
        XCTAssertEqual(AccountScrobbling.discordSubtitle(settings), L10n.sharingAs("maya"))
        settings.discordRpcEnabled = false
        XCTAssertEqual(AccountScrobbling.discordSubtitle(settings), L10n.connectedPresenceOff)
    }

    /// Android: `account?.email?.takeIf { it.isNotBlank() }`, so a blank email reads as none.
    func testTheAccountCardFallsBackWhenTheEmailIsBlank() {
        let named = Account(name: "Maya", email: "maya@example.com", thumbnailUrl: nil)
        XCTAssertEqual(AccountCard.subtitle(signedIn: true, account: named), "maya@example.com")
        let blank = Account(name: "Maya", email: " ", thumbnailUrl: nil)
        XCTAssertEqual(AccountCard.subtitle(signedIn: true, account: blank), L10n.youtubeMusicAccount)
        XCTAssertEqual(AccountCard.subtitle(signedIn: false, account: nil), L10n.tapToSignInGoogle)
    }

    func testTheAccountScreenRendersSignedOutAndWithEveryScrobblerOn() {
        let plain = makeAccountTestApp()
        accountHostAndLayOut(NavigationStack { AccountScreen() }.accountTestEnvironment(plain))

        let settings = makeAccountTestSettings()
        settings.listenBrainzToken = "lb"
        settings.listenBrainzEnabled = true
        AccountScrobbling.didSignInToLastfm(LastFMSessionInfo(username: "maya", sessionKey: "sk"), settings: settings)
        let busy = makeAccountTestApp(settings: settings)
        accountHostAndLayOut(NavigationStack { AccountScreen() }.accountTestEnvironment(busy))
    }

    func testTheScrobblingAlertsRender() {
        let app = makeAccountTestApp()
        accountHostAndLayOut(ListenBrainzTokenAlert(onDismiss: {}).accountTestEnvironment(app))
        accountHostAndLayOut(LastfmLoginAlert(onDismiss: {}, makeSignIn: { self.makeLastfmSignIn() })
            .accountTestEnvironment(app))
    }

    /// The Last.fm alert's three faces: the description, the wait for the approval, and an error
    /// in its place.
    func testTheLastfmAlertRendersIdleWaitingAndAfterAnError() async throws {
        let app = makeAccountTestApp()

        let idle = makeLastfmSignIn()
        accountHostAndLayOut(LastfmLoginAlert(onDismiss: {}, makeSignIn: { idle }).accountTestEnvironment(app))

        // Waiting: a token is out and the session is not coming yet.
        let waiting = makeLastfmSignIn(awaitSession: { _ in try await Task.sleep(for: .seconds(600)); throw CancellationError() })
        waiting.signIn()
        await waitUntil("the sign-in moves on") { waiting.waiting }
        accountHostAndLayOut(LastfmLoginAlert(onDismiss: {}, makeSignIn: { waiting }).accountTestEnvironment(app))
        waiting.close()

        let failed = makeLastfmSignIn(requestToken: { throw LastFMError(code: 4, message: "nope") })
        failed.signIn()
        await waitUntil("the sign-in moves on") { failed.error != nil }
        accountHostAndLayOut(LastfmLoginAlert(onDismiss: {}, makeSignIn: { failed }).accountTestEnvironment(app))
        XCTAssertEqual(failed.error, "nope")
    }

    func testClosingTheLastfmAlertStopsAskingAndClosesThePage() async throws {
        let asked = AccountTally()
        let page = RecordingLastfmPage()
        let signIn = LastfmSignIn(
            requestToken: { "tok" },
            awaitSession: { _ in
                asked.next()
                try await Task.sleep(for: .seconds(600))
                throw CancellationError()
            },
            page: page,
            onSession: { _ in XCTFail("the alert was closed before the session arrived") },
            finish: {}
        )
        signIn.signIn()
        await waitUntil("the sign-in moves on") { signIn.waiting }

        signIn.close()

        XCTAssertTrue(page.closed, "the page is closed with the alert")
        let atClose = asked.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asked.count, atClose, "closing the alert stopped the asking")
        XCTAssertNil(signIn.error, "closing is not a failure")
    }

    func testAnAnswerThatArrivesAfterTheAlertClosesIsIgnored() async throws {
        var sessions: [LastFMSessionInfo] = []
        var finished = false
        let signIn = LastfmSignIn(
            requestToken: { "tok" },
            awaitSession: { _ in
                // The answer lands anyway, after the alert was closed.
                try? await Task.sleep(for: .milliseconds(50))
                return LastFMSessionInfo(username: "listener", sessionKey: "sk")
            },
            page: RecordingLastfmPage(),
            onSession: { sessions.append($0) },
            finish: { finished = true }
        )
        signIn.signIn()
        await waitUntil("the sign-in moves on") { signIn.waiting }

        signIn.close()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(sessions.isEmpty, "an answer that lands after closing belongs to nobody")
        XCTAssertFalse(finished)
    }

    func testADoubleTapAsksForOneToken() async throws {
        let requested = AccountTally()
        let signIn = LastfmSignIn(
            requestToken: {
                requested.next()
                try await Task.sleep(for: .seconds(600))
                throw CancellationError()
            },
            awaitSession: { _ in LastFMSessionInfo(username: "listener", sessionKey: "sk") },
            page: RecordingLastfmPage(),
            onSession: { _ in },
            finish: {}
        )

        signIn.signIn()
        signIn.signIn()
        await waitUntil("a token is asked for") { requested.count > 0 }
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(requested.count, 1)
        signIn.close()
    }

    func testAnExpiredLastfmSignInStartsOverWithANewToken() async throws {
        let requested = AccountTally()
        let page = RecordingLastfmPage()
        var sessions: [LastFMSessionInfo] = []
        let signIn = LastfmSignIn(
            requestToken: { "tok-\(requested.next())" },
            awaitSession: { _ in throw LastFMError(code: LastFMError.tokenExpiredCode, message: "expired") },
            page: page,
            onSession: { sessions.append($0) },
            finish: {}
        )

        signIn.signIn()
        await waitUntil("the sign-in moves on") { signIn.error != nil }
        XCTAssertEqual(signIn.error, L10n.lastfmSignInExpired)
        XCTAssertFalse(signIn.waiting)
        XCTAssertTrue(page.closed, "the page must not cover the message")

        // The next tap starts with a new token.
        signIn.signIn()
        await waitUntil("the sign-in moves on") { page.openedTokens.count == 2 }

        XCTAssertEqual(page.openedTokens, ["tok-1", "tok-2"])
        XCTAssertTrue(sessions.isEmpty)
    }

    /// A sign-in that ends any other way keeps Last.fm's own message.
    func testAFailedWebSignInSaysWhatLastfmSaid() {
        XCTAssertEqual(AccountScrobbling.webSignInErrorMessage(LastFMError(code: 4, message: "Invalid credentials")),
                       "Invalid credentials")
        XCTAssertEqual(AccountScrobbling.webSignInErrorMessage(LastFMError(code: LastFMError.tokenExpiredCode, message: "expired")),
                       L10n.lastfmSignInExpired)
    }

    private func makeLastfmSignIn(
        requestToken: @escaping () async throws -> String = { "tok" },
        awaitSession: @escaping (String) async throws -> LastFMSessionInfo = { _ in
            LastFMSessionInfo(username: "listener", sessionKey: "sk")
        }
    ) -> LastfmSignIn {
        LastfmSignIn(requestToken: requestToken, awaitSession: awaitSession,
                     page: RecordingLastfmPage(), onSession: { _ in }, finish: {})
    }
}
