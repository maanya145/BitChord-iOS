import BitChordCore
import Replay
import XCTest
@testable import BitChord

/// What the app does around Replay's numbers so they fill in: the album a track belongs to, and each
/// artist's picture, page and genres (Android's ListeningRecorder `enriched` and ArtistFacts worker).
@MainActor
final class ReplayEnrichmentTests: XCTestCase {
    private let id = "abcdefghijk"

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        var all: [String] { lock.withLock { ids } }
    }

    private func bareSong(_ videoId: String? = nil, artist: String = "Some Band") -> Song {
        Song(videoId: videoId ?? id, title: "Title", artist: artist)
    }

    private func make(
        genres: Bool = true,
        calls: Calls = Calls(),
        links: Song? = nil,
        card: ReplayArtistCard? = nil,
        tags: [String] = []
    ) -> (ReplayEnrichment, ReplayListeningStats, ReplayArtistFacts) {
        let facts = ReplayArtistFacts(store: JSONFileStore(directory: makeTemporaryDirectory(self)), genresEnabled: genres)
        let stats = ReplayListeningStats(store: JSONFileStore(directory: makeTemporaryDirectory(self)), facts: facts)
        let enrichment = ReplayEnrichment(
            stats: stats, facts: facts, spacing: .zero,
            trackLinks: { videoId in
                calls.add(videoId)
                guard let links else { throw URLError(.notConnectedToInternet) }
                return links
            },
            searchArtist: { _ in card },
            genres: { _ in tags }
        )
        return (enrichment, stats, facts)
    }

    func testATrackQueuedWithoutAnAlbumCountsTowardTheAlbumChartOnceItsLinksAreFound() async {
        var found = bareSong()
        found.albumName = "Late Album"
        found.albumId = "MPREb_late"
        found.artistId = "UCband"
        found.thumbnailUrl = "https://example.test/sleeve.jpg"
        let calls = Calls()
        let (enrichment, stats, _) = make(calls: calls, links: found)
        let song = bareSong()
        // Minutes banked before the answer lands.
        stats.record(song, playedMs: 100_000, countsAsPlay: false)
        XCTAssertTrue(stats.summary(for: .allTime).albums.isEmpty)

        XCTAssertEqual(enrichment.enriched(song), song, "the sample isn't held back for the lookup")
        await waitUntil("the album is credited") { stats.summary(for: .allTime).albums.first?.title == "Late Album" }
        XCTAssertEqual(stats.summary(for: .allTime).albums.first?.ms, 100_000)

        // Later samples carry what was found, so their minutes land on the album too.
        let later = enrichment.enriched(song)
        XCTAssertEqual(later.albumName, "Late Album")
        XCTAssertEqual(later.artistId, "UCband")
        XCTAssertEqual(later.thumbnailUrl, "https://example.test/sleeve.jpg")
        _ = enrichment.enriched(song)
        XCTAssertEqual(calls.all, [id], "a track is asked about once")
    }

    private func makeFailingOnce(calls: Calls, found: Song, retryGap: Duration) -> ReplayEnrichment {
        let facts = ReplayArtistFacts(store: JSONFileStore(directory: makeTemporaryDirectory(self)), genresEnabled: false)
        let stats = ReplayListeningStats(store: JSONFileStore(directory: makeTemporaryDirectory(self)), facts: facts)
        return ReplayEnrichment(
            stats: stats, facts: facts, spacing: .zero, retryGap: retryGap,
            trackLinks: { videoId in
                calls.add(videoId)
                if calls.all.count == 1 { throw URLError(.notConnectedToInternet) }
                return found
            },
            searchArtist: { _ in nil },
            genres: { _ in [] }
        )
    }

    /// A lookup that failed is asked again later, not remembered as asked for good.
    func testAFailedLookupIsRetriedLater() async {
        var found = bareSong()
        found.albumName = "Late Album"
        let calls = Calls()
        let enrichment = makeFailingOnce(calls: calls, found: found, retryGap: .zero)
        _ = enrichment.enriched(bareSong())
        await waitUntil("the first lookup is made") { !calls.all.isEmpty }
        // Each call after the failure lands asks again, until an answer is kept.
        await waitUntil("the second ask finds the album") { enrichment.enriched(self.bareSong()).albumName == "Late Album" }
        XCTAssertEqual(calls.all, [id, id])
    }

    /// The retry waits out its gap: samples arrive every few seconds, and an offline device must
    /// not make a request per sample.
    func testAFailedLookupWaitsOutItsGapBeforeAskingAgain() async {
        let calls = Calls()
        let enrichment = makeFailingOnce(calls: calls, found: bareSong(), retryGap: .seconds(60))
        _ = enrichment.enriched(bareSong())
        await waitUntil("the first lookup is made") { !calls.all.isEmpty }
        try? await Task.sleep(for: .milliseconds(100))      // the failure lands and arms the gap
        for _ in 0..<5 { _ = enrichment.enriched(bareSong()) }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(calls.all, [id])
    }

    func testOnlyTracksYouTubeCanAnswerForAreLookedUp() async {
        let calls = Calls()
        let (enrichment, _, _) = make(calls: calls, links: bareSong())
        var file = bareSong()
        file.localUri = "file:///Music/a.m4a"
        _ = enrichment.enriched(file)
        _ = enrichment.enriched(bareSong("add-on-track"))
        var complete = bareSong()
        complete.albumName = "Known"
        complete.artistId = "UCknown"
        _ = enrichment.enriched(complete)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(calls.all, [])
    }

    func testAnArtistsPicturePageAndGenresFillInOffTheQueue() async {
        let card = ReplayArtistCard(title: "some band", imageUrl: "https://example.test/face.jpg", browseId: "UCband")
        let (enrichment, stats, facts) = make(card: card, tags: ["Shoegaze", "seen live"])
        var song = bareSong()
        song.artistId = nil
        stats.record(song, playedMs: 60_000, countsAsPlay: true)
        XCTAssertEqual(facts.pendingArtists, ["Some Band"], "playing queues the artist")

        enrichment.drainArtistsIfNeeded()
        await waitUntil("the artist is looked up") { facts.replayBrowseId(for: "Some Band") != nil && !facts.replayGenres(for: "Some Band").isEmpty }

        let summary = stats.summary(for: .allTime)
        XCTAssertEqual(summary.artists.first?.artworkUrl, "https://example.test/face.jpg")
        XCTAssertEqual(summary.artists.first?.browseId, "UCband")
        XCTAssertEqual(summary.genres.map(\.title), ["Shoegaze"], "only real genres count")
    }

    func testOpeningTheReplayLooksUpTheArtistsOnIt() async {
        let (enrichment, stats, facts) = make(card: ReplayArtistCard(title: "Some Band", imageUrl: "https://example.test/face.jpg", browseId: "UCband"))
        stats.record(bareSong(), playedMs: 60_000, countsAsPlay: true)
        let source = LiveReplayDataSource(stats: stats, onSummary: { enrichment.drainArtistsIfNeeded() })
        _ = await source.summary(for: .allTime)
        await waitUntil("the artist is looked up") { facts.replayBrowseId(for: "Some Band") == "UCband" }
    }

    func testGenresAreNotAskedForWhileTheyAreOff() async {
        let (enrichment, stats, facts) = make(genres: false, tags: ["Shoegaze"])
        stats.record(bareSong(), playedMs: 60_000, countsAsPlay: true)
        enrichment.drainArtistsIfNeeded()
        await waitUntil("the queue is drained") { facts.pendingArtists.isEmpty && facts.replayFactsRevision > 0 }
        XCTAssertEqual(facts.replayGenres(for: "Some Band"), [])
        facts.genresEnabled = true
        XCTAssertEqual(facts.replayGenres(for: "Some Band"), [], "nothing was stored while off")
    }

    // MARK: MusicBrainz (ports ArtistGenresTest)

    private func mbArtist(_ name: String, tags: [(String, Int)], aliases: [String] = []) -> String {
        let tagList = tags.map { "{\"name\":\"\($0.0)\",\"count\":\($0.1)}" }.joined(separator: ",")
        let aliasList = aliases.map { "{\"name\":\"\($0)\"}" }.joined(separator: ",")
        return "{\"name\":\"\(name)\",\"sort-name\":\"\(name)\",\"aliases\":[\(aliasList)],\"tags\":[\(tagList)]}"
    }

    private func mbSearch(_ artists: [String]) -> String {
        "{\"artists\":[" + artists.joined(separator: ",") + "]}"
    }

    private func mbFacts(answer: String, artist: String) -> ReplayArtistFacts {
        let facts = ReplayArtistFacts(store: JSONFileStore(directory: makeTemporaryDirectory(self)), genresEnabled: true)
        facts.tagProvider = { _ in MusicBrainzArtistGenres.tagNames(in: Data(answer.utf8), artist: artist) }
        return facts
    }

    /// Most voted first, non-genres dropped, at most two kept (Android's `most voted genres
    /// first, non-genres dropped`).
    func testAMusicBrainzAnswerGivesTheMostVotedGenresFirst() async throws {
        let body = mbSearch([mbArtist("Radiohead", tags: [("british", 40), ("rock", 10), ("alternative rock", 30), ("seen live", 50)])])
        XCTAssertEqual(MusicBrainzArtistGenres.tagNames(in: Data(body.utf8), artist: "radiohead"),
                       ["seen live", "british", "alternative rock", "rock"])
        let facts = mbFacts(answer: body, artist: "radiohead")
        facts.noticed("Radiohead")
        await facts.resolvePending()
        XCTAssertEqual(facts.replayGenres(for: "Radiohead"), ["Alternative Rock", "Rock"])
    }

    /// Somebody else with a similar name is not used.
    func testSomebodyElseWithASimilarNameIsNotUsed() {
        let body = mbSearch([mbArtist("Radiohead Tribute Band", tags: [("rock", 5)])])
        XCTAssertTrue(MusicBrainzArtistGenres.tagNames(in: Data(body.utf8), artist: "Radiohead").isEmpty)
    }

    /// An alias is the same artist.
    func testAnAliasIsTheSameArtist() async throws {
        let body = mbSearch([mbArtist("Ye", tags: [("hip hop", 9)], aliases: ["Kanye West"])])
        XCTAssertEqual(MusicBrainzArtistGenres.tagNames(in: Data(body.utf8), artist: "Kanye West"), ["hip hop"])
        let facts = mbFacts(answer: body, artist: "Kanye West")
        facts.noticed("Kanye West")
        await facts.resolvePending()
        XCTAssertEqual(facts.replayGenres(for: "Kanye West"), ["Hip-Hop"])
    }

    /// Nothing usable in the response gives nothing.
    func testNothingUsableInTheResponseGivesNothing() {
        XCTAssertTrue(MusicBrainzArtistGenres.tagNames(in: Data(#"{"artists":[]}"#.utf8), artist: "x").isEmpty)
        XCTAssertTrue(MusicBrainzArtistGenres.tagNames(in: Data("not json".utf8), artist: "x").isEmpty)
    }

    /// Quotes in a name can't break out of the phrase.
    func testQuotesInANameCannotBreakOutOfThePhrase() throws {
        XCTAssertEqual(MusicBrainzArtistGenres.query(for: " The \"Band\" "), "artist:\"The \\\"Band\\\"\"")
        let url = try XCTUnwrap(MusicBrainzArtistGenres.url(for: "Slowdive"))
        XCTAssertEqual(url.absoluteString, "https://musicbrainz.org/ws/2/artist/?fmt=json&limit=5&query=artist%3A%22Slowdive%22")
    }

    /// What a genre search sends — only the artist's name, in a quoted phrase, with Android's
    /// User-Agent — and that a non-200 is a failure, not an empty answer.
    func testAGenreSearchSendsOnlyTheNameAndFailsOnANon200() async throws {
        let body = mbSearch([mbArtist("Slowdive", tags: [("shoegaze", 12)])])
        let http = HTTPRecordingStub { _ in .json(body) }
        let tags = await MusicBrainzArtistGenres.fetch(artist: "Slowdive", version: "1.3", session: http.session)
        XCTAssertEqual(tags, ["shoegaze"])
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url.host, "musicbrainz.org")
        let items = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Set(items.map(\.name)), ["fmt", "limit", "query"], "only the artist's name is sent")
        XCTAssertEqual(items.first { $0.name == "limit" }?.value, "5")
        XCTAssertEqual(items.first { $0.name == "query" }?.value, "artist:\"Slowdive\"")
        XCTAssertEqual(request.headers["user-agent"], "BitChord/1.3 ( https://github.com/kushagrasinghx/BitChord )")

        let failing = HTTPRecordingStub { _ in .status(503) }
        let none = await MusicBrainzArtistGenres.fetch(artist: "Slowdive", version: "1.3", session: failing.session)
        XCTAssertNil(none, "a 503 is MusicBrainz shedding load, not an answer")
    }

    func testTheAppWiresTheArtistLookupsAndTheRecorderIntoTheFacts() {
        let app = makeAppModel(self)
        _ = app.replayEnrichment
        XCTAssertNotNil(app.replayFacts.cardProvider, "artist search is connected")
        XCTAssertNotNil(app.replayFacts.tagProvider, "the genre search is connected")
    }
}
