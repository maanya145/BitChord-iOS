import BitChordCore
import SwiftUI
import XCTest
@testable import BitChord

// #385: a held item becomes a small card above its menu. A hosted test cannot open a system context
// menu, so the card is read as data and measured on its own, at the sizes the menu would ask for.

@MainActor
final class HeldItemCardTests: XCTestCase {
    /// A song's card reads title, artist, then the album when the song has one, as the row does.
    func testASongsCardShowsTheArtistThenTheAlbumWhenThereIsOne() {
        var song = CollectionsFixtures.song("v1", "Lights Burn Dimmer", artist: "Fred again.., Jamie T",
                                            album: "Lights Burn Dimmer - Single")
        song.isExplicit = true
        let card = HeldItemCardContent(song: song)
        XCTAssertEqual(card.title, "Lights Burn Dimmer")
        XCTAssertTrue(card.isExplicit)
        XCTAssertEqual(card.lines, ["Fred again.., Jamie T", "Lights Burn Dimmer - Single"])

        song.albumName = ""
        XCTAssertEqual(HeldItemCardContent(song: song).lines, ["Fred again.., Jamie T"])
        song.albumName = nil
        XCTAssertEqual(HeldItemCardContent(song: song).lines, ["Fred again.., Jamie T"])
    }

    /// An album or playlist card (Search rows, Library cards, Show all) reads its title and the
    /// subtitle its row shows, or what it is when YouTube sent none, as the browse sheet's header.
    func testAReleasesCardShowsItsSubtitleOrWhatItIs() {
        var album = BrowseItem(browseId: "MPREb_discovery", title: "Discovery", subtitle: "Album • Daft Punk • 2001",
                               thumbnailUrl: "https://lh3.example/discovery", type: .album)
        let card = HeldItemCardContent(item: album)
        XCTAssertEqual(card.artwork, "https://lh3.example/discovery")
        XCTAssertEqual(card.title, "Discovery")
        XCTAssertFalse(card.isExplicit)
        XCTAssertEqual(card.lines, ["Album • Daft Punk • 2001"])

        album.subtitle = " "
        XCTAssertEqual(HeldItemCardContent(item: album).lines, [L10n.album.capitalized(with: LanguageBundle.locale)])
        let playlist = BrowseItem(browseId: "VLPLmix", title: "Mix", subtitle: "", thumbnailUrl: nil, type: .playlist)
        XCTAssertEqual(HeldItemCardContent(item: playlist).lines, [L10n.playlist.capitalized(with: LanguageBundle.locale)])
        let page = BrowseItem(browseId: "FEmood", title: "Chill", subtitle: "", thumbnailUrl: nil, type: .other)
        XCTAssertEqual(HeldItemCardContent(item: page).lines, [], "no word for a page that is no release")
    }

    /// The card is about 120 pt tall. Its width follows the text, and a long title is cut rather
    /// than widening the card past what fits an iPhone. Measured both with no proposal and with
    /// a whole iPad screen offered, since the menu's host may ask either way.
    func testTheCardHugsShortTextAndCapsLongText() {
        func size(_ title: String, in proposal: CGSize) -> CGSize {
            let song = CollectionsFixtures.song("v1", title, artist: "Daft Punk", album: "Discovery")
            let host = UIHostingController(rootView: HeldItemCard(HeldItemCardContent(song: song)))
            return host.sizeThatFits(in: proposal)
        }
        for proposal in [CGSize(width: CGFloat.infinity, height: .infinity), CGSize(width: 1376, height: 1032)] {
            let short = size("Aerodynamic", in: proposal)
            let long = size(String(repeating: "One More Time ", count: 12), in: proposal)
            XCTAssertEqual(short.height, 120, accuracy: 4, "\(proposal)")
            XCTAssertLessThan(short.width, HeldItemCard.maxWidth, "\(proposal)")
            XCTAssertEqual(long.width, HeldItemCard.maxWidth, accuracy: 0.5, "\(proposal)")
            XCTAssertEqual(long.height, short.height, accuracy: 0.5, "a long title stays one line: \(proposal)")
        }
    }

    /// At accessibility sizes a line holds a word or two, so each line wraps to two and no further:
    /// a long card is taller than a short one, and exactly as tall as one whose every line is two.
    func testAtAccessibilitySizesEachLineWrapsToTwoLines() {
        func height(_ text: String) -> CGFloat {
            let song = CollectionsFixtures.song("v1", text, artist: text, album: text)
            let host = UIHostingController(rootView: HeldItemCard(HeldItemCardContent(song: song)).dynamicTypeSize(.accessibility3))
            return host.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity)).height
        }
        let short = height("Go")
        let long = height(String(repeating: "One More Time ", count: 12))
        XCTAssertGreaterThan(long, short + 20)
        XCTAssertEqual(height("Go\nGo"), long, accuracy: 0.5)
    }
}
