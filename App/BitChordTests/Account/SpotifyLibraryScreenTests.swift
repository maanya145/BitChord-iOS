import BitChordCore
import Integrations
import XCTest
@testable import BitChord

/// The ways in to the Spotify screen and out of it (ports LibraryPhoneParts.kt's Spotify link and
/// MainActivity's `onOpenPlaylist`).
@MainActor
final class SpotifyLibraryScreenTests: XCTestCase {
    /// Android's Library shows a Spotify link only while connected, as a link under Replay rather
    /// than a card on the On device shelf, and it opens the Spotify screen.
    func testTheLibrarySpotifyLinkShowsOnlyWhileConnectedAndOpensTheSpotifyScreen() throws {
        let settings = makeAccountTestSettings()
        XCTAssertNil(LibraryShelves.spotifyLink(settings: settings))
        let shelfSignedOut = LibraryShelves.onDevice(settings: settings, downloadedPlaylists: []).items.map(\.browseId)

        settings.spotifySpdcToken = "test-cookie"
        let link = try XCTUnwrap(LibraryShelves.spotifyLink(settings: settings))
        XCTAssertEqual(link.title, L10n.spotify)
        XCTAssertEqual(AppRoute.browse(try XCTUnwrap(link.browseId)), .spotify)
        XCTAssertEqual(LibraryShelves.onDevice(settings: settings, downloadedPlaylists: []).items.map(\.browseId), shelfSignedOut,
                       "the On device shelf keeps its cards")
    }

    /// A row opens its playlist page under the Spotify prefix, seeded with its name, owner and
    /// cover; Liked Songs has no owner and is billed as Spotify's.
    func testAPlaylistRowOpensItsSpotifyPlaylistPage() {
        let mix = SpotifyLibraryPlaylist(id: "pl_1", name: "Late Night Drive", owner: "Owner", imageUrl: "https://img/640.jpg")
        XCTAssertEqual(SpotifyLibraryScreen.route(for: mix), .playlist(
            browseId: "spotify:playlist:pl_1",
            seed: BrowseItem(browseId: "spotify:playlist:pl_1", title: "Late Night Drive", subtitle: "Owner",
                             thumbnailUrl: "https://img/640.jpg", type: .playlist)))

        let liked = SpotifyLibraryPlaylist(id: SpotifyLibrary.likedID, name: "Liked Songs", owner: nil, imageUrl: SpotifyLibrary.likedCover)
        guard case .playlist(let browseId, let seed) = SpotifyLibraryScreen.route(for: liked) else {
            return XCTFail("Liked Songs should open a playlist page")
        }
        XCTAssertEqual(browseId, "spotify:playlist:liked")
        XCTAssertEqual(seed?.subtitle, L10n.spotify)
    }
}
