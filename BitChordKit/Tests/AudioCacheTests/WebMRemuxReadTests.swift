import CryptoKit
import XCTest
import BitChordTestSupport
@testable import AudioCache

/// How ``WebMToFMP4AudioSource`` reads the WebM it repackages. AVPlayer reads every fragment of a
/// song before it starts one, so a request per cluster kept the listener waiting ten seconds.
final class WebMRemuxReadTests: XCTestCase {
    private func webm() throws -> Data {
        try FixtureLoader(bundle: .module).data("opus_45s.webm")
    }

    func testAWholeSongIsReadAsOneRun() async throws {
        let upstream = MemoryAudioSource(try webm(), mimeType: "audio/webm")
        let source = WebMToFMP4AudioSource(upstream: upstream)
        let length = try await source.contentInfo().contentLength
        let asked = upstream.reads.count

        let song = try await source.read(0..<length)

        XCTAssertEqual(Int64(song.count), length)
        // What reading it a cluster at a time gave: songs half on disk go on from those bytes.
        XCTAssertEqual(SHA256.hash(data: song).map { String(format: "%02x", $0) }.joined(),
                       "9be8e3599d3f0c77ff13488aa107a8676e7ed5a045d7d5daf476c3a8668f0925")
        XCTAssertEqual(upstream.reads.count - asked, 1, "\(upstream.reads)")
    }

    func testReadsThatStartInsideAFragmentGiveTheSameBytes() async throws {
        let data = try webm()
        let whole = WebMToFMP4AudioSource(upstream: MemoryAudioSource(data, mimeType: "audio/webm"))
        let length = try await whole.contentInfo().contentLength
        let song = try await whole.read(0..<length)

        // Forwards, as the player reads on, and on a source of its own each time, as after a seek.
        let continued = WebMToFMP4AudioSource(upstream: MemoryAudioSource(data, mimeType: "audio/webm"))
        for start in stride(from: Int64(0), to: length, by: 7_777) {
            let range = start..<min(length, start + 7_777)
            let expected = song.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
            let next = try await continued.read(range)
            XCTAssertEqual(next, expected, "\(range)")
            let seeked = WebMToFMP4AudioSource(upstream: MemoryAudioSource(data, mimeType: "audio/webm"))
            let afterSeek = try await seeked.read(range)
            XCTAssertEqual(afterSeek, expected, "\(range) after a seek")
        }
    }

    func testAStreamThatEndsEarlyIsAnErrorNotAShortSong() async throws {
        let data = try webm()
        let source = WebMToFMP4AudioSource(upstream: CutOffSource(data, at: Int64(data.count) * 2 / 3))
        let length = try await source.contentInfo().contentLength
        do {
            _ = try await source.read(0..<length)
            XCTFail("a cut-off song was passed on as whole")
        } catch AudioCacheError.badResponse(let reason) {
            XCTAssertTrue(reason.hasPrefix("WebM ended inside cluster"), reason)
        }
    }
}

/// States the whole length and stops sending part of the way.
private final class CutOffSource: AudioRangeDataSource {
    private let data: Data
    private let cut: Int64

    init(_ data: Data, at cut: Int64) {
        self.data = data
        self.cut = cut
    }

    func contentInfo() async throws -> AudioContentInfo {
        AudioContentInfo(contentLength: Int64(data.count), mimeType: "audio/webm")
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        guard range.lowerBound < cut else { return Data() }
        return data.subdata(in: Int(range.lowerBound)..<Int(min(range.upperBound, cut)))
    }
}
