import BitChordTestSupport
import Foundation
import XCTest
@testable import Integrations

final class ScrobbleQueueTests: XCTestCase {
    private let accepted = #"{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"}}}"#

    private func file() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "queue.json")
    }

    private func item(_ service: PendingScrobble.Service = .lastFM, timestamp: Int64 = 1_700_000_000) -> PendingScrobble {
        PendingScrobble(service: service, artist: "Artist", title: "Track", album: "Album", durationSeconds: 180, timestamp: timestamp)
    }

    private func lastFM(_ stub: URLProtocolStub) -> LastFMClient {
        LastFMClient(configuration: LastFMConfiguration(apiKey: "FAKE_KEY", secret: "FAKE_SECRET", sessionKey: "FAKE_SESSION"), session: stub.makeSession())
    }

    func testFailuresSurviveRestartUntilLastFMAcceptsTheOriginalTimestamp() async throws {
        let url = file()
        let queue = ScrobbleQueue(fileURL: url)
        let stub = URLProtocolStub()
        let client = lastFM(stub)
        await queue.enqueue(item())
        stub.register(host: "ws.audioscrobbler.com", response: .failure(.notConnectedToInternet))
        let offlineSent = await queue.flush(lastFM: client, canSendLastFM: true)
        XCTAssertEqual(offlineSent, 0)
        let restored = ScrobbleQueue(fileURL: url)
        let restoredCount = await restored.pendingCount()
        XCTAssertEqual(restoredCount, 1)
        for response in [
            URLProtocolStub.Response.json(#"{"error":9,"message":"Invalid session"}"#),
            .json(#"{"scrobbles":{"@attr":{"accepted":"0","ignored":"1"}}}"#),
            .json("{}"),
            .status(503),
        ] {
            stub.register(host: "ws.audioscrobbler.com", response: response)
            let sent = await restored.flush(lastFM: client, canSendLastFM: true)
            let count = await restored.pendingCount()
            XCTAssertEqual(sent, 0)
            XCTAssertEqual(count, 1)
        }
        stub.register(host: "ws.audioscrobbler.com", response: .json(accepted))
        let sent = await restored.flush(lastFM: client, canSendLastFM: true)
        XCTAssertEqual(sent, 1)
        let request = try XCTUnwrap(stub.requests.last)
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).removingPercentEncoding ?? ""
        XCTAssertTrue(body.contains("timestamp[0]=1700000000"))
        let emptyAfterRestart = await ScrobbleQueue(fileURL: url).pendingCount()
        XCTAssertEqual(emptyAfterRestart, 0)
        let sentAgain = await restored.flush(lastFM: client, canSendLastFM: true)
        XCTAssertEqual(sentAgain, 0)
    }

    func testListenBrainzRetainsFailuresAndSendsOriginalMetadataWithoutPersistingCredentials() async throws {
        let url = file()
        let queue = ScrobbleQueue(fileURL: url)
        let stub = URLProtocolStub()
        let client = ListenBrainzClient(session: stub.makeSession())
        await queue.enqueue(item(.listenBrainz))
        for response in [URLProtocolStub.Response.failure(.notConnectedToInternet), .status(401), .status(503)] {
            stub.register(host: "api.listenbrainz.org", response: response)
            let sent = await queue.flush(listenBrainz: client, listenBrainzToken: "FAKE_TOKEN", canSendListenBrainz: true)
            XCTAssertEqual(sent, 0)
            let restoredCount = await ScrobbleQueue(fileURL: url).pendingCount()
            XCTAssertEqual(restoredCount, 1)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        XCTAssertEqual(Set(try XCTUnwrap(json.first).keys), Set(["service", "artist", "title", "album", "durationSeconds", "timestamp"]))
        let contents = try String(contentsOf: url, encoding: .utf8)
        for secret in ["FAKE_TOKEN", "FAKE_KEY", "FAKE_SECRET", "FAKE_SESSION"] {
            XCTAssertFalse(contents.contains(secret))
        }
        stub.register(host: "api.listenbrainz.org", response: .json(#"{"status":"ok"}"#))
        let sent = await queue.flush(listenBrainz: client, listenBrainzToken: "NEW_TOKEN", canSendListenBrainz: true)
        XCTAssertEqual(sent, 1)
        let request = try XCTUnwrap(stub.requests.last)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token NEW_TOKEN")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let payload = try XCTUnwrap((body["payload"] as? [[String: Any]])?.first)
        XCTAssertEqual(payload["listened_at"] as? Int64, 1_700_000_000)
        let metadata = try XCTUnwrap(payload["track_metadata"] as? [String: Any])
        XCTAssertEqual(metadata["track_name"] as? String, "Track")
        XCTAssertEqual(metadata["artist_name"] as? String, "Artist")
        let remaining = await ScrobbleQueue(fileURL: url).pendingCount()
        XCTAssertEqual(remaining, 0)
    }

    func testBoundDropsOldestAndDuplicateEnqueuesDoNotDisplaceAListen() async throws {
        let url = file()
        let queue = ScrobbleQueue(fileURL: url, maxEntries: 2)
        await queue.enqueue(item(timestamp: 1_700_000_000))
        await queue.enqueue(item(timestamp: 1_700_000_001))
        await queue.enqueue(item(timestamp: 1_700_000_001))
        let afterDuplicate = try JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: url))
        XCTAssertEqual(afterDuplicate.map(\.timestamp), [1_700_000_000, 1_700_000_001])
        await queue.enqueue(item(timestamp: 1_700_000_002))
        let entries = try JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: url))
        XCTAssertEqual(entries.map(\.timestamp), [1_700_000_001, 1_700_000_002])
        let smaller = ScrobbleQueue(fileURL: url, maxEntries: 0)
        let count = await smaller.pendingCount()
        XCTAssertEqual(count, 1)
        let stub = URLProtocolStub()
        stub.register(host: "ws.audioscrobbler.com", response: .json(accepted))
        let sent = await smaller.flush(lastFM: lastFM(stub), canSendLastFM: true)
        XCTAssertEqual(sent, 1)
        let body = String(decoding: try XCTUnwrap(stub.requests.first?.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("1700000002"))
    }

    func testRejectedEntryIsRetainedWithoutBlockingLaterValidScrobbles() async {
        let queue = ScrobbleQueue(fileURL: file())
        await queue.enqueue(item(timestamp: 1_700_000_000))
        await queue.enqueue(item(timestamp: 1_700_000_001))
        let stub = URLProtocolStub()
        stub.register(host: "ws.audioscrobbler.com") { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if body.contains("1700000000") {
                return .json(#"{"scrobbles":{"@attr":{"accepted":0,"ignored":1}}}"#)
            }
            return .json(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#)
        }
        let sent = await queue.flush(lastFM: lastFM(stub), canSendLastFM: true)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(stub.requests.count, 2)
        let remaining = await queue.pendingCount()
        XCTAssertEqual(remaining, 1)
    }

    func testAccountChangeRejectsLateFailuresFromThePreviousAccount() async throws {
        let url = file()
        let queue = ScrobbleQueue(fileURL: url)
        await queue.enqueue(item())
        await queue.enqueue(item(.listenBrainz))
        await queue.synchronizeAccount(.lastFM, generation: 1)
        await queue.enqueue(item(timestamp: 1_700_000_001), generation: 0)
        await queue.synchronizeAccount(.lastFM, generation: 0)
        await queue.enqueue(item(timestamp: 1_700_000_002), generation: 1)
        let stored = try JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: url))
        XCTAssertEqual(stored.map(\.service), [.listenBrainz, .lastFM])
        XCTAssertEqual(stored.map(\.timestamp), [1_700_000_000, 1_700_000_002])
        let stub = URLProtocolStub()
        stub.register(host: "ws.audioscrobbler.com", response: .json(accepted))
        let staleSent = await queue.flush(lastFM: lastFM(stub), canSendLastFM: true, lastFMGeneration: 0)
        XCTAssertEqual(staleSent, 0)
        XCTAssertTrue(stub.requests.isEmpty)
        let currentSent = await queue.flush(lastFM: lastFM(stub), canSendLastFM: true, lastFMGeneration: 1)
        XCTAssertEqual(currentSent, 1)
    }

    func testConfiguredLimitCannotExceedFiveHundredListens() async throws {
        let url = file()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (0...500).map { item(timestamp: 1_700_000_000 + Int64($0)) }
        try JSONEncoder().encode(existing).write(to: url)
        let queue = ScrobbleQueue(fileURL: url, maxEntries: Int.max)
        await queue.enqueue(item(timestamp: 1_700_000_501))
        let stored = try JSONDecoder().decode([PendingScrobble].self, from: Data(contentsOf: url))
        XCTAssertEqual(stored.count, 500)
        XCTAssertEqual(stored.first?.timestamp, 1_700_000_002)
        XCTAssertEqual(stored.last?.timestamp, 1_700_000_501)
    }

    func testConcurrentFlushRequestSendsAListenEnqueuedDuringTheActiveRequest() async {
        let queue = ScrobbleQueue(fileURL: file())
        await queue.enqueue(item())
        let stub = URLProtocolStub()
        let started = expectation(description: "first request started")
        let retried = expectation(description: "new listen retried after the active flush")
        retried.assertForOverFulfill = true
        let releaseResponse = DispatchSemaphore(value: 0)
        defer { releaseResponse.signal() }
        stub.register(host: "ws.audioscrobbler.com") { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if body.contains("1700000000") {
                started.fulfill()
                _ = releaseResponse.wait(timeout: .now() + 10)
            } else {
                retried.fulfill()
            }
            return .json(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#)
        }
        let client = lastFM(stub)
        let active = Task { await queue.flush(lastFM: client, canSendLastFM: true) }
        await fulfillment(of: [started], timeout: 10)
        await queue.enqueue(item(timestamp: 1_700_000_001))
        let concurrentSent = await queue.flush(lastFM: client, canSendLastFM: true)
        XCTAssertEqual(concurrentSent, 0)
        releaseResponse.signal()
        let firstSent = await active.value
        XCTAssertEqual(firstSent, 1)
        await fulfillment(of: [retried], timeout: 10)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if await queue.pendingCount() == 0 { break }
            await Task.yield()
        }
        let remaining = await queue.pendingCount()
        XCTAssertEqual(remaining, 0)
        XCTAssertEqual(stub.requests.count, 2)
    }

    func testDisabledProviderDoesNotBlockTheOtherService() async {
        let queue = ScrobbleQueue(fileURL: file())
        await queue.enqueue(item())
        await queue.enqueue(item(.listenBrainz))
        let stub = URLProtocolStub()
        stub.register(host: "api.listenbrainz.org", response: .json(#"{"status":"ok"}"#))
        let sent = await queue.flush(listenBrainz: ListenBrainzClient(session: stub.makeSession()), listenBrainzToken: "FAKE_TOKEN", canSendListenBrainz: true)
        XCTAssertEqual(sent, 1)
        let count = await queue.pendingCount()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(stub.requests.count, 1)
    }
}
