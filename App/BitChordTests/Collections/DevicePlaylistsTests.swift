import BitChordCore
import XCTest
@testable import BitChord

/// Playlists kept on this device (Android's LocalPlaylistStore): saved and read back across a
/// relaunch, a damaged file set aside rather than lost, and their page and card read from here
/// without asking YouTube.
@MainActor
final class DevicePlaylistsTests: XCTestCase {
    private func song(_ id: String, cover: String? = nil) -> Song {
        Song(videoId: id, title: "Title \(id)", artist: "Artist \(id)", thumbnailUrl: cover)
    }

    // MARK: The store

    func testSavesComeBackNewestFirstAndSurviveARelaunch() throws {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        let store = DevicePlaylistStore(files: folder)
        let first = store.save(title: "Morning", songs: [song("m1", cover: "https://img/m1"), song("m2")])
        let second = store.save(title: "Evening", songs: [song("e1"), song("e1")])

        XCTAssertEqual(store.playlists.map(\.title), ["Evening", "Morning"])
        XCTAssertNotEqual(first.id, second.id, "two saves in one millisecond still get their own ids")
        for playlist in store.playlists {
            XCTAssertTrue(playlist.browseId.hasPrefix(LocalBrowseID.devicePlaylistPrefix), playlist.browseId)
        }

        let relaunched = DevicePlaylistStore(files: folder)
        XCTAssertEqual(relaunched.playlists.map(\.title), ["Evening", "Morning"])
        let morning = try XCTUnwrap(relaunched.playlist(first.browseId))
        XCTAssertEqual(morning.songs.map(\.videoId), ["m1", "m2"])
        XCTAssertEqual(morning.songs.map(\.title), ["Title m1", "Title m2"])
        XCTAssertEqual(morning.songs.map(\.artist), ["Artist m1", "Artist m2"])
        XCTAssertEqual(morning.songs.map(\.thumbnailUrl), ["https://img/m1", nil])
        XCTAssertEqual(relaunched.playlist(second.browseId)?.songs.map(\.videoId), ["e1", "e1"])
    }

    func testAFileThatWillNotDecodeIsSetAsideAndKept() throws {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        try FileManager.default.createDirectory(at: folder.directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.url(for: "playlists.json"))

        let store = DevicePlaylistStore(files: folder)
        XCTAssertTrue(store.playlists.isEmpty)
        let corrupt = folder.url(for: "playlists.json.corrupt")
        XCTAssertEqual(try Data(contentsOf: corrupt), Data("not json".utf8))

        store.save(title: "Fresh", songs: [song("f1")])
        XCTAssertEqual(try Data(contentsOf: corrupt), Data("not json".utf8), "the next save leaves the damaged copy alone")
        XCTAssertEqual(DevicePlaylistStore(files: folder).playlists.map(\.title), ["Fresh"])
    }

