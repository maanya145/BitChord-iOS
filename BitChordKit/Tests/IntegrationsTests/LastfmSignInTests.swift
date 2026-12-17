import BitChordTestSupport
import Foundation
import XCTest
@testable import Integrations

/// Last.fm's web sign-in: waiting for the person to approve the token (ports `LastfmSignInTest.kt`).
final class LastfmSignInTests: XCTestCase {
    private func client() -> LastFMClient {
        LastFMClient(
            configuration: LastFMConfiguration(apiKey: "KEY", secret: "SECRET"),
            session: URLProtocolStub().makeSession()
        )
    }

    func testKeepsAskingUntilTheTokenIsApproved() async throws {
        let approved = LastFMSessionInfo(username: "listener", sessionKey: "sk")
        let unauthorized = LastFMError(code: LastFMError.tokenUnauthorizedCode, message: "no")
        let asked = Tally()
        let session = try await client().awaitSession(token: "t", pollGap: .milliseconds(1)) { _ in
            _ = asked.next()
            if asked.count < 3 { throw unauthorized }
            return approved
        }
        XCTAssertEqual(asked.count, 3)
        XCTAssertEqual(session.sessionKey, "sk")
    }

    func testADroppedConnectionWhileSwitchingAppsIsNotTheEnd() async throws {
        let approved = LastFMSessionInfo(username: "listener", sessionKey: "sk")
        let asked = Tally()
        let session = try await client().awaitSession(token: "t", pollGap: .milliseconds(1)) { _ in
            _ = asked.next()
            if asked.count == 1 { throw URLError(.notConnectedToInternet) }
            return approved
        }
        XCTAssertEqual(session.sessionKey, "sk")
    }

    func testAnExpiredOrRejectedTokenStopsAtOnce() async throws {
        let expired = LastFMError(code: LastFMError.tokenExpiredCode, message: "no")
        let asked = Tally()
        do {
            _ = try await client().awaitSession(token: "t", pollGap: .milliseconds(1)) { _ in
                _ = asked.next()
                throw expired
            }
            XCTFail("expected the expired token to end the sign-in")
        } catch let error as LastFMError {
            XCTAssertEqual(error.code, LastFMError.tokenExpiredCode)
        }
        XCTAssertEqual(asked.count, 1)
    }

    func testNeverApprovedTimesOutAsExpired() async throws {
        let unauthorized = LastFMError(code: LastFMError.tokenUnauthorizedCode, message: "no")
        do {
            _ = try await client().awaitSession(token: "t", pollGap: .milliseconds(5), timeLimit: .milliseconds(20)) { _ in
                throw unauthorized
            }
            XCTFail("expected the time limit to end the sign-in")
        } catch let error as LastFMError {
            XCTAssertEqual(error.code, LastFMError.tokenExpiredCode)
        }
    }

    func testWhichAnswersMeanNotYet() {
        func refused(_ code: Int) -> LastFMError { LastFMError(code: code, message: "no") }
        XCTAssertTrue(LastFMClient.isAwaitingApproval(refused(LastFMError.tokenUnauthorizedCode)))
        XCTAssertTrue(LastFMClient.isAwaitingApproval(refused(503)))
        XCTAssertFalse(LastFMClient.isAwaitingApproval(refused(LastFMError.tokenExpiredCode)))
        XCTAssertFalse(LastFMClient.isAwaitingApproval(refused(33)))
        XCTAssertFalse(LastFMClient.isAwaitingApproval(nil), "an approved token is an answer, not a wait")
    }

    func testCancellingTheWaitingStopsItWithoutCountingAsNotYet() async throws {
        let asked = Tally()
        let asking = client()
        let waiting = Task {
            try await asking.awaitSession(token: "t", pollGap: .milliseconds(5)) { _ in
                _ = asked.next()
                throw URLError(.notConnectedToInternet)
            }
        }
        while asked.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("expected cancellation to end the waiting")
        } catch is CancellationError {
        } catch {
            XCTFail("cancelled asking must not end as \(error)")
        }
        let atCancel = asked.count
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(asked.count, atCancel, "the asking stopped")
    }
}

/// A thread-safe count; the ask closure runs off the test's executor.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var tally = 0

    var count: Int { lock.withLock { tally } }

    @discardableResult
    func next() -> Int { lock.withLock { tally += 1; return tally } }
}
