import XCTest
@testable import InnerTube

/// The Song info sheet's readings of YouTube's answers. The fixtures are real anonymous answers
/// (WEB `next` for a catalogue upload and for an official music video; the `MPTC` credits browse),
/// trimmed to what the parser reads plus a recommendation that carries its own title and counts.
final class SongInfoParsingTests: XCTestCase {
    func testACatalogueUploadHasEveryField() throws {
        let info = try InnerTubeParser.parseSongInfo(Fixtures.json("web_next_song_info.json"))

        XCTAssertEqual(info.views, 6_763_736)
        XCTAssertEqual(info.likes, "53K")
        XCTAssertEqual(info.comments, "72")
        XCTAssertEqual(info.album, "Wedding Reception Party-Pleasers")
        XCTAssertEqual(info.releaseDate?.timeIntervalSince1970, 1_457_654_400)  // 2016-03-11T00:00:00Z
    }

    func testAMusicVideoStatesNoAlbumOrReleaseDate() throws {
        let info = try InnerTubeParser.parseSongInfo(Fixtures.json("web_next_video_info.json"))

        XCTAssertEqual(info.views, 888_398_127)
        XCTAssertEqual(info.likes, "5.4M")
        XCTAssertEqual(info.comments, "210K")
        XCTAssertNil(info.album)
        // Its upload date ("Jan 25, 2017") describes the video, not the recording.
        XCTAssertNil(info.releaseDate)
    }

    func testAnAnswerWithoutAWatchPageIsAFailure() {
        XCTAssertThrowsError(try InnerTubeParser.parseSongInfo(json(#"{"contents":{}}"#)))
    }

    func testTheCreditsPageGivesEachRoleItsNamesOnePerLine() throws {
        let credits = InnerTubeParser.parseSongCredits(try Fixtures.json("mptc_song_credits.json"))

        XCTAssertEqual(credits.map(\.role), ["Performed by", "Written by", "Produced by", "Music metadata provided by"])
        XCTAssertEqual(credits[0].names, "Daft Punk, Pharrell Williams, Nile Rodgers")
        XCTAssertEqual(credits[2].names, "Thomas Bangalter, Guy-Manuel de Homem-Christo")
    }

    func testATrackWithoutCreditsHasNone() throws {
        XCTAssertEqual(InnerTubeParser.parseSongCredits(try Fixtures.json("mptc_no_credits.json")), [])
    }
}
