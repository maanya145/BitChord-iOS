import BitChordCore
import Replay
import SwiftUI
import Theming
import XCTest
@testable import BitChord

// Follow-up fixes after integration: track rows are named by their song, screens expose their
// children to UI tests and VoiceOver, and the Library's Replay entry draws Android's card and mesh.

@MainActor
final class SongRowAccessibilityTests: XCTestCase {
    /// PORTING.md "Album and playlist pages": a row is found by its title, never by the sleeve number
    /// or the now-playing glyph drawn in front of it.
    func testATrackRowIsNamedByItsTitleFirst() {
        var song = CollectionsFixtures.song("v1", "One More Time", duration: "5:20")
        XCTAssertEqual(DetailText.songRowLabel(song), "One More Time, Daft Punk, 5:20")
        XCTAssertTrue(DetailText.songRowLabel(song).hasPrefix(song.title))

        song.artist = ""
        song.durationText = nil
        XCTAssertEqual(DetailText.songRowLabel(song), "One More Time", "empty parts leave no stray commas")
    }
}

@MainActor
final class LibraryReplayEntryTests: XCTestCase {
    /// PORTING.md "Library": before there is listening to show, the Library leads with the Replay
    /// banner; once there is, with the Replay page's own wallet cards.
    func testTheLibraryLeadsWithTheBannerAndThenTheCards() async {
        let empty = FakeCollectionsService()
        let (emptyModel, emptyStore, _) = makeCollectionsTestModel(self, service: empty)
        let bannerHost = await host(LibraryScreen(), model: emptyModel)
        XCTAssertTrue(emptyStore.replayCards.isEmpty)
        XCTAssertGreaterThan(bannerHost.view.bounds.height, 0)

        let listened = FakeCollectionsService()
        listened.cards = [
            ReplayHeroCard(label: "Minutes listened", value: "5,231", detail: "Mostly Daft Punk", page: .minutes),
            ReplayHeroCard(label: "Top artist", value: "Daft Punk", page: .artists),
        ]
        let (model, store, _) = makeCollectionsTestModel(self, service: listened)
        let cardsHost = await host(LibraryScreen(), model: model, colorScheme: .light)
        XCTAssertEqual(store.replayCards.map(\.page), [.minutes, .artists])
        XCTAssertGreaterThan(cardsHost.view.bounds.height, 0)
        // Which of the two is drawn, and that the rows inside `screen.*` keep their own identifiers,
        // is checked on the running app (SearchAndPlayE2ETests and the screenshots): SwiftUI builds
        // its accessibility tree only for a live accessibility client.
    }

    /// LibraryScreen.kt's banner mesh runs `continuous`: a linear orbit, one full turn every
    /// `defaultDriftDuration × 4`, that never wraps back; with Reduce Motion it rests at phase 0.
    func testTheBannerMeshOrbitsLinearlyAndRestsUnderReduceMotion() {
        let orbit = MeshGradientMotion.phaseChange(animated: true, reduceAnimation: false, continuous: true)
        let lap = MeshGradientMotion.defaultDriftDuration * 4
        XCTAssertEqual(ReplayBannerMesh.phase(for: orbit, elapsed: 0), 0)
        XCTAssertEqual(ReplayBannerMesh.phase(for: orbit, elapsed: lap / 2), .pi, accuracy: 1e-9)
        XCTAssertEqual(ReplayBannerMesh.phase(for: orbit, elapsed: lap * 1.5), 3 * .pi, accuracy: 1e-9,
                       "the orbit keeps going rather than jumping back each lap")

        let still = MeshGradientMotion.phaseChange(animated: true, reduceAnimation: true, continuous: true)
        XCTAssertEqual(ReplayBannerMesh.phase(for: still, elapsed: 123), 0)
    }
}

@MainActor
final class ListBottomInsetTests: XCTestCase {
    /// MainActivity hands the Library, History, Show all and artist pages the same `listPadding` as
    /// an album (140 dp, 210 with something playing), so their last row or card scrolls clear of the
    /// mini player and the tab bar instead of stopping underneath them.
    func testTheHistoryListEndsClearOfTheBottomBars() async throws {
        let service = FakeCollectionsService()
        service.historySongs = (0..<30).map { CollectionsFixtures.song("h\($0)", "Song \($0)") }
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(HistoryScreen(), model: model)
        let list = try XCTUnwrap(host.view.collectionsSubviews.compactMap { $0 as? UICollectionView }.first)
        let last = IndexPath(item: service.historySongs.count - 1, section: 0)
        await waitUntil("history has loaded every song") {
            list.numberOfSections > 0 && list.numberOfItems(inSection: 0) == service.historySongs.count
        }
        guard list.numberOfSections > 0, list.numberOfItems(inSection: 0) > last.item else { return XCTFail("missing final song") }

        // List can put the margin inside the content instead of adjustedContentInset.
        // Scroll to the end again after self-sizing cells have replaced their estimates.
        list.scrollToItem(at: last, at: .bottom, animated: false)
        list.layoutIfNeeded()
        await waitUntil("the last song is visible") { list.cellForItem(at: last) != nil }
        let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
        list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        list.layoutIfNeeded()
        let row = try XCTUnwrap(list.cellForItem(at: last))
        let bottom = host.view.bounds.maxY - row.convert(row.bounds, to: host.view).maxY
        XCTAssertGreaterThanOrEqual(bottom, 140, "the list's foot is only \(bottom) pt above the screen's bottom edge")
    }

    func testTheInsetMatchesAndroidsListPadding() {
        XCTAssertEqual(detailBottomInset(bottomInset: 83, isPlaying: true), 127)
        XCTAssertEqual(detailBottomInset(bottomInset: 83, isPlaying: false), 57)
        XCTAssertEqual(detailBottomInset(bottomInset: 300, isPlaying: true), 0, "never negative")
    }

    /// On iPad the bar grows a title row (84 → 138 pt here) as the header's title goes under it.
    /// The artwork must not shrink with it: when it did, the whole list jumped up at the hand-over.
    func testTheArtworkKeepsItsHeightWhenTheBarGrowsATitleRow() {
        let screen: CGFloat = 834, bottom: CGFloat = 20
        for isArtist in [false, true] {
            let untitled = detailArtHeight(size: CGSize(width: 1194, height: screen - 84 - bottom), topInset: 84, isArtist: isArtist)
            let titled = detailArtHeight(size: CGSize(width: 1194, height: screen - 138 - bottom), topInset: 138, isArtist: isArtist)
            XCTAssertEqual(untitled, titled)
        }
        XCTAssertEqual(detailArtHeight(size: CGSize(width: 393, height: 715), topInset: 103, isArtist: false), 393 / 0.92,
                       "a phone in portrait is still sized by its width")
    }
}

private extension UIView {
    var collectionsSubviews: [UIView] { subviews + subviews.flatMap(\.collectionsSubviews) }
}
