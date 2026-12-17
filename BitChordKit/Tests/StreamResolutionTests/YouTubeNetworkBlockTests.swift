import BitChordCore
import XCTest
@testable import StreamResolution

final class YouTubeNetworkBlockTests: XCTestCase {
    func testBlockPageStopsTheClientWalkAndCooldownStopsOtherSongs() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        youtube.answer("VISIONOS", .text("<html><title>Sorry...</title>unusual traffic</html>", status: 403))
        let extractor = youtube.extractor(catalog: [.visionOS, .androidVR], clock: clock, networkBlock: block)

        for id in ["aaaaaaaaaa1", "aaaaaaaaaa2"] {
            let outcome = await extractor.extract(videoId: id, selection: .playback(maxKbps: .max), skip: [])
            guard case .networkBlocked(.blocked(let retryAt)) = outcome else {
                return XCTFail("a network block must reach source fallback: \(outcome)")
            }
            XCTAssertEqual(retryAt, clock.now.addingTimeInterval(30))
        }
        XCTAssertEqual(youtube.playerRequests.map(\.client), ["VISIONOS"])
        XCTAssertEqual(youtube.shellRequests, 1, "the second song must not prepare another visitor")
    }

    func testPlainForbiddenResponseKeepsWalking() async throws {
        let youtube = FakeYouTube()
        youtube.answer("VISIONOS", .text("Forbidden", status: 403))
        let stream = try await youtube.resolver(catalog: [.visionOS, .androidVR]).resolve("aaaaaaaaaa1")
        XCTAssertEqual(stream.profileId, "android_vr")
        XCTAssertEqual(youtube.playerRequests.map(\.client), ["VISIONOS", "ANDROID_VR"])
    }

    func testPlayer200AfterCooldownClearsBlockEvenBeforeMediaProbe() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        youtube.answer("VISIONOS", .text("/sorry/", status: 429), .json(StreamFixture.data("player_visionos_ok.json")))
        let extractor = youtube.extractor(catalog: [.visionOS], clock: clock, networkBlock: block)
        _ = await extractor.extract(videoId: "aaaaaaaaaa1", selection: .playback(maxKbps: .max), skip: [])
        clock.advance(30)

        _ = await extractor.extract(videoId: "aaaaaaaaaa1", selection: .playback(maxKbps: .max), skip: [])

        let cooldown = await block.cooldown
        XCTAssertNil(cooldown)
        XCTAssertEqual(youtube.playerRequests.count, 2)
        _ = await extractor.extract(videoId: "aaaaaaaaaa2", selection: .playback(maxKbps: .max), skip: [])
        XCTAssertEqual(youtube.playerRequests.count, 3)
    }

    func testRecoveryStillWalksPastAClient403ThatIsNotABlockPage() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        youtube.answer("VISIONOS", .text("unusual traffic", status: 403), .text("Forbidden", status: 403))
        let extractor = youtube.extractor(catalog: [.visionOS, .androidVR], clock: clock, networkBlock: block)
        _ = await extractor.extract(videoId: "aaaaaaaaaa1", selection: .playback(maxKbps: .max), skip: [])
        clock.advance(30)
        let outcome = await extractor.extract(videoId: "aaaaaaaaaa1", selection: .playback(maxKbps: .max), skip: [])
        guard case .found(let stream) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(stream.profileId, "android_vr")
        XCTAssertEqual(youtube.playerRequests.map(\.client), ["VISIONOS", "VISIONOS", "ANDROID_VR"])
        let cooldown = await block.cooldown
        XCTAssertNil(cooldown)
    }

    func testRadioCanRecoverBeforeAnySongHasResolvedThroughYouTube() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        let resolver = youtube.resolver(catalog: [.visionOS], clock: clock, networkBlock: block)
        // `next` supplies its seed even when an add-on or disk copy is playing.
        await block.setRecoveryVideoId("aaaaaaaaaa1")
        _ = await block.recordBlock(body: Data("unusual traffic".utf8))
        clock.advance(30)
        let deadline = Date().addingTimeInterval(4)
        while await block.cooldown != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let cooldown = await block.cooldown
        XCTAssertNil(cooldown)
        _ = try await resolver.resolve("aaaaaaaaaa1")
        XCTAssertEqual(youtube.playerRequests.count, 1)
    }

    func testRecoveryProbesWithoutAnotherPlaybackCallerAndKeepsItsStream() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        youtube.answer("VISIONOS", .text("unusual traffic", status: 403), .json(StreamFixture.data("player_visionos_ok.json")))
        let resolver = youtube.resolver(catalog: [.visionOS], clock: clock, networkBlock: block)
        _ = try? await resolver.resolve("aaaaaaaaaa1")
        clock.advance(30)
        let deadline = Date().addingTimeInterval(4)
        while await block.cooldown != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let cooldown = await block.cooldown
        XCTAssertNil(cooldown, "an add-on win must not leave radio waiting forever")
        _ = try await resolver.resolve("aaaaaaaaaa1")
        XCTAssertEqual(youtube.playerRequests.count, 2, "playback joins or reuses the successful recovery probe")
    }

    func testOnlyOnePlayerProbesAndRepeatedBlocksBackOffUntilSuccess() async throws {
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        let body = Data("unusual traffic".utf8)
        _ = await block.recordBlock(body: body)
        clock.advance(30)
        let firstProbe = try await block.beginPlayer()
        do {
            try await block.beginPlayer()
            XCTFail("two probes were admitted")
        } catch YouTubeNetworkError.blocked { }
        _ = await block.recordBlock(body: body)
        await block.playerFailed(probe: firstProbe)
        let second = await block.cooldown
        XCTAssertEqual(second, clock.now.addingTimeInterval(60))
        clock.advance(60)
        let secondProbe = try await block.beginPlayer()
        _ = await block.recordBlock(body: body)
        await block.playerFailed(probe: secondProbe)
        let third = await block.cooldown
        XCTAssertEqual(third, clock.now.addingTimeInterval(120))
        clock.advance(120)
        for seconds in [TimeInterval(240), 480, 600, 600] {
            let probe = try await block.beginPlayer()
            _ = await block.recordBlock(body: body)
            await block.playerFailed(probe: probe)
            let capped = await block.cooldown
            XCTAssertEqual(capped, clock.now.addingTimeInterval(seconds))
            clock.advance(seconds)
        }
        try await block.beginPlayer()
        await block.playerSucceeded()
        _ = await block.recordBlock(body: body)
        let reset = await block.cooldown
        XCTAssertEqual(reset, clock.now.addingTimeInterval(30))
    }

    func testANonPlayerBlockPageStartsTheInitialPause() async throws {
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        let error = await block.recordAncillaryBlock()
        XCTAssertEqual(error, .blocked(retryAt: clock.now.addingTimeInterval(30)))
        clock.advance(29)
        do {
            try await block.beginPlayer()
            XCTFail("a player request went out during the first pause")
        } catch YouTubeNetworkError.blocked { }
    }

    func testASearchBlockedAsTheCooldownExpiresLeavesThePlayerProbeItsTurn() async throws {
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        _ = await block.recordBlock(body: Data("unusual traffic".utf8))
        let expiry = clock.now.addingTimeInterval(30)
        clock.advance(10)
        await block.recordAncillaryBlock()
        var cooldown = await block.cooldown
        XCTAssertEqual(cooldown, expiry, "an active cooldown is not extended")
        clock.advance(20)

        await block.recordAncillaryBlock()

        cooldown = await block.cooldown
        XCTAssertEqual(cooldown, expiry)
        let probe = try await block.beginPlayer()
        XCTAssertNotNil(probe)
    }

    func testAFailedProbeStillBacksOffAfterANonPlayerBlock() async throws {
        let clock = StreamTestClock()
        let block = YouTubeNetworkBlock(now: clock.function)
        await block.recordAncillaryBlock()
        clock.advance(30)
        let probe = try await block.beginPlayer()
        await block.recordAncillaryBlock()

        await block.playerFailed(probe: probe)

        let cooldown = await block.cooldown
        XCTAssertEqual(cooldown, clock.now.addingTimeInterval(60))
    }
}
