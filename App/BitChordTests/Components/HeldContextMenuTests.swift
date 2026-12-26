import BitChordCore
import Downloads
import SwiftUI
import XCTest
@testable import BitChord

// Android 1.8's held-song menu (e6937d8d). A hosted test cannot open a system context menu, so the
// menu's rows are read from ``SongMenuModel``, the function the menu draws them from.

@MainActor
final class SongMenuRowsTests: XCTestCase {
    /// A signed-in song on YouTube with nothing in flight, unless overridden.
    private func input(
        signedIn: Bool = true,
        likeStatus: LikeStatus = .indifferent,
        isOffline: Bool = false,
        onEditablePlaylistPage: Bool = false,
        download: SongMenuDownloadInput = SongMenuDownloadInput(inFlight: nil, isDownloaded: false, waitingForWiFi: false)
    ) -> SongMenuInput {
        SongMenuInput(signedIn: signedIn, likeStatus: likeStatus, isOffline: isOffline,
                      onEditablePlaylistPage: onEditablePlaylistPage, albumId: "MPREb_album", artistId: "UCartist",
                      hasShareLink: true, download: download)
    }

    private func labels(_ of: SongMenuInput) -> [String] {
        SongMenuModel.rows(of).map(\.label)
    }

    /// Holding a song offers the sheet's rows, in the sheet's order, in the sheet's words.
    func testAHeldOnlineSongCarriesTheSheetRowsInOrder() {
        XCTAssertEqual(labels(input()), [
            L10n.like, L10n.dislike, L10n.addToPlaylist, L10n.download, L10n.startRadio,
            L10n.playNext, L10n.addToQueue, L10n.openAlbum, L10n.openArtist, L10n.songInfo, L10n.share,
        ])
    }

    /// A rated song says how to undo the rating.
    func testARatedSongSaysHowToUndoIt() {
        XCTAssertEqual(labels(input(likeStatus: .like)).prefix(2), [L10n.removeFromLiked, L10n.dislike])
        XCTAssertEqual(labels(input(likeStatus: .dislike)).prefix(2), [L10n.like, L10n.undoDislike])
    }

    /// On a playlist page the account can edit, "Remove from this playlist" follows "Add to playlist".
    func testTheOwnPlaylistPageAddsRemoveFromThisPlaylist() {
        let rows = labels(input(onEditablePlaylistPage: true))
        let add = rows.firstIndex(of: L10n.addToPlaylist)
        XCTAssertEqual(add.map { rows[$0 + 1] }, L10n.removeFromPlaylist, "\(rows)")
    }

    /// Signed out, nothing that writes to the account is offered; the rest of the menu stays.
    func testSignedOutOffersNothingThatWritesToTheAccount() {
        XCTAssertEqual(labels(input(signedIn: false)), [
            L10n.download, L10n.startRadio, L10n.playNext, L10n.addToQueue, L10n.openAlbum, L10n.openArtist, L10n.songInfo, L10n.share,
        ])
    }

