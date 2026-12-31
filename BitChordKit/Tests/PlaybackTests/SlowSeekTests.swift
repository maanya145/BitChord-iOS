import AudioCache
import AVFoundation
import XCTest
@testable import Playback

/// A seek to audio that hasn't arrived goes quiet and shows the wait until it has, as on Android.
/// AVPlayer by itself plays the old position on meanwhile.
@MainActor
final class SlowSeekTests: EngineTestCase {
    /// A file whose middle is withheld until `arrive()`.
    private final class SourceWithAHole: AudioRangeDataSource, @unchecked Sendable {
        private let data: Data
        private let lock = NSLock()
        private var hole: Range<Int64>

        init(data: Data) {
            self.data = data
            hole = Int64(data.count / 5)..<Int64(data.count * 7 / 10)
        }

        func arrive() { lock.withLock { hole = 0..<0 } }

        func contentInfo() async throws -> AudioContentInfo {
            AudioContentInfo(contentLength: Int64(data.count), mimeType: "audio/mp4")
        }

        func read(_ range: Range<Int64>) async throws -> Data {
            while lock.withLock({ hole.contains(range.lowerBound) }) { try await Task.sleep(for: .milliseconds(20)) }
            let missing = lock.withLock { hole }
            let stop = missing.isEmpty || range.lowerBound >= missing.upperBound ? range.upperBound : min(range.upperBound, missing.lowerBound)
            return data.subdata(in: Int(range.lowerBound)..<Int(min(stop, Int64(data.count))))
        }
    }

    func testASeekToAudioStillArrivingIsQuietUntilItIsHereAndANewerSeekWins() async throws {
        let url = try ToneFile.write([.tone(frequency: 440, seconds: 120)], to: directory, name: "slow-seek", container: .aac(bitrate: 128_000))
        let source = SourceWithAHole(data: try Data(contentsOf: url))
        let cache = try AudioStreamCache(configuration: .init(
            directory: directory.appendingPathComponent("slow-seek-cache"), networkRetryDelays: [], availableCapacity: { _ in nil }
        ))
        let item = PlayableItem(id: "slow-seek", title: "S", artist: "A", duration: 120, source: .asset {
            cache.makeAsset(for: AudioCacheKey(rawValue: "slow-seek"), source: source)
        })
        let h = harness(queue: [item])
        h.engine.load(item, startingAt: 1, playWhenReady: true)
        await waitUntil("playing", timeout: 15) { h.engine.isPlaying && h.engine.position > 1.2 }

        h.engine.seek(to: 50)
        await waitUntil("quiet, and shown as waiting") { !h.engine.isPlaying && h.engine.isBuffering }
        XCTAssertTrue(h.engine.playWhenReady, "the listener didn't pause it")
        XCTAssertEqual(h.engine.position, 50, accuracy: 0.01)

        // The player reports the first seek as it takes the second: that isn't the second landing.
        h.engine.seek(to: 60)
        await pause(for: 0.6)
        XCTAssertFalse(h.engine.isPlaying, "the old position isn't heard again")
        XCTAssertEqual(h.engine.livePosition, 60, accuracy: 0.01)

        source.arrive()
        await waitUntil("playing from the new position", timeout: 15) { h.engine.isPlaying && h.engine.position > 60.2 }
        XCTAssertFalse(h.engine.isBuffering)
        XCTAssertEqual(h.delegate.changes.map(\.reason), [.requested])
    }
}
