import BitChordTestSupport
import Foundation
import XCTest
@testable import Integrations

/// The signed-in Spotify library's playlists (ports SpotifyLibrary.kt's `playlists`).
final class SpotifyLibraryTests: XCTestCase {
    private static let host = "api-partner.spotify.com"
    private static let path = "/pathfinder/v2/query"
    private static let tokens = SpotifyLibraryTokens(bearer: "test-bearer", clientToken: "test-client")

    func testParsesPlaylistPageAndSelectsWidestCover() throws {
        let json = """
        {
          "data": {
            "me": {
              "libraryV3": {
                "totalCount": 2,
                "items": [
                  {
                    "item": {
                      "__typename": "PlaylistResponseWrapper",
                      "_uri": "spotify:playlist:pl_1",
                      "data": {
                        "__typename": "Playlist",
                        "name": "Late Night Drive",
                        "ownerV2": { "data": { "name": "Owner" } },
                        "images": {
                          "items": [
                            {
                              "sources": [
                                { "url": "https://img/300.jpg", "width": 300 },
                                { "url": "https://img/640.jpg", "width": 640 },
                                { "url": "https://img/60.jpg", "width": 60 }
                              ]
                            }
                          ]
                        }
                      }
                    }
                  },
                  {
                    "item": {
                      "__typename": "AlbumResponseWrapper",
                      "_uri": "spotify:album:al_1",
                      "data": { "__typename": "Album", "name": "Ignored Album" }
                    }
                  }
                ]
              }
            }
          }
        }
        """.data(using: .utf8)!

        let (items, total, rawCount) = try SpotifyLibrary.parsePlaylistPage(data: json)
        XCTAssertEqual(total, 2)
        XCTAssertEqual(rawCount, 2)
        XCTAssertEqual(items, [
            SpotifyLibraryPlaylist(
                id: "pl_1",
                name: "Late Night Drive",
                owner: "Owner",
                imageUrl: "https://img/640.jpg"
            )
        ])
    }

    func testParsesTrackPageAndLikedPage() throws {
        let playlistJSON = """
        {
          "data": {
            "playlistV2": {
              "content": {
                "totalCount": 1,
                "items": [
                  {
                    "itemV2": {
                      "data": {
                        "name": "Midnight City",
                        "uri": "spotify:track:tr_1",
                        "artists": { "items": [ { "profile": { "name": "M83" } }, { "profile": { "name": "Guest" } } ] },
                        "albumOfTrack": {
                          "name": "Hurry Up",
                          "coverArt": { "sources": [ { "url": "https://img/small.jpg" }, { "url": "https://img/large.jpg" } ] }
                        },
                        "duration": { "totalMilliseconds": 243000 }
                      }
                    }
                  }
                ]
              }
            }
          }
        }
        """.data(using: .utf8)!

        let (playlistTracks, total, raw) = try SpotifyLibrary.parseTrackPage(data: playlistJSON)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertEqual(playlistTracks, [
            SpotifyLibraryTrack(id: "tr_1", title: "Midnight City", artist: "M83, Guest", album: "Hurry Up",
                                durationMs: 243_000, imageUrl: "https://img/large.jpg")
        ])

        let likedJSON = """
        {
          "data": {
            "me": {
              "library": {
                "tracks": {
                  "totalCount": 1,
                  "items": [
                    {
                      "track": {
                        "_uri": "spotify:track:lk_1",
                        "data": {
                          "name": "Starlight",
                          "artists": { "items": [ { "profile": { "name": "Muse" } } ] },
                          "albumOfTrack": {
                            "name": "Black Holes",
                            "coverArt": { "sources": [ { "url": "https://img/muse.jpg" } ] }
                          },
                          "trackDuration": { "totalMilliseconds": 240000 }
                        }
                      }
                    }
                  ]
                }
              }
            }
          }
        }
        """.data(using: .utf8)!

        let (likedTracks, likedTotal, likedRaw) = try SpotifyLibrary.parseLikedPage(data: likedJSON)
        XCTAssertEqual(likedTotal, 1)
        XCTAssertEqual(likedRaw, 1)
        XCTAssertEqual(likedTracks, [
            SpotifyLibraryTrack(id: "lk_1", title: "Starlight", artist: "Muse", album: "Black Holes",
                                durationMs: 240_000, imageUrl: "https://img/muse.jpg")
        ])
    }

    /// Liked Songs is read with `fetchLibraryTracks`; any other playlist with `fetchPlaylist` by its
    /// Spotify URI, a page at a time, with the running list handed over after each page.
    func testTracksAsksLikedSongsOrThePlaylistAndReportsEachPage() async throws {
        let stub = URLProtocolStub()
        stub.register(host: Self.host, path: Self.path, method: "POST") { request in
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let vars = try XCTUnwrap(json["variables"] as? [String: Any])
            let offset = vars["offset"] as? Int ?? 0
            if json["operationName"] as? String == "fetchLibraryTracks" {
                return .json("""
                {"data":{"me":{"library":{"tracks":{"totalCount":1,"items":[{"track":{"_uri":"spotify:track:lk_1","data":{"name":"Liked One"}}}]}}}}}
                """)
            }
            return .json("""
            {"data":{"playlistV2":{"content":{"totalCount":2,"items":[{"itemV2":{"data":{"name":"Song \(offset)","uri":"spotify:track:t\(offset)"}}}]}}}}
            """)
        }
        let library = SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession())
        let pages = PageLog()