    /// A song that is a file on the device has nothing to rate, save, fetch or share a link for.
    /// The model works that out from the song itself, as the sheet does.
    func testASongOnTheDeviceOffersNoShare() {
        var song = CollectionsFixtures.song("local1", "Veridis Quo")
        song.localUri = "file:///music/veridis-quo.m4a"
        song.artistId = nil
        let (model, _, _) = makeCollectionsTestModel(self)
        let rows = SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: model.player))
        XCTAssertEqual(rows.map(\.label), [L10n.startRadio, L10n.playNext, L10n.addToQueue, L10n.songInfo])
    }

    /// An imported song keeps its heart and the device's playlists without an account, as in the sheet.
    func testAnImportedSongCanBeLikedAndAddedToAPlaylistSignedOut() {
        var held = input(signedIn: false, isOffline: true)
        held.isDeviceSong = true
        held.albumId = nil
        held.artistId = nil
        XCTAssertEqual(labels(held), [L10n.like, L10n.addToPlaylist, L10n.startRadio, L10n.playNext, L10n.addToQueue, L10n.songInfo])
    }

    /// The history row comes first; the saved songs page's row follows the download.
    func testHistoryAndTheSavedSongsPageAddTheirOwnRemoval() {
        var history = input()
        history.canRemoveFromHistory = true
        XCTAssertEqual(labels(history), [L10n.removeFromHistory] + labels(input()))
        var cached = input()
        cached.isCached = true
        let rows = labels(cached)
        XCTAssertEqual(rows.firstIndex(of: L10n.download).map { rows[$0 + 1] }, L10n.tr("remove_from_cache"), "\(rows)")
        XCTAssertFalse(labels(input()).contains(L10n.tr("remove_from_cache")))
    }

    /// A playlist kept on this device lets any of its songs be removed, signed out too.
    func testADevicePlaylistPageOffersRemovalSignedOut() {
        let song = CollectionsFixtures.song("kept1", "Instant Crush")
        let (model, store, service) = makeCollectionsTestModel(self)
        service.isSignedIn = false
        let kept = store.saveDevicePlaylist(title: "Road Trip", songs: [song])
        func rows() -> [SongMenuRow] {
            SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: model.player))
        }
        XCTAssertFalse(rows().contains(.removeFromPlaylist), "not held on the playlist's page")
        model.router.open(.playlist(browseId: kept.browseId, seed: nil))
        XCTAssertTrue(rows().contains(.removeFromPlaylist))
    }

    /// A song row that carries no album or artist id still offers both rows (the tap looks them up,
    /// as Android's menu does on open); a file on the device does not.
    func testASongWithoutLinkIdsStillOffersOpenAlbumAndArtist() {
        var song = CollectionsFixtures.song("bare1", "Instant Crush")
        song.albumId = nil
        song.artistId = nil
        let (model, _, _) = makeCollectionsTestModel(self)
        let rows = SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: model.player))
        XCTAssertTrue(rows.contains(.openAlbum) && rows.contains(.openArtist))
        song.localUri = "file:///music/instant-crush.m4a"
        let local = SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: model.player))
        XCTAssertFalse(local.contains(.openAlbum) || local.contains(.openArtist))
    }

    /// The download row follows the download's whole life, with the value the sheet draws beside it.
    func testTheDownloadRowFollowsTheDownloadsWholeLife() {
        func row(_ state: DownloadState?, isDownloaded: Bool = false, isOffline: Bool = false,
                 waitingForWiFi: Bool = false) -> SongMenuDownloadRow? {
            let rows = SongMenuModel.rows(input(
                isOffline: isOffline,
                download: SongMenuDownloadInput(inFlight: state, isDownloaded: isDownloaded, waitingForWiFi: waitingForWiFi)))
            for case .download(let download) in rows { return download }
            return nil
        }

        XCTAssertEqual(row(.queued), SongMenuDownloadRow(label: DownloadNotice.queuedRowLabel(waitingForWiFi: false),
                                                         symbol: "arrow.down.circle.dotted", value: L10n.cancel))
        XCTAssertEqual(row(.queued, waitingForWiFi: true)?.label, DownloadNotice.queuedRowLabel(waitingForWiFi: true))
        XCTAssertEqual(row(.running(fraction: 0.25))?.value, "25%")
        XCTAssertNil(row(.running(fraction: 0))?.value, "no length yet: no stuck 0%")
        XCTAssertEqual(row(.failed(reason: "The stream stopped")),
                       SongMenuDownloadRow(label: "The stream stopped", symbol: "exclamationmark.circle", value: L10n.retry))
        XCTAssertEqual(row(nil, isDownloaded: true),
                       SongMenuDownloadRow(label: L10n.savedToDownloads, symbol: AppSymbol.downloaded, value: L10n.delete))
        XCTAssertEqual(row(nil)?.label, L10n.download)
        XCTAssertNil(row(nil, isOffline: true))
    }

    /// The inputs follow the sheet's rules: sign-in, and the playlist page the song is held on.
    func testInputReadsTheSheetsRulesForASearchSong() async {
        let song = CollectionsFixtures.song("held1", "Instant Crush", setVideoId: "s-held1")
        let (model, store, service) = makeCollectionsTestModel(self)
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        func input(_ song: Song) -> SongMenuInput { SongMenuModel.input(of: song, model: model, player: model.player) }

        XCTAssertFalse(input(song).onEditablePlaylistPage, "not held on a playlist page")
        model.router.open(.playlist(browseId: "VLPLmine", seed: nil))
        XCTAssertTrue(input(song).onEditablePlaylistPage, "held on the account's own playlist, with its entry")
        XCTAssertFalse(input(CollectionsFixtures.song("held2", "Something About Us")).onEditablePlaylistPage,
                       "a row without its entry id cannot be removed")

        XCTAssertTrue(input(song).signedIn)
        service.isSignedIn = false
        XCTAssertFalse(input(song).signedIn)
    }
}