    func testASecondDamagedFileIsSetAsideBesideTheFirst() throws {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        try FileManager.default.createDirectory(at: folder.directory, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: folder.url(for: "playlists.json.corrupt"))
        try Data("second".utf8).write(to: folder.url(for: "playlists.json"))

        DevicePlaylistStore(files: folder).save(title: "Fresh", songs: [song("f1")])

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.directory.path(percentEncoded: false))
        let backups = try names.filter { $0.hasPrefix("playlists.json.corrupt") }
            .map { try String(decoding: Data(contentsOf: folder.url(for: $0)), as: UTF8.self) }
        XCTAssertEqual(Set(backups), ["first", "second"])
        XCTAssertEqual(DevicePlaylistStore(files: folder).playlists.map(\.title), ["Fresh"])
    }

    /// A file that can't be read at all (still locked, say) is never written over with what little
    /// is in memory; once it reads again, the save made meanwhile joins what it held.
    func testAFileThatCannotBeReadIsNeverOverwritten() throws {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        DevicePlaylistStore(files: folder).save(title: "Kept", songs: [song("k1")])
        let file = folder.url(for: "playlists.json")
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path(percentEncoded: false)) }

        let store = DevicePlaylistStore(files: folder)
        store.save(title: "Meanwhile", songs: [song("w1")])
        XCTAssertEqual(store.playlists.map(\.title), ["Meanwhile"])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path(percentEncoded: false))
        XCTAssertEqual(try Data(contentsOf: file), original, "the unreadable file was left as it was")

        store.save(title: "Later", songs: [song("l1")])
        XCTAssertEqual(store.playlists.map(\.title), ["Later", "Meanwhile", "Kept"])
        XCTAssertEqual(DevicePlaylistStore(files: folder).playlists.map(\.title), ["Later", "Meanwhile", "Kept"])
    }

    // MARK: Edits (LocalPlaylistStore's rename, delete and removeSong)

    /// The playlist's video ids as a relaunched store reads them from `folder`.
    private func relaunchedIds(_ browseId: String, in folder: JSONFileStore) -> [String]? {
        DevicePlaylistStore(files: folder).playlist(browseId)?.songs.map(\.videoId)
    }

    /// Android's LocalPlaylistRemoveSongTest, each read back after a relaunch.
    func testRemovingASongTakesOutThatRowAndKeepsTheRestInOrder() {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        let store = DevicePlaylistStore(files: folder)
        let saved = store.save(title: "Imported", songs: ["a", "b", "c"].map { song($0) })
        store.removeSong(saved.browseId, videoId: "b")
        XCTAssertEqual(relaunchedIds(saved.browseId, in: folder), ["a", "c"])
    }

    func testASongHeldTwiceLosesOneCopy() {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        let store = DevicePlaylistStore(files: folder)
        let saved = store.save(title: "Imported", songs: ["a", "b", "a"].map { song($0) })
        store.removeSong(saved.browseId, videoId: "a")
        XCTAssertEqual(relaunchedIds(saved.browseId, in: folder), ["b", "a"])
    }

    func testASongNotOnThePlaylistChangesNothing() {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        let store = DevicePlaylistStore(files: folder)
        let saved = store.save(title: "Imported", songs: ["a", "b"].map { song($0) })
        store.removeSong(saved.browseId, videoId: "z")
        XCTAssertEqual(relaunchedIds(saved.browseId, in: folder), ["a", "b"])
    }

    func testRenameAndDeleteSurviveARelaunchAndABlankNameChangesNothing() {
        let folder = JSONFileStore(directory: makeTemporaryDirectory(self))
        let store = DevicePlaylistStore(files: folder)
        let kept = store.save(title: "Morning", songs: [song("m1")])
        let gone = store.save(title: "Evening", songs: [song("e1")])

        store.rename(kept.browseId, to: "  Dawn  ")
        store.rename(kept.browseId, to: "   ")
        store.delete(gone.browseId)

        let relaunched = DevicePlaylistStore(files: folder)
        XCTAssertEqual(relaunched.playlists.map(\.title), ["Dawn"])
        XCTAssertNil(relaunched.playlist(gone.browseId))
        XCTAssertEqual(relaunched.playlist(kept.browseId)?.songs.map(\.videoId), ["m1"])
    }

    // MARK: Its page and card

    func testItsPageReadsTheDeviceAndNeverYouTube() async {
        let (store, service) = makeCollectionsStore()
        let saved = store.saveDevicePlaylist(title: "  Road Trip  ", songs: [song("r1"), song("r2", cover: "https://img/r2"), song("r3")])
        XCTAssertEqual(saved.title, "Road Trip")

        await store.openPage(saved.browseId, seed: nil, type: .playlist)

        let page = store.page(saved.browseId)
        XCTAssertEqual(page?.title, "Road Trip")
        XCTAssertEqual(page?.subtitle, L10n.localPlaylistSubtitle(3))
        XCTAssertEqual(page?.thumbnailUrl, "https://img/r2")
        XCTAssertEqual(page?.songs.value?.map(\.videoId), ["r1", "r2", "r3"])
        XCTAssertTrue(service.calls.isEmpty, "\(service.calls)")
    }

    func testAnEmptyOrUnknownDevicePlaylistSaysSoWithoutAskingYouTube() async {
        let (store, service) = makeCollectionsStore()
        let empty = store.saveDevicePlaylist(title: "Nothing", songs: [])
        await store.openPage(empty.browseId, seed: nil, type: .playlist)
        XCTAssertEqual(store.page(empty.browseId)?.songs.errorMessage, L10n.spotifyImportEmptyPlaylist)

        let gone = LocalBrowseID.devicePlaylistPrefix + "1"
        await store.openPage(gone, seed: nil, type: .playlist)
        XCTAssertEqual(store.page(gone)?.songs.errorMessage, L10n.noTracksHere)
        XCTAssertTrue(service.calls.isEmpty, "\(service.calls)")
    }

    /// An edit shows on its open page at once, as Android's page follows the store; a delete takes
    /// the page off every tab.
    func testEditsRestateItsOpenPageAndDeleteClosesIt() async {
        let (store, service) = makeCollectionsStore()
        let saved = store.saveDevicePlaylist(title: "Road Trip", songs: [song("r1"), song("r2"), song("r1")])
        await store.openPage(saved.browseId, seed: nil, type: .playlist)
        var closed: [String] = []
        store.closePages = { closed.append($0) }

        store.renameDevicePlaylist(saved.browseId, to: "Drive")
        XCTAssertEqual(store.page(saved.browseId)?.title, "Drive")
        XCTAssertEqual(store.devicePlaylists.playlists.map(\.browseItem.title), ["Drive"], "the card")

        store.removeFromDevicePlaylist(saved.browseId, song: song("r1"))
        XCTAssertEqual(store.page(saved.browseId)?.songs.value?.map(\.videoId), ["r2", "r1"])
        XCTAssertEqual(store.page(saved.browseId)?.subtitle, L10n.localPlaylistSubtitle(2))

        store.deleteDevicePlaylist(saved.browseId)
        XCTAssertNil(store.page(saved.browseId))
        XCTAssertEqual(closed, [saved.browseId])
        XCTAssertTrue(store.devicePlaylists.playlists.isEmpty)
        XCTAssertTrue(service.calls.isEmpty, "\(service.calls)")
    }

    /// Play on a card whose page was never opened.
    func testACardHandsOverItsSongsStampedWithThePlaylist() async throws {
        let (store, _) = makeCollectionsStore()
        let saved = store.saveDevicePlaylist(title: "Road Trip", songs: [song("r1"), song("r2")])
        let item = BrowseItem(browseId: saved.browseId, title: "Road Trip", subtitle: "", thumbnailUrl: nil, type: .playlist)

        let songs = try await store.songs(for: item, known: []).get()
        XCTAssertEqual(songs.map(\.videoId), ["r1", "r2"])
        XCTAssertEqual(songs.map(\.playbackSourceId), [saved.browseId, saved.browseId])
        XCTAssertEqual(songs.map(\.playbackSource), ["Road Trip", "Road Trip"])

        let empty = store.saveDevicePlaylist(title: "Nothing", songs: [])
        let emptyItem = BrowseItem(browseId: empty.browseId, title: "Nothing", subtitle: "", thumbnailUrl: nil, type: .playlist)
        let result = await store.songs(for: emptyItem, known: [])
        XCTAssertEqual(result, .failure(.message(L10n.spotifyImportEmptyPlaylist)))
    }
}
