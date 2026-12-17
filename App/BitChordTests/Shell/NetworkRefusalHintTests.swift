import BitChordCore
import Foundation
import XCTest
@testable import BitChord

/// The player's status line learns of YouTube's refusal streak from the opens it wraps.
@MainActor
final class NetworkRefusalHintTests: XCTestCase {
    func testHintShowsAfterRefusalsAndClearsOnTheFirstYouTubeSuccess() async throws {
        let block = YouTubeNetworkBlock()
        let youtube = RefusingYouTube(block: block)
        let status = NetworkBlockPlayback(block: block)
        let resolver = status.wrapping(youtube)

        for id in ["one", "two", "three"] { _ = try? await resolver.resolveStream(for: song(id), request: .playback(.high)) }
        XCTAssertTrue(status.showsRefusalHint(for: "three"))

        await youtube.serve()
        _ = try await resolver.resolveStream(for: song("four"), request: .playback(.high))
        XCTAssertFalse(status.showsRefusalHint(for: "four"))
    }

    func testABlockPageCountdownKeepsTheStatusLine() async throws {
        let block = YouTubeNetworkBlock()
        let youtube = RefusingYouTube(block: block)
        let status = NetworkBlockPlayback(block: block)
        let resolver = status.wrapping(youtube)
        for id in ["one", "two", "three"] { _ = try? await resolver.resolveStream(for: song(id), request: .playback(.high)) }
        XCTAssertTrue(status.showsRefusalHint(for: "four"))

        await youtube.showBlockPage()
        let open = Task { try await resolver.resolveStream(for: song("four"), request: .playback(.high)) }
        defer { open.cancel() }
        await waitUntil("the block page's countdown") { status.waiting["four"] != nil }
        XCTAssertFalse(status.showsRefusalHint(for: "four"))
    }

    private func song(_ id: String) -> Song { Song(videoId: id, title: id, artist: "Artist") }
}

/// YouTube as the stream resolver reports it to the shared block: a refusal, a block page, or a stream.
private actor RefusingYouTube: StreamResolving {
    enum Answer { case refuse, blockPage, serve }
    let block: YouTubeNetworkBlock
    private var answer = Answer.refuse

    init(block: YouTubeNetworkBlock) { self.block = block }
    func serve() { answer = .serve }
    func showBlockPage() { answer = .blockPage }

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        switch answer {
        case .refuse:
            await block.recordRefusal(videoId: song.videoId)
            throw URLError(.resourceUnavailable)
        case .blockPage:
            throw await block.recordBlock(body: Data("unusual traffic".utf8))
        case .serve:
            await block.recordServed()
            return ResolvedStream(url: URL(fileURLWithPath: "/dev/null"), origin: .youtube, format: StreamFormat(codec: "aac", kbps: 128))
        }
    }
}
