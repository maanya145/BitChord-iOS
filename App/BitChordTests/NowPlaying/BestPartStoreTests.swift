import BitChordCore
import InnerTube
import XCTest
@testable import BitChord

/// The curve is fetched once and kept, a file or an addon's row never asks, and a failed request is
/// not kept as "no curve". The request itself is a closure that counts: nothing leaves the machine.
@MainActor
final class BestPartStoreTests: XCTestCase {
    private final class Fetches: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        var failing = false
        var ids: [String] { lock.withLock { asked } }
        func record(_ id: String) { lock.withLock { asked.append(id) } }
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "BestPartStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A four-minute song's `next` answer: hot opening, sagging, a bump at segments 40...50.
    nonisolated(unsafe) private static let answer: InnerTubeJSON = {
        let markers = (0..<100).map { index -> String in
            let bump: Float = (40...50).contains(index) ? 0.25 : 0
            let heat: Float = index == 0 ? 1 : 0.6 - 0.003 * Float(index) + bump
            return #"{"startMillis":"\#(index * 2_400)","durationMillis":"2400","intensityScoreNormalized":\#(heat)}"#
        }
        let text = #"{"a":{"macroMarkersListEntity":{"markersList":{"markerType":"MARKER_TYPE_HEATMAP","markers":[\#(markers.joined(separator: ","))]}}}}"#
        return try! InnerTubeJSON.parse(text)
    }()

    private func store(_ fetches: Fetches, file: String = "best_parts.json") -> BestPartStore {
        BestPartStore(cacheURL: directory.appending(path: file)) { id in
            fetches.record(id)
            if fetches.failing { throw URLError(.notConnectedToInternet) }
            return Self.answer
        }
    }

    private func song(_ id: String, localUri: String? = nil) -> Song {
        Song(videoId: id, title: "T", artist: "A", durationText: "4:00", localUri: localUri)
    }

    func testTheCurveIsFetchedOnceAndKeptOnDisk() async throws {
        let fetches = Fetches()
        let first = await store(fetches).bestPartMs(for: song("dQw4w9WgXcQ"), syncedLines: nil, playerDurationSeconds: 240)
        let start = try XCTUnwrap(first)
        XCTAssertTrue((38 * 2_400...41 * 2_400).contains(Int(start)), "started at \(start)")

        // The same store, and a new one over the same file (a relaunch): neither asks again.
        let again = store(fetches)
        let second = await again.bestPartMs(for: song("dQw4w9WgXcQ"), syncedLines: nil, playerDurationSeconds: 240)
        XCTAssertEqual(second, start)
        XCTAssertEqual(fetches.ids, ["dQw4w9WgXcQ"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "best_parts.json").path))
    }

    func testTheKeptFileIsInCachesByDefault() {
        let path = BestPartStore().cacheURL.path
        XCTAssertTrue(path.hasPrefix(URL.cachesDirectory.path), path)
    }

    func testAFileOrAnAddonsRowNeverAsksYouTube() async {
        let fetches = Fetches()
        let store = store(fetches)
        let local = await store.bestPartMs(for: song("dQw4w9WgXcQ", localUri: "file:///a.m4a"), syncedLines: nil, playerDurationSeconds: 240)
        let addon = await store.bestPartMs(for: song("addon:jiosaavn:12345"), syncedLines: nil, playerDurationSeconds: 240)
        XCTAssertNil(local)
        XCTAssertNil(addon)
        XCTAssertEqual(fetches.ids, [])
    }

    func testAFailedRequestIsNotKeptAsNoCurve() async throws {
        let fetches = Fetches()
        fetches.failing = true
        let store = store(fetches)
        let offline = await store.bestPartMs(for: song("dQw4w9WgXcQ"), syncedLines: nil, playerDurationSeconds: 240)
        XCTAssertNil(offline)

        fetches.failing = false
        let online = await store.bestPartMs(for: song("dQw4w9WgXcQ"), syncedLines: nil, playerDurationSeconds: 240)
        XCTAssertNotNil(online)
        XCTAssertEqual(fetches.ids.count, 2)
    }

    func testWithTheSettingOffNothingIsAskedOfTheStore() async {
        let fetches = Fetches()
        let model = NowPlayingModel()
        await model.loadBestPart(for: song("dQw4w9WgXcQ"), syncedLines: nil, durationSeconds: 240, enabled: false, store: store(fetches))
        XCTAssertEqual(fetches.ids, [])
        XCTAssertNil(model.bestPartStartMs(for: song("dQw4w9WgXcQ")))

        await model.loadBestPart(for: song("dQw4w9WgXcQ"), syncedLines: nil, durationSeconds: 240, enabled: true, store: store(fetches))
        XCTAssertNotNil(model.bestPartStartMs(for: song("dQw4w9WgXcQ")))
        // Another track's pill never borrows this one's answer.
        XCTAssertNil(model.bestPartStartMs(for: song("aaaaaaaaaaa")))
    }

    func testHeardPutsThePillAwayForThatTrackOnly() {
        let model = NowPlayingModel()
        model.markBestPartHeard(for: song("dQw4w9WgXcQ"))
        XCTAssertTrue(model.isBestPartHeard(for: song("dQw4w9WgXcQ")))
        XCTAssertFalse(model.isBestPartHeard(for: song("aaaaaaaaaaa")))
    }
}
