import BitChordTestSupport
import XCTest
@testable import Integrations

final class SpotifyPlaylistImporterTests: XCTestCase {
    /// Made up: 22 base-62 characters, the shape of a real playlist id.
    private let id = "0FakePlaylist000000001"

    func testParsesPlaylistIDFromWebAndURILinks() {
        XCTAssertEqual(SpotifyPlaylistImporter.parsePlaylistID(from: "https://open.spotify.com/playlist/\(id)?si=abc123"), id)
        XCTAssertEqual(SpotifyPlaylistImporter.parsePlaylistID(from: "spotify:playlist:\(id)"), id)
        XCTAssertNil(SpotifyPlaylistImporter.parsePlaylistID(from: "https://example.com/playlist/\(id)"))
        XCTAssertNil(SpotifyPlaylistImporter.parsePlaylistID(from: "not a link"))
    }

    func testRefusesLookalikeHostsShortIdsAndOtherSchemes() {
        XCTAssertNil(SpotifyPlaylistImporter.parsePlaylistID(from: "https://notspotify.com/playlist/\(id)"))
        XCTAssertNil(SpotifyPlaylistImporter.parsePlaylistID(from: "https://open.spotify.com/playlist/\(id.dropLast())"))
        XCTAssertNil(SpotifyPlaylistImporter.parsePlaylistID(from: "ftp://open.spotify.com/playlist/\(id)"))
    }

    func testParsesEmbedHTMLNextDataTracks() throws {
        let playlist = try SpotifyPlaylistImporter.parseEmbedHTML(page(#"{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Late Night Drive","trackList":[{"title":"Midnight City","subtitle":"M83"},{"title":"Nightcall","subtitle":"Kavinsky"}]}}}}}}"#))
        XCTAssertEqual(playlist.name, "Late Night Drive")
        XCTAssertEqual(playlist.tracks.count, 2)
        XCTAssertEqual(playlist.tracks.first?.title, "Midnight City")
        XCTAssertEqual(playlist.tracks.first?.artist, "M83")
        XCTAssertEqual(playlist.tracks.first?.searchQuery, "Midnight City M83")
    }

    /// Android's other shape of the embed page: the entity straight under pageProps, named by
    /// `title`, its songs under `tracks` with `name` and an `artists` list.
    func testFetchReadsTheEntityFallbacksThroughTheEmbedPage() async throws {
        let stub = URLProtocolStub()
        stub.register(host: "open.spotify.com", path: "/embed/playlist/\(id)", response: .text(page(
            #"{"props":{"pageProps":{"entity":{"title":"Made Up Mix","tracks":[{"name":"First Song","artists":[{"name":"Artist A"},{"name":"Artist B"}]},{"name":"Second Song","artists":[]}]}}}}"#
        )))

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist, .init(name: "Made Up Mix", tracks: [
            .init(title: "First Song", artist: "Artist A, Artist B"),
            .init(title: "Second Song", artist: ""),
        ]))
    }

    func testFetchOfARefusedPageThrows() async {
        let stub = URLProtocolStub()
        stub.register(host: "open.spotify.com", response: .status(404))
        do {
            _ = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())
            XCTFail("a 404 must not read as a playlist")
        } catch {
            XCTAssertEqual(error as? SpotifyPlaylistImporter.ImportError, .networkFailed)
        }
    }

    func testAnEmptyListThrowsEmptyPlaylist() {
        let html = page(#"{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Nothing Here","trackList":[]}}}}}}"#)
        XCTAssertThrowsError(try SpotifyPlaylistImporter.parseEmbedHTML(html)) {
            XCTAssertEqual($0 as? SpotifyPlaylistImporter.ImportError, .emptyPlaylist)
        }
    }

    func testAPageWithoutNextDataThrows() {
        XCTAssertThrowsError(try SpotifyPlaylistImporter.parseEmbedHTML("<html><body>Private playlist</body></html>"))
    }

    func testALongPlaylistIsReadToTheEndWithTheEmbedToken() async throws {
        let stub = longPlaylistStub(total: 237)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.map(\.title), (1...237).map { "Song \($0)" })
        XCTAssertEqual(playlist.tracks.last, .init(title: "Song 237", artist: "Artist A, Artist B"))
        let pages = stub.requests(toPath: "/pathfinder/v1/query")
        XCTAssertEqual(pages.map(Self.offset(of:)), [100, 200])
        XCTAssertEqual(pages.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(pages.first?.value(forHTTPHeaderField: "App-platform"), "WebPlayer")
        XCTAssertEqual(pages.first?.value(forHTTPHeaderField: "User-Agent"), stub.requests.first?.value(forHTTPHeaderField: "User-Agent"))
    }

    func testARefusedFirstPageKeepsTheEmbedTracks() async throws {
        let stub = longPlaylistStub(total: 237, refusedOffset: 100)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.count, 100)
    }

    /// As on Android, a failure part-way through drops the pages already read.
    func testARefusedLaterPageKeepsOnlyTheEmbedTracks() async throws {
        let stub = longPlaylistStub(total: 237, refusedOffset: 200)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.map(\.title), (1...100).map { "Song \($0)" })
    }

    func testAnEmbedPageWithoutATokenAsksForNoMore() async throws {
        let stub = longPlaylistStub(total: 237, token: nil)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.count, 100)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testAnEmbedPageUnderItsLimitAsksForNoMore() async throws {
        let stub = longPlaylistStub(total: 99)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.count, 99)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testANamelessEntryInTheEmbedDoesNotCutThePlaylistShort() async throws {
        let stub = longPlaylistStub(total: 237, nameless: 40)

        let playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: id, session: stub.makeSession())

        XCTAssertEqual(playlist.tracks.map(\.title), (1...237).filter { $0 != 40 }.map { "Song \($0)" })
    }

    /// A playlist of `total` songs: the embed page lists up to 100, the web player's query the rest.
    private func longPlaylistStub(total: Int, token: String? = "test-token", refusedOffset: Int? = nil,
                                  nameless: Int? = nil) -> URLProtocolStub {
        let stub = URLProtocolStub()
        let listed = (1...min(total, 100)).map { #"{"title":"\#($0 == nameless ? "" : "Song \($0)")","subtitle":"Artist"}"# }.joined(separator: ",")
        let settings = token.map { #","settings":{"session":{"accessToken":"\#($0)"}}"# } ?? ""
        stub.register(host: "open.spotify.com", response: .text(page(
            #"{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Long","trackList":[\#(listed)]}}\#(settings)}}}}"#
        )))
        stub.register(host: "api-partner.spotify.com") { request in
            let start = Self.offset(of: request)
            if start == refusedOffset { return .status(401) }
            let items = (start..<min(start + 100, total)).map {
                #"{"itemV2":{"data":{"name":"Song \#($0 + 1)","artists":{"items":[{"profile":{"name":"Artist A"}},{"profile":{"name":"Artist B"}}]}}}}"#
            }.joined(separator: ",")
            return .json(#"{"data":{"playlistV2":{"content":{"totalCount":\#(total),"items":[\#(items)]}}}}"#)
        }
        return stub
    }

    private static func offset(of request: URLRequest) -> Int {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        let variables = items?.first { $0.name == "variables" }?.value ?? ""
        let object = try? JSONSerialization.jsonObject(with: Data(variables.utf8)) as? [String: Any]
        return object?["offset"] as? Int ?? -1
    }

    private func page(_ json: String) -> String {
        #"<html><head><script id="__NEXT_DATA__" type="application/json">"# + json + "</script></head></html>"
    }
}
