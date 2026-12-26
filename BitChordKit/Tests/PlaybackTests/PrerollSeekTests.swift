import XCTest
@testable import Playback

/// A seek moves the deck off what preroll primed, so it is not ready until primed again.
@MainActor
final class PrerollSeekTests: EngineTestCase {
    func testSeekOnPrerolledDeckIsNotReadyUntilPrimedAgain() async throws {
        let h = harness()
        let deck = h.engine.standby
        let entry = try await h.engine.makeEntry(for: try tone(20, name: "preroll-seek"), on: deck)
        deck.pause()
        deck.volume = 0
        deck.setCurrent(entry, at: 2)
        deck.preroll()
        await waitUntil("the deck is prerolled at its cue") { deck.isReadyToPlay }

        var readyWhenSeekLanded: Bool?
        deck.seek(to: 8) { _ in readyWhenSeekLanded = deck.isReadyToPlay }
        await waitUntil("the seek lands") { readyWhenSeekLanded != nil }
        XCTAssertEqual(readyWhenSeekLanded, false, "the new position is primed before the deck says it is ready")
        await waitUntil("the deck is prerolled at its new position") { deck.isReadyToPlay }
    }
}