@MainActor
final class BrowseMenuRowsTests: XCTestCase {
    func testLongStationMenuFitsAboveTheHomeIndicatorInLandscape() {
        let layout = FrostedMenuPlacement.compute(
            containerSize: CGSize(width: 812, height: 375),
            safeInsets: EdgeInsets(top: 0, leading: 44, bottom: 21, trailing: 44),
            anchor: CGRect(x: 120, y: 180, width: 148, height: 148),
            hasCard: true, isStation: true, measuredCard: CGSize(width: 160, height: 160),
            measuredMenu: CGSize(width: 268, height: 600)
        )
        XCTAssertEqual(layout.maxMenuHeight, 164, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(layout.cardCenterY - 80, 10)
        XCTAssertLessThanOrEqual(layout.menuCenterY + layout.maxMenuHeight / 2, 375 - 21 - 10)
    }

    /// A YouTube album card, unless overridden.
    private func input(
        remote: Bool = true,
        isRelease: Bool = true,
        isPlaylist: Bool = false,
        isPinned: Bool = false,
        ownedByAccount: Bool = false,
        isDownloadedWhole: Bool = false,
        isDownloading: Bool = false
    ) -> BrowseMenuInput {
        BrowseMenuInput(remote: remote, isRelease: isRelease, isPlaylist: isPlaylist, isPinned: isPinned,
                        ownedByAccount: ownedByAccount, isDownloadedWhole: isDownloadedWhole, isDownloading: isDownloading,
                        title: "Discovery", openLabel: isPlaylist ? L10n.openPlaylist : L10n.openAlbum)
    }

    private func labels(_ of: BrowseMenuInput) -> [String] {
        BrowseMenuModel.rows(of).map(\.label)
    }

    /// Holding an album card offers the sheet's card rows, in the sheet's order.
    func testAHeldAlbumCarriesTheSheetRowsInOrder() {
        XCTAssertEqual(labels(input()), [L10n.play, L10n.shuffle, L10n.playNext, L10n.addToQueue, L10n.downloadAll,
                                         L10n.openAlbum, L10n.share])
    }

    /// A playlist adds Pin after Share, and a pinned one says Unpin.
    func testAHeldPlaylistAddsPinAndUnpinWhenPinned() {
        XCTAssertEqual(labels(input(isPlaylist: true)).suffix(3), [L10n.openPlaylist, L10n.share, L10n.pin])
        XCTAssertEqual(labels(input(isPlaylist: true, isPinned: true)).last, L10n.unpin)
    }

    /// The account's own playlist adds Rename and Delete, Delete asking a second time in the
    /// release's own name.
    func testTheAccountsOwnPlaylistAddsRenameAndTheAskedTwiceDelete() {
        let rows = BrowseMenuModel.rows(input(isPlaylist: true, ownedByAccount: true))
        XCTAssertEqual(rows.suffix(2).map(\.label), [L10n.rename, L10n.deletePlaylist])
        XCTAssertEqual(rows.last, .deletePlaylist(confirmation: L10n.deletePlaylistConfirmation("Discovery")))
        XCTAssertFalse(labels(input(isPlaylist: true)).contains(L10n.rename))
        XCTAssertFalse(labels(input(isPlaylist: true)).contains(L10n.deletePlaylist))
    }

    /// A playlist kept on this device offers what the sheet offers it: Download all, Rename and
    /// the asked-twice Delete, though it is not the account's and has no share link.
    func testAPlaylistKeptOnTheDeviceCanBeDownloadedRenamedAndDeleted() {
        var device = input(remote: false, isPlaylist: true)
        device.onDevice = true
        XCTAssertEqual(labels(device), [L10n.play, L10n.shuffle, L10n.playNext, L10n.addToQueue, L10n.downloadAll,
                                        L10n.openPlaylist, L10n.pin, L10n.rename, L10n.deletePlaylist])
        XCTAssertEqual(BrowseMenuModel.rows(device).last, .deletePlaylist(confirmation: L10n.deletePlaylistConfirmation("Discovery")))
    }

    /// A release downloaded whole ends in Delete download, asked a second time.
    func testAReleaseDownloadedWholeEndsInDeleteDownload() {
        XCTAssertEqual(BrowseMenuModel.rows(input(isDownloadedWhole: true)).last,
                       .deleteDownload(confirmation: L10n.deleteDownloadConfirmation("Discovery")))
        XCTAssertFalse(labels(input()).contains(L10n.deleteDownload))
    }

    /// Download all says when the release is downloading.
    func testADownloadingReleaseSaysSoOnItsDownloadAllRow() {
        XCTAssertTrue(BrowseMenuModel.rows(input(isDownloading: true)).contains(.downloadAll(downloading: true)))
        XCTAssertTrue(BrowseMenuModel.rows(input()).contains(.downloadAll(downloading: false)))
    }

    /// A release already on the device has nothing to fetch and no link to share, as in the sheet.
    func testAReleaseOnTheDeviceIsNotFetchedOrSharedFromTheHold() {
        let rows = BrowseMenuModel.rows(input(remote: false, isPlaylist: true))
        XCTAssertFalse(rows.contains { if case .downloadAll = $0 { return true }; return false })
        XCTAssertFalse(rows.contains(.share))
        XCTAssertEqual(rows.map(\.label), [L10n.play, L10n.shuffle, L10n.playNext, L10n.addToQueue, L10n.openPlaylist, L10n.pin])
    }

    /// A mood or other page is neither an album nor a playlist, so it has no share link.
    func testAPageThatIsNoReleaseOffersNoShare() {
        XCTAssertFalse(BrowseMenuModel.rows(input(isRelease: false)).contains(.share))
    }

    /// The inputs follow the sheet's rules: ownership once resolved, the device's pins, local ids.
    func testInputReadsTheSheetsRulesForAPlaylistCard() async {
        let (model, store, service) = makeCollectionsTestModel(self)
        let card = BrowseItem(browseId: "VLPLmine", title: "Mine", subtitle: "", thumbnailUrl: nil, type: .playlist)
        func input(_ item: BrowseItem) -> BrowseMenuInput { BrowseMenuModel.input(of: item, model: model) }

        XCTAssertFalse(input(card).ownedByAccount, "a stranger's until the answer is in")
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        XCTAssertTrue(input(card).ownedByAccount)
        service.isSignedIn = false
        XCTAssertFalse(input(card).ownedByAccount, "signed out, nothing can be renamed")
        service.isSignedIn = true

        XCTAssertTrue(input(card).isPlaylist)
        XCTAssertFalse(input(card).isPinned)
        XCTAssertTrue(model.settings.togglePinnedPlaylist(card.browseId))
        XCTAssertTrue(input(card).isPinned)

        XCTAssertEqual(input(card).openLabel, L10n.openPlaylist)
        XCTAssertTrue(input(card).remote)
        XCTAssertTrue(input(card).isRelease)
        let local = BrowseItem(browseId: LocalBrowseID.downloads, title: "Downloads", subtitle: "", thumbnailUrl: nil, type: .other)
        XCTAssertFalse(input(local).remote)
        XCTAssertFalse(input(local).isRelease)
    }
}

/// Which menu a held shelf card opens (LibraryScreen and LibraryShowAllScreen).
@MainActor
final class ShelfCardMenuTests: XCTestCase {
    private func card(videoId: String? = nil, browseId: String?) -> ShelfItem {
        ShelfItem(title: "Discovery", subtitle: "Album • Daft Punk", thumbnailUrl: "https://lh3.example/x", videoId: videoId, browseId: browseId)
    }

