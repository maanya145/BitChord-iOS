import BitChordCore
import Foundation
import InnerTube
import Sources
import XCTest
@testable import BitChord

@MainActor
final class NetworkBlockPlaybackTests: XCTestCase {
    func testBlockedSongStaysCurrentAndRetriesAfterCooldownWithoutSkipping() async throws {
        let clock = NetworkBlockTestClock()
        let block = YouTubeNetworkBlock(now: { clock.now })
        let streams = BlockedThenPlayable(block: block)
        let harness = PlayerHarness(test: self, streams: streams)
        harness.factory.networkWait = NetworkBlockPlayback(block: block)
        let song = try harness.song("blocked-song", seconds: 8)
        await streams.serve(harness.directory.appending(path: "blocked-song.m4a"))
        let next = try harness.song("next-song", seconds: 8)

        harness.player.play([song, next], startAt: 0)
        await waitUntil("the player explains the network block") {
            harness.factory.networkWait.waiting[song.videoId] != nil
        }
        XCTAssertEqual(harness.player.currentSong?.videoId, song.videoId)
        XCTAssertFalse(harness.engine.isPlaying)
        XCTAssertTrue(harness.player.isBuffering)
        XCTAssertNil(harness.engine.lastError)
        let before = await streams.calls
        XCTAssertEqual(before[song.videoId], 1)
        XCTAssertNil(before[next.videoId], "the next song is not opened while the current one waits")

        clock.advance(30)
        await waitUntil("the same song retries and plays") { harness.engine.isPlaying }
        XCTAssertEqual(harness.player.currentSong?.videoId, song.videoId)
        XCTAssertNil(harness.factory.networkWait.waiting[song.videoId])
        XCTAssertNil(harness.engine.lastError)
        // The next song's gapless preload may also have asked by now; only this song's opens count.
        let after = await streams.calls
        XCTAssertEqual(after[song.videoId], 2)
    }

    func testAutoplayDoesNotSearchForAnAddonSeedDuringCooldown() async throws {
        let clock = NetworkBlockTestClock()
        let block = YouTubeNetworkBlock(now: { clock.now })
        let http = HTTPRecordingStub { _ in .json("{}") }
        let client = InnerTubeClient(session: http.session, networkBlock: block)
        let source = InnerTubeRadioSource(repository: YTMusicRepository(client: client), networkBlock: block)
        let song = Song(videoId: SourceRegistry.trackKey(configId: "addon", trackId: "song"), title: "Song", artist: "Artist")
        _ = await block.recordBlock(body: Data("unusual traffic".utf8))
        let seed = Task { await source.youtubeSeed(for: song) }
        defer { seed.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(http.requests.isEmpty)
        clock.advance(30)
        _ = await seed.value
        XCTAssertEqual(http.requests(toPath: "/youtubei/v1/search").count, 1)
    }

    func testCancellingAWaitingOpenStopsItsRetryAndRemovesStatus() async throws {
        let clock = NetworkBlockTestClock()
        let block = YouTubeNetworkBlock(now: { clock.now })
        let streams = BlockedThenPlayable(block: block)
        let status = NetworkBlockPlayback(block: block)
        let resolver = status.wrapping(streams)
        let song = Song(videoId: "blocked", title: "Blocked", artist: "Artist")
        let task = Task { try await resolver.resolveStream(for: song, request: .playback(.high)) }
        await waitUntil("waiting") { status.waiting[song.videoId] != nil }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError { }
        XCTAssertNil(status.waiting[song.videoId])
        clock.advance(30)
        let calls = await streams.calls
        XCTAssertEqual(calls, [song.videoId: 1])
    }
}

private actor BlockedThenPlayable: StreamResolving {
    let block: YouTubeNetworkBlock
    private var file: URL?
    /// Opens per song: the player also preloads the next song through this resolver.
    private(set) var calls: [String: Int] = [:]
    private var blocked = false

    init(block: YouTubeNetworkBlock) { self.block = block }
    func serve(_ url: URL) { file = url }

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        calls[song.videoId, default: 0] += 1
        if !blocked {
            blocked = true
            throw await block.recordBlock(body: Data("unusual traffic".utf8))
        }
        await block.playerSucceeded()
        return ResolvedStream(url: try XCTUnwrap(file), origin: .youtube, format: StreamFormat(codec: "aac", kbps: 128))
    }
}

private final class NetworkBlockTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}