        let liked = try await library.tracks(playlistId: SpotifyLibrary.likedID)
        let playlist = try await library.tracks(playlistId: "pl_1") { soFar in await pages.add(soFar.map(\.id)) }

        XCTAssertEqual(liked.map(\.title), ["Liked One"])
        XCTAssertEqual(playlist.map(\.id), ["t0", "t1"])
        let reported = await pages.pages
        XCTAssertEqual(reported, [["t0"], ["t0", "t1"]])
        let bodies = try stub.requests.map { request -> [String: Any] in
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        XCTAssertEqual(bodies.map { $0["operationName"] as? String }, ["fetchLibraryTracks", "fetchPlaylist", "fetchPlaylist"])
        XCTAssertEqual(bodies.dropFirst().map { ($0["variables"] as? [String: Any])?["uri"] as? String },
                       ["spotify:playlist:pl_1", "spotify:playlist:pl_1"])
    }

    /// The page takes the playlist's widest cover and Spotify's header pictures; Liked Songs has
    /// a fixed cover and asks nothing.
    func testArtworkHasTheWidestCoverAndTheHeaderPicturesAndLikedSongsAsksNothing() async throws {
        let stub = URLProtocolStub()
        stub.register(host: Self.host, path: Self.path, response: .json("""
        {"data":{"playlistV2":{"attributes":[{"key":"status","value":"PUBLISHED"},{"key":"header_image_url_desktop","value":"https://img/wide.jpg"},{"key":"image_url","value":"https://img/tall.jpg"}],"images":{"items":[{"sources":[{"url":"https://img/300.jpg","width":300},{"url":"https://img/640.jpg","width":640},{"url":"https://img/60.jpg","width":60}]}]}}}}
        """))
        let library = SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession())

        let liked = try await library.artwork(playlistId: SpotifyLibrary.likedID)
        XCTAssertEqual(liked, SpotifyPlaylistArtwork(cover: SpotifyLibrary.likedCover))
        XCTAssertTrue(stub.requests.isEmpty)

        let artwork = try await library.artwork(playlistId: "pl_1")
        XCTAssertEqual(artwork, SpotifyPlaylistArtwork(cover: "https://img/640.jpg", wide: "https://img/wide.jpg", tall: "https://img/tall.jpg"))
    }

    func testPlaylistsPaginatesAndPrependsLikedSongs() async throws {
        let stub = URLProtocolStub()
        stub.register(host: Self.host, path: Self.path, method: "POST") { request in
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let vars = try XCTUnwrap(json["variables"] as? [String: Any])
            let offset = vars["offset"] as? Int ?? 0
            let (id, name) = offset == 0 ? ("p1", "First") : ("p2", "Second")
            return .json("""
            {"data":{"me":{"libraryV3":{"totalCount":2,"items":[{"item":{"__typename":"PlaylistResponseWrapper","_uri":"spotify:playlist:\(id)","data":{"__typename":"Playlist","name":"\(name)"}}}]}}}}
            """)
        }
        let library = SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession())

        let result = try await library.playlists()

        XCTAssertEqual(result.map(\.id), [SpotifyLibrary.likedID, "p1", "p2"])
        XCTAssertEqual(result.first?.name, "Liked Songs")
        XCTAssertEqual(stub.requests.count, 2)
        for request in stub.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-bearer")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Client-Token"), "test-client")
        }
    }

    func testSignedOutAndRateLimitErrors() async {
        let stub = URLProtocolStub()
        stub.register(host: Self.host, path: Self.path, response: .status(429))

        let signedOut = await playlistsError(SpotifyLibrary(auth: StubAuth(tokensValue: nil), session: stub.makeSession()))
        XCTAssertEqual(signedOut, .signedOut)
        XCTAssertTrue(stub.requests.isEmpty, "no request without tokens")

        let rateLimited = await playlistsError(SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession()))
        XCTAssertEqual(rateLimited, .rateLimited)
    }

    func testUnauthorizedIsSignedOutAndAGraphQLErrorIsSurfaced() async {
        let stub = URLProtocolStub()
        stub.register(host: Self.host, path: Self.path, response: .status(401))
        let unauthorized = await playlistsError(SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession()))
        XCTAssertEqual(unauthorized, .signedOut)

        stub.reset()
        stub.register(host: Self.host, path: Self.path, response: .json(#"{"errors":[{"message":"PersistedQueryNotFound"}]}"#))
        let graphQL = await playlistsError(SpotifyLibrary(auth: StubAuth(tokensValue: Self.tokens), session: stub.makeSession()))
        XCTAssertEqual(graphQL, .graphQLError("PersistedQueryNotFound"))
        XCTAssertEqual(graphQL?.errorDescription, "PersistedQueryNotFound")
    }

    /// The `SpotifyLibraryError` `playlists()` failed with, or nil when it succeeded or failed otherwise.
    private func playlistsError(_ library: SpotifyLibrary) async -> SpotifyLibraryError? {
        do {
            _ = try await library.playlists()
            XCTFail("Expected an error")
            return nil
        } catch {
            return error as? SpotifyLibraryError
        }
    }
}

/// The track ids `tracks(onPage:)` reported, page by page.
private actor PageLog {
    private(set) var pages: [[String]] = []
    func add(_ ids: [String]) { pages.append(ids) }
}

private struct StubAuth: SpotifyLibraryAuth {
    let tokensValue: SpotifyLibraryTokens?
    func tokens() async -> SpotifyLibraryTokens? { tokensValue }
}