    func testASongCardGetsTheSongMenuAndAReleaseCardTheReleaseMenu() {
        guard case .song(let song)? = HeldMenu.of(card(videoId: "v1", browseId: nil)) else { return XCTFail("a song card") }
        XCTAssertEqual(song.videoId, "v1")
        XCTAssertEqual(song.thumbnailUrl, "https://lh3.example/x")
        guard case .browse(let album)? = HeldMenu.of(card(browseId: "MPREb_discovery")) else { return XCTFail("an album card") }
        XCTAssertEqual(album.type, .album)
        guard case .browse(let playlist)? = HeldMenu.of(card(browseId: "VLPLmix")) else { return XCTFail("a playlist card") }
        XCTAssertEqual(playlist.type, .playlist)
    }

    /// An artist and the Offline backup folder open nothing on a hold, as before; so does a card
    /// with neither id.
    func testAnArtistOfflineBackupOrBareCardOpensNothing() {
        XCTAssertNil(HeldMenu.of(card(browseId: "UCdaftpunk")))
        XCTAssertNil(HeldMenu.of(card(browseId: LocalBrowseID.offlineBackup)))
        XCTAssertNil(HeldMenu.of(card(browseId: nil)))
        XCTAssertNil(HeldMenu.of(card(videoId: "", browseId: "")))
    }
}

@MainActor
final class HeldMenuAndSheetAgreementTests: XCTestCase {
    /// Rows only the player's copy of the sheet offers; a song held in a list never has them.
    private var playerOnlyRows: Set<String> { [L10n.sleepTimer, L10n.lyricsOffset, L10n.copyLog] }

