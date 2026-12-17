import BitChordCore
import XCTest
@testable import StreamResolution

/// What a DNS filter did on a tester's iPad: every client refused song after song as unavailable
/// or region-locked, while the same songs played from another device on the same Wi-Fi.
final class YouTubeRefusalHintTests: XCTestCase {
    private let ids = ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3", "aaaaaaaaaa4", "aaaaaaaaaa5"]

    /// `region` adds a country answer, which becomes a remembered verdict; without it every
    /// resolve of the same song walks the clients again.
    private func refusingYouTube(region: Bool = true) -> FakeYouTube {
        let youtube = FakeYouTube()
        refuse(youtube, region: region)
        return youtube
    }

    private func refuse(_ youtube: FakeYouTube, region: Bool = true) {
        youtube.answer("VISIONOS", status: "UNPLAYABLE", reason: "This video is not available")
        youtube.answer("ANDROID_VR", status: "UNPLAYABLE", reason: region
            ? "The uploader has not made this video available in your country" : "Video unavailable")
    }

    private func resolve(_ ids: [String], with resolver: StreamResolver) async {
        for id in ids { _ = try? await resolver.resolve(id) }
    }

    func testThreeDistinctRefusedSongsTurnTheHintOnAndTwoDoNot() async {
        let block = YouTubeNetworkBlock()
        let resolver = refusingYouTube().resolver(catalog: [.visionOS, .androidVR], networkBlock: block)

        await resolve(Array(ids[0..<2]), with: resolver)
        var refusing = await block.refusing
        XCTAssertFalse(refusing)

        await resolve([ids[2]], with: resolver)
        refusing = await block.refusing
        XCTAssertTrue(refusing)
    }

    func testTheSameSongRefusedThreeTimesDoesNotTurnItOn() async {
        let youtube = refusingYouTube(region: false)
        let block = YouTubeNetworkBlock()
        let resolver = youtube.resolver(catalog: [.visionOS, .androidVR], networkBlock: block)

        await resolve([ids[0], ids[0], ids[0]], with: resolver)

        XCTAssertEqual(youtube.playerRequests.count, 6, "each try must walk both clients again")
        let refusing = await block.refusing
        XCTAssertFalse(refusing)
    }

    func testAYouTubeSuccessClearsItAndStartsTheCountAgain() async throws {
        let youtube = refusingYouTube()
        let block = YouTubeNetworkBlock()
        let resolver = youtube.resolver(catalog: [.visionOS, .androidVR], networkBlock: block)
        await resolve(Array(ids[0..<3]), with: resolver)
        var refusing = await block.refusing
        XCTAssertTrue(refusing)

        youtube.answer("VISIONOS", fixture: "player_visionos_ok.json")
        _ = try await resolver.resolve(ids[3])
        refusing = await block.refusing
        XCTAssertFalse(refusing)

        refuse(youtube)
        await resolve([ids[4], "aaaaaaaaaa6"], with: resolver)
        refusing = await block.refusing
        XCTAssertFalse(refusing, "two refusals after a success are not three in a row")
    }

    func testABlockPageIsNotCountedAsRefusals() async {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        youtube.answer("VISIONOS", .text("<html><title>Sorry...</title>unusual traffic</html>", status: 403))
        youtube.answer("ANDROID_VR", status: "UNPLAYABLE", reason: "This video is not available")
        let resolver = youtube.resolver(catalog: [.visionOS, .androidVR], clock: clock, networkBlock: block)

        for id in ids[0..<3] {
            _ = try? await resolver.resolve(id)
            // Past the longest backoff, so each song walks the clients rather than waiting.
            clock.advance(600)
        }

        let refusing = await block.refusing
        XCTAssertFalse(refusing)
        XCTAssertGreaterThanOrEqual(youtube.playerRequests("VISIONOS").count, 3)
    }
}
