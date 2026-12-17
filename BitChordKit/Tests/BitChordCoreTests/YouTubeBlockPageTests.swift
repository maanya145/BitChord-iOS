import BitChordCore
import XCTest

final class YouTubeBlockPageTests: XCTestCase {
    func testOnlyGoogleRefusalsWithBlockPageMarkersAreNetworkBlocks() {
        let cases: [(String, Int, String, Bool)] = [
            ("https://youtubei.googleapis.com/youtubei/v1/player", 403, "<title>Sorry...</title>", true),
            ("https://music.youtube.com/youtubei/v1/next", 429, "UNUSUAL TRAFFIC", true),
            ("https://www.google.com/sorry/", 403, "Continue at /sorry/index", true),
            ("https://www.youtube.com/youtubei/v1/player", 403, "Forbidden", false),
            ("https://www.youtube.com/youtubei/v1/player", 500, "unusual traffic", false),
            ("https://www.youtube.com/youtubei/v1/player", 200, "unusual traffic", false),
            ("https://youtube.com.example.org/player", 403, "unusual traffic", false),
            ("https://addon.example/player", 429, "unusual traffic", false),
        ]
        for (url, status, body, expected) in cases {
            XCTAssertEqual(YouTubeNetworkBlock.isBlock(status: status, url: URL(string: url), body: Data(body.utf8)), expected, url)
        }
    }
}