    /// The held menu and the sheet offer the same rows in the same order, both ways: a row added to
    /// the sheet and missing from the menu fails here, as does a menu row the sheet lacks.
    func testTheHeldMenuAndTheSheetOfferTheSameRowsInTheSameOrder() async throws {
        await enableAccessibilityTree()
        var song = CollectionsFixtures.song("held-sheet", "Instant Crush")
        song.albumId = "MPREb_ram"
        let (model, _, _) = makeCollectionsTestModel(self)
        let menu = SongMenuModel.rows(SongMenuModel.input(of: song, model: model, player: model.player)).map(\.label)

        let host = await host(SongActionsSheet(song: song), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let excluded = playerOnlyRows
        await waitUntil("the sheet's rows are on screen") {
            host.view.sheetRowLabels(excluding: excluded).count >= menu.count
        }
        XCTAssertEqual(host.view.sheetRowLabels(excluding: excluded), menu)
    }

    /// A held card's menu and the browse sheet opened from a card offer the same rows in the same
    /// order, both ways. The account's own playlist, so Rename and Delete are in both.
    func testTheHeldCardMenuAndTheBrowseSheetOfferTheSameRowsInTheSameOrder() async throws {
        await enableAccessibilityTree()
        let (model, store, service) = makeCollectionsTestModel(self)
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        let card = BrowseItem(browseId: "VLPLmine", title: "Mine", subtitle: "", thumbnailUrl: nil, type: .playlist)
        let menu = BrowseMenuModel.rows(BrowseMenuModel.input(of: card, model: model)).map(\.label)
        XCTAssertTrue(menu.contains(L10n.rename))
        XCTAssertTrue(menu.contains(L10n.autoSyncPlaylist))

        let host = await host(BrowseActionsSheet(item: card), model: model, inNavigation: false, inScene: true, settle: 0.8)
        await waitUntil("the sheet's rows are on screen") {
            host.view.sheetRowLabels().count >= menu.count
        }
        XCTAssertEqual(host.view.sheetRowLabels(), menu)
    }

    /// The sheet opened from the menu's Rename starts on the rename form.
    func testTheSheetCanOpenOnTheRenameForm() async throws {
        await enableAccessibilityTree()
        let (model, store, service) = makeCollectionsTestModel(self)
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        let card = BrowseItem(browseId: "VLPLmine", title: "Mine", subtitle: "", thumbnailUrl: nil, type: .playlist)
        let host = await host(BrowseActionsSheet(item: card, renaming: true), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let menu = Set(BrowseMenuModel.rows(BrowseMenuModel.input(of: card, model: model)).map(\.label))
        XCTAssertTrue(menu.isDisjoint(with: host.view.sheetRowLabels()), "the rows give way to the form: \(host.view.sheetRowLabels())")
        XCTAssertTrue(host.view.renderedLabels.contains(L10n.renamePlaylist), "\(host.view.renderedLabels)")
    }

    /// The hold opens the system menu, so an album or playlist row offers the sheet to VoiceOver
    /// as a More action; an artist row opens nothing and offers none.
    func testAnAlbumRowsMoreActionOpensTheBrowseSheetAndAnArtistRowHasNone() async throws {
        await enableAccessibilityTree()
        let (model, _, _) = makeCollectionsTestModel(self)
        let album = BrowseItem(browseId: "MPREb_discovery", title: "Discovery", subtitle: "Daft Punk", thumbnailUrl: nil, type: .album)
        let albumHost = await host(BrowseResultRow(item: album, onTap: {}, onMenu: { model.router.present(.browseActions(album)) }),
                                   model: model, inScene: true, settle: 0.8)
        let row = try XCTUnwrap(albumHost.view.accessibilityElement(labelContaining: album.title), "no row: \(albumHost.view.renderedLabels)")
        let more = try XCTUnwrap(row.accessibilityCustomActions?.first { $0.name == L10n.more },
                                 "the row offers no More: \(row.accessibilityCustomActions?.map(\.name) ?? [])")
        run(more)
        await waitUntil("the browse sheet is asked for") { model.router.sheet == .browseActions(album) }

        let artist = BrowseItem(browseId: "UCdaftpunk", title: "Daft Punk", subtitle: "", thumbnailUrl: nil, type: .artist)
        let artistHost = await host(BrowseResultRow(item: artist, onTap: {}, onMenu: nil), model: model, inScene: true, settle: 0.8)
        let artistRow = try XCTUnwrap(artistHost.view.accessibilityElement(labelContaining: artist.title))
        XCTAssertFalse((artistRow.accessibilityCustomActions ?? []).contains { $0.name == L10n.more })
    }

    /// The hold now opens the system menu; the Search row's More still presents the song sheet.
    func testTheSearchRowsMoreStillOpensTheSongSheet() async throws {
        await enableAccessibilityTree()
        let song = CollectionsFixtures.song("more1", "Digital Love")
        let (model, _, _) = makeCollectionsTestModel(self)
        let host = await host(SongRow(song: song, onTap: {}), model: model, inScene: true, settle: 0.8)

        let row = try XCTUnwrap(host.view.accessibilityElement(labelContaining: song.title), "no row: \(host.view.renderedLabels)")
        let more = try XCTUnwrap(row.accessibilityCustomActions?.first { $0.name == L10n.more },
                                 "the row offers no More: \(row.accessibilityCustomActions?.map(\.name) ?? [])")
        run(more)
        await waitUntil("the song sheet is asked for") { model.router.sheet == .songActions(song) }
    }

    private func run(_ action: UIAccessibilityCustomAction) {
        if let handler = action.actionHandler {
            _ = handler(action)
        } else if let target = action.target as? NSObject {
            _ = target.perform(action.selector, with: action)
        } else {
            XCTFail("the \(action.name) action has nothing to run")
        }
    }
}

private extension UIView {
    /// The first accessibility element (not a plain view) whose label contains `text`.
    func accessibilityElement(labelContaining text: String) -> NSObject? {
        func walk(_ element: Any) -> NSObject? {
            if let object = element as? NSObject {
                if !(object is UIView), object.accessibilityLabel?.contains(text) == true { return object }
                for child in object.accessibilityElements ?? [] { if let found = walk(child) { return found } }
            }
            if let view = element as? UIView {
                for child in view.subviews { if let found = walk(child) { return found } }
            }
            return nil
        }
        return walk(self)
    }

    /// A sheet's rows, top to bottom, as VoiceOver reads them: each button's label, without
    /// its value. Read by label because the rows' identifiers don't reliably reach the element.
    func sheetRowLabels(excluding: Set<String> = []) -> [String] {
        var labels: [String] = []
        func walk(_ element: Any) {
            if let object = element as? NSObject {
                if !(object is UIView), object.accessibilityTraits.contains(.button),
                   let label = object.accessibilityLabel?.components(separatedBy: ",").first,
                   !label.isEmpty, !excluding.contains(label), !labels.contains(label) {
                    labels.append(label)
                }
                for child in object.accessibilityElements ?? [] { walk(child) }
            }
            if let view = element as? UIView { view.subviews.forEach(walk) }
        }
        walk(self)
        return labels
    }
}
