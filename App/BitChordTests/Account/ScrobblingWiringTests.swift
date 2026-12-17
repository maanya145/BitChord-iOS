import BitChordCore
import Integrations
import XCTest
@testable import BitChord

/// PORTING §2.9 "Scrobbling": the Last.fm web sign-in, and what a played track sends to
/// Last.fm and ListenBrainz.
@MainActor
final class ScrobblingWiringTests: XCTestCase {
    /// The sign-in the Account screen runs (`AccountScrobbling.liveLastfmSignIn`), against a server
    /// standing in for Last.fm at the endpoint Settings names: a signed token request, the approval
    /// page opened with that token, and the session it is traded for.
    func testTheWebSignInRequestsATokenThenTradesItForTheSession() async throws {
        let server = try LoopbackHTTPServer { request in
            request.form["method"] == "auth.getToken"
                ? .json(#"{"token":"tok-1"}"#)
                : .json(#"{"session":{"name":"maya","key":"sk-live","subscriber":0}}"#)
        }
        try await server.start(for: self)
        let settings = makeTestSettings()
        settings.lastfmApiKey = "api-key"
        settings.lastfmSecret = "api-secret"
        settings.lastfmEndpoint = server.baseURL.appending(path: "2.0/").absoluteString
        let page = RecordingLastfmPage()
        let finished = AccountTally()
        let signIn = AccountScrobbling.liveLastfmSignIn(settings: settings, finish: { finished.next() }, page: page)

        signIn.signIn()

        await waitUntil("the token is traded for a session") { settings.lastfmSessionKey == "sk-live" }
        XCTAssertEqual(settings.lastfmUsername, "maya")
        XCTAssertTrue(settings.lastfmEnabled, "a signed-in Last.fm is switched on")
        XCTAssertEqual(page.openedTokens, ["tok-1"], "the approval page is opened with the token")
        XCTAssertTrue(page.closed, "the page is closed once the session arrives")
        XCTAssertEqual(finished.count, 1, "the alert is closed")
        XCTAssertEqual(server.requests.map { $0.form["method"] }, ["auth.getToken", "auth.getSession"])
        for request in server.requests {
            var fields = request.form
            XCTAssertEqual(fields["api_key"], "api-key")
            let signature = fields.removeValue(forKey: "api_sig")
            fields.removeValue(forKey: "format")
            XCTAssertEqual(signature, LastFMSignature.signature(params: fields, secret: "api-secret"),
                           "signed over every field, with the secret")
        }
        XCTAssertEqual(server.requests.last?.form["token"], "tok-1")
    }

    /// A play, through the observer the app registers for it: Last.fm hears "now playing" at the
    /// start, then the scrobble once the track has played its share.
    func testAPlayedTrackIsSentToLastfmAsNowPlayingThenScrobbled() async throws {
        let http = scrobblerStub()
        let harness = PlayerHarness(test: self)
        let settings = harness.settings
        settings.lastfmApiKey = "api-key"
        settings.lastfmSecret = "api-secret"
        settings.lastfmSessionKey = "sk-live"
        settings.lastfmUsername = "maya"
        settings.lastfmEnabled = true
        settings.lastfmScrobbleEnabled = true
        settings.lastfmNowPlaying = true
        // A six-second track, scrobbled after a tenth of it.
        settings.scrobbleMinDuration = 1
        settings.scrobbleDelayPercent = 0.1
        harness.player.addObserver(ScrobblingObserver(settings: settings, session: http.session, queue: ScrobbleQueue(fileURL: makeTemporaryDirectory(self).appending(path: "queue.json"))))
        let song = try harness.song("scrobble001", seconds: 6)

        harness.player.play([song], startAt: 0)

        let lastFM = { http.requests.filter { $0.url.host == "ws.audioscrobbler.com" } }
        await waitUntil("Last.fm hears now playing, then the scrobble") { lastFM().count >= 2 }
        let calls = lastFM().map(\.form)
        XCTAssertEqual(calls.map { $0["method"] }, ["track.updateNowPlaying", "track.scrobble"])
        guard calls.count == 2 else { return }
        XCTAssertEqual(calls[0]["artist"], song.artist)
        XCTAssertEqual(calls[0]["track"], song.title)
        XCTAssertEqual(calls[0]["sk"], "sk-live")
        XCTAssertEqual(calls[1]["artist[0]"], song.artist)
        XCTAssertEqual(calls[1]["track[0]"], song.title)
        XCTAssertEqual(calls[1]["duration[0]"], "6")
        XCTAssertTrue(http.requests.allSatisfy { $0.url.host == "ws.audioscrobbler.com" }, "nothing went to ListenBrainz, which is off")
    }

    /// ListenBrainz hears "playing now" when a track starts, and the finished listen when the next
    /// one takes over.
    func testPlayingNowAndTheFinishedListenReachListenBrainzWithTheToken() async throws {
        let http = scrobblerStub()
        let harness = PlayerHarness(test: self)
        let settings = harness.settings
        settings.listenBrainzEnabled = true
        settings.listenBrainzToken = "lb-token"
        harness.player.addObserver(ScrobblingObserver(settings: settings, session: http.session, queue: ScrobbleQueue(fileURL: makeTemporaryDirectory(self).appending(path: "queue.json"))))
        let first = try harness.song("brainz00001", seconds: 6)
        let second = try harness.song("brainz00002", seconds: 6)

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track is playing now") { http.requests.count == 1 }
        // Played to its end, not skipped: only a track that ended is a finished listen.

        await waitUntil("the finished listen and the second track's playing now arrive", timeout: 30) { http.requests.count == 3 }
        let listens = http.requests.map { request -> String in
            let metadata = ((request.json["payload"] as? [[String: Any]])?.first?["track_metadata"] as? [String: Any]) ?? [:]
            return "\(request.json["listen_type"] as? String ?? "?") \(metadata["track_name"] as? String ?? "?")"
        }
        XCTAssertEqual(listens.sorted(), ["playing_now \(first.title)", "playing_now \(second.title)", "single \(first.title)"])
        XCTAssertTrue(http.requests.allSatisfy { $0.headers["authorization"] == "Token lb-token" })
        XCTAssertTrue(http.requests.allSatisfy { $0.url.host == "api.listenbrainz.org" })
    }

    /// A row restored paused and played later: the finished listen starts when it was first heard,
    /// not when it was restored.
    func testAFinishedListenStartsWhenARestoredRowIsPlayed() async throws {
        let http = scrobblerStub()
        let settings = makeTestSettings()
        settings.listenBrainzEnabled = true
        settings.listenBrainzToken = "lb-token"
        let observer = ScrobblingObserver(settings: settings, session: http.session, queue: ScrobbleQueue(fileURL: makeTemporaryDirectory(self).appending(path: "queue.json")))
        let first = Song(videoId: "brainz00003", title: "Restored", artist: "A", durationText: "3:00")
        let second = Song(videoId: "brainz00004", title: "Next", artist: "B", durationText: "3:00")

        observer.playback(didStart: first, durationMs: 180_000, isPlaying: false, previous: nil, previousListened: false, previousPositionMs: 0)
        try await Task.sleep(for: .milliseconds(300))
        let pressedPlayMs = Int64(Date().timeIntervalSince1970 * 1_000)
        observer.playback(didChangePlaying: true, song: first, positionMs: 0, durationMs: 180_000)
        observer.playback(didStart: second, durationMs: 180_000, isPlaying: true, previous: first, previousListened: true, previousPositionMs: 180_000)

        await waitUntil("the finished listen arrives") { http.requests.contains { $0.json["listen_type"] as? String == "single" } }
        let single = try XCTUnwrap(http.requests.first { $0.json["listen_type"] as? String == "single" })
        let metadata = try XCTUnwrap((single.json["payload"] as? [[String: Any]])?.first?["track_metadata"] as? [String: Any])
        let info = try XCTUnwrap(metadata["additional_info"] as? [String: Any])
        let startMs = try XCTUnwrap((info["start_ms"] as? NSNumber)?.int64Value)
        XCTAssertGreaterThanOrEqual(startMs, pressedPlayMs, "started at the play, not 300 ms earlier at the restore")
    }

    func testAFailedFinishedListenIsQueuedAndRetriedWhenConnectivityReturns() async throws {
        let network = FakeNetworkStatusProvider(.offline)
        let http = HTTPRecordingStub { _ in
            network.status.isOnline ? .json(#"{"status":"ok"}"#) : .status(503)
        }
        let settings = makeTestSettings()
        settings.listenBrainzEnabled = true
        settings.listenBrainzToken = "fake-token"
        let file = makeTemporaryDirectory(self).appending(path: "scrobbles.json")
        let queue = ScrobbleQueue(fileURL: file)
        let observer = ScrobblingObserver(settings: settings, session: http.session, network: network, queue: queue)
        let first = Song(videoId: "offline", title: "Offline listen", artist: "Artist", durationText: "3:00")
        let next = Song(videoId: "next", title: "Next", artist: "Artist")
        observer.playback(didStart: first, durationMs: 180_000, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: 0)
        observer.playback(didStart: next, durationMs: 180_000, isPlaying: false, previous: first, previousListened: true, previousPositionMs: 180_000)
        await waitUntil("the failed finished listen is on disk") {
            (try? JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: file)).count) == 1
        }
        network.send(.wifi)
        await waitUntil("connectivity sends and removes the queued listen") {
            (try? JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: file)).isEmpty) == true
        }
        let finished = http.requests.filter { $0.json["listen_type"] as? String == "single" }
        XCTAssertGreaterThanOrEqual(finished.count, 2)
        let retry = try XCTUnwrap(finished.last)
        let metadata = (retry.json["payload"] as? [[String: Any]])?.first?["track_metadata"] as? [String: Any]
        XCTAssertEqual(metadata?["track_name"] as? String, "Offline listen")
        withExtendedLifetime(observer) {}
    }

    func testLaunchRetriesBothServicesFromDiskWithoutPlayback() async throws {
        let file = makeTemporaryDirectory(self).appending(path: "scrobbles.json")
        let queue = ScrobbleQueue(fileURL: file)
        for service in [PendingScrobble.Service.lastFM, .listenBrainz] {
            await queue.enqueue(PendingScrobble(service: service, artist: "Artist", title: "Queued", timestamp: 1_700_000_000))
        }
        let settings = makeTestSettings()
        settings.lastfmEnabled = true
        settings.lastfmScrobbleEnabled = true
        settings.lastfmApiKey = "fake-key"
        settings.lastfmSecret = "fake-secret"
        settings.lastfmSessionKey = "fake-session"
        settings.listenBrainzEnabled = true
        settings.listenBrainzToken = "fake-token"
        let http = scrobblerStub()
        let observer = ScrobblingObserver(settings: settings, session: http.session, queue: ScrobbleQueue(fileURL: file))
        await waitUntil("launch drains the persisted queue") {
            (try? JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: file)).isEmpty) == true
        }
        XCTAssertEqual(http.requests.count, 2)
        XCTAssertEqual(http.requests.first { $0.form["method"] == "track.scrobble" }?.form["timestamp[0]"], "1700000000")
        withExtendedLifetime(observer) {}
    }

    func testChangingCredentialsClearsOnlyThatServicesQueuedListens() async throws {
        let file = makeTemporaryDirectory(self).appending(path: "scrobbles.json")
        let queue = ScrobbleQueue(fileURL: file)
        for service in [PendingScrobble.Service.lastFM, .listenBrainz] {
            await queue.enqueue(PendingScrobble(service: service, artist: "Artist", title: "Old account", timestamp: 1_700_000_000))
        }
        let settings = makeTestSettings()
        settings.lastfmSessionKey = "old-session"
        settings.listenBrainzToken = "old-token"
        settings.lastfmEnabled = false
        settings.listenBrainzEnabled = false
        let http = scrobblerStub()
        let observer = ScrobblingObserver(settings: settings, session: http.session, queue: queue)
        settings.lastfmSessionKey = ""
        await waitUntil("sign-out clears only Last.fm") {
            (try? JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: file)).map(\.service)) == [.listenBrainz]
        }
        settings.listenBrainzToken = "different-account-token"
        await waitUntil("replacing the ListenBrainz token clears its old listens") {
            (try? JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: file)).isEmpty) == true
        }
        XCTAssertTrue(http.requests.isEmpty)
        withExtendedLifetime(observer) {}
    }

    private func scrobblerStub() -> HTTPRecordingStub {
        HTTPRecordingStub { request in
            request.url.host == "api.listenbrainz.org" ? .json(#"{"status":"ok"}"#) : .json(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#)
        }
    }
}
