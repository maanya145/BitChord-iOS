import BitChordCore
import Foundation
import Integrations
import Playback
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING §2.9 "Discord Rich Presence": signing in (the web login's token harvest, or a pasted
/// token verified first), the card's settings, and the live preview of what Discord will show.
@MainActor
final class DiscordPresenceScreenTests: XCTestCase {
    private let user = DiscordUserInfo(id: "1", username: "maya", name: "Maya", avatar: "https://cdn.discordapp.com/avatars/1/a.png")

    /// The login screen tears its web view down whenever it disappears, and returning mid-flow must
    /// not leave it stopped.
    func testLeavingAndReturningMidDiscordLoginResumesTheStoppedPage() {
        let controller = DiscordLoginWebController()
        controller.start()

        controller.tearDown()
        XCTAssertTrue(controller.isTornDown)

        controller.resume()
        XCTAssertFalse(controller.isTornDown, "back on screen the page is live again")
        controller.tearDown()
    }

    func testAPastedTokenIsVerifiedBeforeItIsSaved() async {
        let settings = makeAccountTestSettings()
        let rejected = await DiscordTokenCheck.verifyAndSave("bad", settings: settings) { _ in nil }
        XCTAssertFalse(rejected)
        XCTAssertEqual(settings.discordToken, "", "a token Discord refuses is never stored")

        var asked: String?
        let accepted = await DiscordTokenCheck.verifyAndSave("  good-token \n", settings: settings) { token in
            asked = token
            return self.user
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(asked, "good-token")
        XCTAssertEqual(settings.discordToken, "good-token")
        XCTAssertEqual(settings.discordUsername, "maya")
        XCTAssertEqual(DiscordCard.accountTitle(settings), "Maya")
        XCTAssertEqual(DiscordCard.accountSubtitle(settings), "@maya")
    }

    func testATokenCheckThatNeverReachedDiscordIsNotARejection() async {
        let settings = makeAccountTestSettings()
        do {
            _ = try await DiscordTokenCheck.verifyAndSave("good", settings: settings) { _ in throw URLError(.notConnectedToInternet) }
            XCTFail("an unanswered check must not read as refused")
        } catch {
            XCTAssertEqual(BrowseErrorText.friendly(error), L10n.noInternetConnection)
        }
        XCTAssertEqual(settings.discordToken, "")
    }

    func testTheWebLoginReadsTheTokenOnlyOnceTheSignInFlowIsLeft() {
        XCTAssertFalse(DiscordLogin.isSignedIn(URL(string: "https://discord.com/login")))
        XCTAssertFalse(DiscordLogin.isSignedIn(URL(string: "https://discord.com/register")))
        XCTAssertFalse(DiscordLogin.isSignedIn(URL(string: "https://example.com/app")))
        XCTAssertTrue(DiscordLogin.isSignedIn(URL(string: "https://discord.com/app")))
        XCTAssertTrue(DiscordLogin.isSignedIn(URL(string: "https://discord.com/channels/@me")))
        XCTAssertNil(DiscordLogin.token(fromScriptResult: ""))
        XCTAssertNil(DiscordLogin.token(fromScriptResult: "undefined"))
        XCTAssertNil(DiscordLogin.token(fromScriptResult: nil))
        XCTAssertEqual(DiscordLogin.token(fromScriptResult: "abc.def"), "abc.def")
        XCTAssertEqual(DiscordLogin.maxTokenAttempts, 12)
    }

    func testTheCardFollowsTheStatusActivityAndButtons() {
        let settings = makeAccountTestSettings()
        XCTAssertEqual(DiscordPresenceStatus(stored: "weird"), .online)
        XCTAssertEqual(DiscordActivityKind(stored: ""), .listening)
        XCTAssertFalse(DiscordCard.showsCustomization(settings), "not connected")
        settings.discordToken = "t"
        settings.discordAdvancedMode = true
        XCTAssertTrue(DiscordCard.showsCustomization(settings))
        settings.discordRpcEnabled = false
        XCTAssertFalse(DiscordCard.presenceOptionsEnabled(settings))

        settings.discordActivityType = "playing"
        settings.discordActivityName = "Night Drive"
        XCTAssertEqual(DiscordCard.heading(settings), "\(L10n.verbPlaying) Night Drive".uppercased())

        let song = Song(videoId: "khnokW3Mw24", title: "Instant Crush", artist: "Daft Punk")
        XCTAssertEqual(DiscordCard.buttonLabel("", fallback: DiscordPresenceClient.defaultButton1, song: nil),
                       DiscordPresenceClient.defaultButton1)
        XCTAssertEqual(DiscordCard.buttonLabel("Hear {title}", fallback: "", song: song),
                       DiscordPresenceClient.resolveVariables("Hear {title}", song: song))
        XCTAssertEqual(DiscordCard.clock(83_900), "1:23")
        XCTAssertEqual(DiscordCard.progress(positionMs: 50, durationMs: 0), 0)
    }

    /// Only premium formats earn the preview's quality line, from what the engine measured.
    func testTheQualityLineComesFromMeasuredStats() {
        let lossless = PlaybackStats(itemID: "x", codec: "flac", sampleRateHz: 96_000, channels: 2, bitDepth: 24)
        XCTAssertEqual(DiscordCard.snapshot(lossless)?.mimeType, "audio/flac")
        XCTAssertNotNil(DiscordCard.audioQualityLine(lossless, enabled: true))
        XCTAssertNil(DiscordCard.audioQualityLine(lossless, enabled: false))
        XCTAssertNil(DiscordCard.audioQualityLine(PlaybackStats(itemID: "y", codec: "aac", sampleRateHz: 44_100), enabled: true))
        XCTAssertNil(DiscordCard.audioQualityLine(nil, enabled: true))
    }

    /// Opening the screen with a connected token refreshes who it belongs to.
    func testTheScreenRefreshesTheConnectedAccount() {
        let settings = makeAccountTestSettings()
        settings.discordToken = "t"
        settings.discordAdvancedMode = true
        let app = makeAccountTestApp(settings: settings)
        let host = accountHostAndLayOut(NavigationStack { DiscordScreen { _ in self.user } }.accountTestEnvironment(app))
        accountWait { settings.discordName == "Maya" }
        XCTAssertEqual(settings.discordName, "Maya")
        XCTAssertEqual(settings.discordAvatar, user.avatar)
        _ = host
    }

    func testTheScreenAndItsAlertsRenderConnectedAndNot() {
        let app = makeAccountTestApp()
        accountHostAndLayOut(NavigationStack { DiscordScreen { _ in nil } }.accountTestEnvironment(app))
        accountHostAndLayOut(DiscordTokenAlert(onDismiss: {}, fetchUser: { _ in nil }).accountTestEnvironment(app))
        accountHostAndLayOut(ChoiceAlert(title: L10n.status, message: L10n.statusDialogMessage,
                                         options: DiscordPresenceStatus.allCases, selected: .idle,
                                         label: \.label, detail: { $0.detail },
                                         onSelect: { _ in }, onDismiss: {}).accountTestEnvironment(app))
        accountHostAndLayOut(TextValueAlert(title: L10n.name, message: "", placeholder: "BitChord", initial: "",
                                            onSave: { _ in }, onDismiss: {}).accountTestEnvironment(app))
        accountHostAndLayOut(DiscordLoginScreen(startsLoading: false).accountTestEnvironment(app))
    }
}

/// The observer's half of "Discord Rich Presence" (PORTING §2.9): what the card carries while a
/// track plays, read back from a gateway the test runs in-process.
@MainActor
final class DiscordPresencePlaybackTests: XCTestCase {
    /// The player's rate, held where both the test and the observer's `speed` closure read it.
    private final class RateBox {
        var rate: Float = 1
    }

    /// The card's timestamps are two absolute instants Discord counts down on its own clock, so a
    /// seek or a speed change — the two changes to a playing track no other callback reports — must
    /// put a fresh card out, or the profile keeps counting down from a playhead the listener has
    /// left. An ordinary tick must not, since Discord rate-limits presence updates.
    func testASeekOrASpeedChangePutsAFreshCardOut() async throws {
        let settings = makeTestSettings()
        settings.discordRpcEnabled = true
        settings.discordToken = "test-token"
        let rate = RateBox()
        let transport = FakeDiscordGatewayTransport()
        let socket = DiscordGatewaySocket(token: "test-token", makeTransport: { _ in transport })
        defer { Task { await socket.close() } }
        // The artwork mirror's POST fails against the stub, so the card falls back to the bundled sleeve.
        let http = HTTPRecordingStub { _ in .status(404) }
        let observer = DiscordPresenceObserver(settings: settings, speed: { rate.rate }, stats: { _ in nil })
        observer.makeClient = { token in DiscordPresenceClient(token: token, session: http.session, socket: socket) }
        let song = Song(videoId: "discordseek1", title: "Envolver", artist: "Anitta", durationText: "3:11")

        // Taken before the start, which is where the card's own clock (publishedAt) begins: the
        // handshake can take arbitrary time, and the tick must track the publish instant, not the
        // moment the test first saw the card.
        let startedAt = Date()
        observer.playback(didStart: song, durationMs: 191_000, isPlaying: true, previous: nil,
                          previousListened: false, previousPositionMs: 0)
        await waitUntil("the card goes up") { transport.presences.count == 1 }

        // An ordinary tick, where the card already puts the playhead.
        try await Task.sleep(for: .milliseconds(200))
        observer.playback(progress: song, positionMs: Int64(Date().timeIntervalSince(startedAt) * 1_000),
                          durationMs: 191_000, isPlaying: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(transport.presences.count, 1, "an ordinary tick is not worth a network update")

        // A scrub to halfway through the track.
        observer.playback(progress: song, positionMs: 95_000, durationMs: 191_000, isPlaying: true)
        await waitUntil("the seek puts a fresh card out") { transport.presences.count == 2 }
        let sought = try XCTUnwrap(transport.presences.last)
        let soughtStart = try XCTUnwrap((sought.activities?.first ?? nil)?.timestamps?.start)
        let expectedStart = Int64(Date().timeIntervalSince1970 * 1_000) - 95_000
        XCTAssertLessThan(abs(soughtStart - expectedStart), 2_000, "the fresh card counts down from where the listener now is")

        // A speed change: the timestamps divide the rate out, and the title carries it.
        rate.rate = 1.5
        let sinceSought = Date()
        observer.playback(progress: song, positionMs: 95_000 + Int64(Date().timeIntervalSince(sinceSought) * 1_000),
                          durationMs: 191_000, isPlaying: true)
        await waitUntil("a speed change puts a fresh card out") { transport.presences.count == 3 }
        let sped = try XCTUnwrap(transport.presences.last)
        XCTAssertEqual((sped.activities?.first ?? nil)?.details, "Envolver [1.50x]")
    }
}

/// A Discord gateway the test runs in-process: it answers the handshake the socket drives through
/// ``DiscordGatewayTransport`` and keeps every frame the socket sent, so the test can read the
/// presence pushes back out of them.
final class FakeDiscordGatewayTransport: DiscordGatewayTransport, @unchecked Sendable {
    private static let hello = #"{"op":10,"d":{"heartbeat_interval":41250}}"#
    private static let ready = #"{"t":"READY","s":1,"op":0,"d":{"session_id":"SID"}}"#
    private static let heartbeatAck = #"{"t":null,"s":1,"op":11,"d":null}"#

    private let lock = NSLock()
    private var pending: [String] = [FakeDiscordGatewayTransport.hello]
    private var waiters: [CheckedContinuation<String, Error>] = []
    private(set) var sentFrames: [String] = []

    func send(_ text: String) async throws {
        let answer: String? = lock.withLock {
            sentFrames.append(text)
            if text.contains(#""op":2"#) { return Self.ready }
            if text.contains(#""op":1"#) { return Self.heartbeatAck }
            return nil
        }
        if let answer { deliver(answer) }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let next: String? = lock.withLock {
                if let first = pending.first {
                    pending.removeFirst()
                    return first
                }
                waiters.append(continuation)
                return nil
            }
            if let next { continuation.resume(returning: next) }
        }
    }

    func close() async {
        let toFail = lock.withLock {
            pending = []
            let waiters = self.waiters
            self.waiters = []
            return waiters
        }
        toFail.forEach { $0.resume(throwing: DiscordTransportClosed()) }
    }

    private func deliver(_ text: String) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            if let first = waiters.first {
                waiters.removeFirst()
                return first
            }
            pending.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    /// Every presence the socket pushed, decoded out of its op-3 frame.
    var presences: [DiscordPresence] {
        lock.withLock { sentFrames }.compactMap { frame in
            guard let data = frame.data(using: .utf8),
                  let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (envelope["op"] as? Int) == 3,
                  let presence = envelope["d"],
                  let presenceData = try? JSONSerialization.data(withJSONObject: presence) else { return nil }
            return try? JSONDecoder().decode(DiscordPresence.self, from: presenceData)
        }
    }
}
