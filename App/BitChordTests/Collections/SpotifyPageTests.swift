import BitChordCore
import Integrations
import SwiftUI
import XCTest
@testable import BitChord

/// A Spotify playlist opened as a playlist page (MainViewModel.kt's `openSpotifyPage`): Spotify's
/// rows at once, each swapped for its YouTube Music song as it is matched.
@MainActor
final class SpotifyPageTests: XCTestCase {
    private let pageId = SpotifyPage.prefix + "pl_1"
    private var seed: BrowseItem {
        BrowseItem(browseId: pageId, title: "Road Trip", subtitle: "Owner", thumbnailUrl: "https://img/thumb.jpg", type: .playlist)
    }

    private func track(_ id: String, _ title: String, _ artist: String, ms: Int = 200_000, album: String? = nil,
                       cover: String? = "https://img/\(UUID().uuidString).jpg") -> SpotifyLibraryTrack {
        SpotifyLibraryTrack(id: id, title: title, artist: artist, album: album, durationMs: ms, imageUrl: cover)
    }

    private func rows(_ store: CollectionsStore) -> [Song] { store.page(pageId)?.songs.value ?? [] }

    func testRowsShowWithSpotifysTitlesBeforeAnySearchAnswers() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "One", "A"), track("t2", "Two", "B")], [track("t3", "Three", "C")]]
        service.holdSearches = true
        let entered = expectation(description: "a search started")
        service.searchEntered = entered

        let open = Task { await store.openPage(pageId, seed: seed, type: .playlist) }
        await fulfillment(of: [entered], timeout: 5)

        XCTAssertEqual(rows(store).map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(rows(store).map(\.durationText), ["3:20", "3:20", "3:20"])
        XCTAssertTrue(rows(store).allSatisfy(\.isSpotifyPending))
        service.releaseSearches()
        await open.value
    }

    func testATrackIsMatchedOnItsLengthNotTheSearchsFirstSong() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "Nightcall", "Kavinsky", ms: 258_000, album: "OutRun", cover: "https://img/outrun.jpg")]]
        service.spotifyArtworks["pl_1"] = SpotifyPlaylistArtwork(cover: "https://img/full.jpg", wide: "https://img/wide.jpg", tall: "https://img/tall.jpg")
        let loop = CollectionsFixtures.song("loop", "Nightcall", artist: "Kavinsky", duration: "1:02:00")
        let real = CollectionsFixtures.song("real", "Nightcall", artist: "Kavinsky", duration: "4:17")
        service.searchResults["Nightcall Kavinsky"] = [loop, real]

        await store.openPage(pageId, seed: seed, type: .playlist)

        XCTAssertEqual(rows(store).map(\.videoId), ["real"])
        XCTAssertEqual(rows(store).first?.thumbnailUrl, "https://img/outrun.jpg", "a match with no cover takes the Spotify track's")
        await waitUntil("the full-size cover replaces the list's thumbnail") { store.page(self.pageId)?.thumbnailUrl == "https://img/full.jpg" }
        XCTAssertEqual(store.page(pageId)?.headerArtwork(wide: true), "https://img/wide.jpg")
        XCTAssertEqual(store.page(pageId)?.headerArtwork(wide: false), "https://img/tall.jpg")
    }

    func testAPlaylistWithNoHeaderPictureDrawsItsCover() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "One", "A")]]
        service.spotifyArtworks["pl_1"] = SpotifyPlaylistArtwork(cover: "https://img/full.jpg")

        await store.openPage(pageId, seed: seed, type: .playlist)

        await waitUntil("the cover is in") { store.page(self.pageId)?.headerArtwork(wide: true) == "https://img/full.jpg" }
        XCTAssertEqual(store.page(pageId)?.headerArtwork(wide: false), "https://img/full.jpg")
    }

    func testATrackTheSearchCannotFindStaysAsAMissingRowAndTheOthersResolve() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "Nowhere", "Nobody"), track("t2", "Digital Love", "Daft Punk", ms: 301_000)]]
        service.searchResults["Digital Love Daft Punk"] = [CollectionsFixtures.song("v3", "Digital Love", duration: "5:01")]

        await store.openPage(pageId, seed: seed, type: .playlist)

        XCTAssertTrue(rows(store)[0].isSpotifyMissing)
        XCTAssertEqual(rows(store)[0].title, "Nowhere")
        XCTAssertEqual(rows(store)[1].videoId, "v3")
    }

    func testReopeningWhileMatchingKeepsOnlyTheNewRunsRows() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "Digital Love", "Daft Punk", ms: 301_000)]]
        service.searchResults["Digital Love Daft Punk"] = [CollectionsFixtures.song("old", "Digital Love", duration: "5:01")]
        service.holdSearches = true
        let entered = expectation(description: "the first run's search started")
        service.searchEntered = entered
        let first = Task { await store.openPage(pageId, seed: seed, type: .playlist) }
        await fulfillment(of: [entered], timeout: 5)

        service.holdSearches = false
        service.searchResults["Digital Love Daft Punk"] = [CollectionsFixtures.song("new", "Digital Love", duration: "5:01")]
        await store.openPage(pageId, seed: seed, type: .playlist)
        service.releaseSearches()
        await first.value

        XCTAssertEqual(rows(store).map(\.videoId), ["new"])
    }

    /// Pending rows spin only while the page is being matched: not after it is left, and again once
    /// it is shown again.
    func testLeavingThePageStopsMatchingAndComingBackResumesIt() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "Digital Love", "Daft Punk", ms: 301_000)]]
        service.searchResults["Digital Love Daft Punk"] = [CollectionsFixtures.song("v3", "Digital Love", duration: "5:01")]
        service.holdSearches = true
        let entered = expectation(description: "a search started")
        service.searchEntered = entered
        let open = Task { await store.openPage(pageId, seed: seed, type: .playlist) }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertTrue(store.isMatchingSpotifyPage(pageId))

        open.cancel()
        service.releaseSearches()
        await open.value
        XCTAssertFalse(store.isMatchingSpotifyPage(pageId))
        XCTAssertEqual(rows(store).map(\.isSpotifyPending), [true], "a row left unmatched waits for the page to come back")

        service.holdSearches = true
        let resumed = expectation(description: "the search started again")
        service.searchEntered = resumed
        let back = Task { await store.resumeSpotifyPage(pageId) }
        await fulfillment(of: [resumed], timeout: 5)
        XCTAssertTrue(store.isMatchingSpotifyPage(pageId))

        service.releaseSearches()
        await back.value
        XCTAssertEqual(rows(store).map(\.videoId), ["v3"])
        XCTAssertFalse(store.isMatchingSpotifyPage(pageId))
    }

    func testAnEmptyPlaylistOrAFailedReadSaysSo() async {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = []
        await store.openPage(pageId, seed: seed, type: .playlist)
        XCTAssertEqual(store.page(pageId)?.songs.errorMessage, "This playlist has no tracks")

        service.spotifyFailure = SpotifyLibraryError.rateLimited
        await store.openPage(pageId, seed: seed, type: .playlist)
        XCTAssertEqual(store.page(pageId)?.songs.errorMessage, SpotifyLibraryError.rateLimited.errorDescription)
        XCTAssertTrue(service.searches.isEmpty)
    }

    /// The page's Import makes a YouTube Music playlist from the tracks the page already read.
    func testImportUsesThePagesTracksWithoutAskingSpotifyAgain() async throws {
        let (store, service) = makeCollectionsStore()
        service.spotifyPages["pl_1"] = [[track("t1", "Digital Love", "Daft Punk", ms: 301_000), track("t2", "Nowhere", "Nobody")]]
        service.searchResults["Digital Love Daft Punk"] = [CollectionsFixtures.song("v3", "Digital Love", duration: "5:01")]
        await store.openPage(pageId, seed: seed, type: .playlist)

        let playlist = try XCTUnwrap(store.spotifyPlaylist(pageId))
        XCTAssertEqual(playlist, SpotifyPlaylistImporter.Playlist(name: "Road Trip", tracks: [
            .init(title: "Digital Love", artist: "Daft Punk"), .init(title: "Nowhere", artist: "Nobody"),
        ]))
        var opened: BrowseItem?
        let missed = try await SpotifyImport.run(playlist, privacy: .private, store: store,
                                                 search: { [service] query in try await service.searchSongs(query) },
                                                 progress: { _, _ in }, open: { opened = $0 })

        XCTAssertEqual(service.createdPlaylists.map(\.title), ["Road Trip"])
        XCTAssertEqual(service.createdPlaylists.first?.videoIds, ["v3"])
        XCTAssertEqual(missed, [.init(title: "Nowhere", artist: "Nobody")])
        XCTAssertNotNil(opened)
        XCTAssertEqual(service.calls.filter { $0.hasPrefix("spotifyTracks:") }, ["spotifyTracks:pl_1"], "Spotify is read once, by the page")
    }

    func testUnresolvedRowsOfferNoMenuOrQueueAndOnlyARowBeingMatchedSpins() async throws {
        let (model, _, _) = makeCollectionsTestModel(self)
        let pending = SpotifyPage.pendingSong(track("t1", "Nightcall", "Kavinsky", ms: 258_000, cover: nil))
        let stopped = SpotifyPage.pendingSong(track("t3", "Sunset", "Kavinsky", cover: nil))
        let missing = SpotifyPage.missingSong(track("t2", "Nowhere", "Nobody", cover: nil))
        let resolved = CollectionsFixtures.song("v3", "Digital Love", duration: "5:01")
        let controller = await host(VStack {
            CollectionsSongRow(song: pending, isCurrent: false, onTap: {}, onMore: {})
            CollectionsSongRow(song: stopped, isCurrent: false, matching: false, onTap: {}, onMore: {})
            CollectionsSongRow(song: missing, isCurrent: false, onTap: {}, onMore: {})
            CollectionsSongRow(song: resolved, isCurrent: false, onTap: {}, onMore: {})
        }, model: model, inScene: true)

        func actions(_ song: Song) throws -> [String] {
            let row = try XCTUnwrap(controller.view.element(labelled: DetailText.songRowLabel(song)), song.title)
            return (row.accessibilityCustomActions ?? []).map(\.name)
        }
        XCTAssertTrue(try actions(resolved).contains(L10n.more), "a playable row keeps its menu")
        XCTAssertEqual(try actions(pending), [])
        XCTAssertEqual(try actions(stopped), [])
        XCTAssertEqual(try actions(missing), [])
        XCTAssertEqual(controller.view.subviews(of: UIActivityIndicatorView.self).count, 1, "only the row being matched spins")
    }
}

private extension UIView {
    /// The accessibility element VoiceOver reads as `label`.
    func element(labelled label: String) -> NSObject? {
        func walk(_ element: Any) -> NSObject? {
            if let object = element as? NSObject {
                if object.accessibilityLabel == label { return object }
                for child in object.accessibilityElements ?? [] {
                    if let found = walk(child) { return found }
                }
            }
            if let view = element as? UIView {
                for sub in view.subviews {
                    if let found = walk(sub) { return found }
                }
            }
            return nil
        }
        return walk(self)
    }

    func subviews<T: UIView>(of type: T.Type) -> [T] {
        subviews.flatMap { view -> [T] in
            if let match = view as? T { return [match] }
            return view.subviews(of: type)
        }
    }
}
