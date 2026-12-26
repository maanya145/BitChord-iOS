import BitChordCore
import Playback
import XCTest
@testable import BitChord

/// What the covers show at each moment of a mix (Android's AutoMixCoverTest and windowAfter).
final class MixArtDissolveTests: XCTestCase {
    /// A 16 s blend that hands over at 8 s, `seconds` in.
    private func blend(at seconds: TimeInterval, handoff: Double = 0.5, overlap: TimeInterval = 16, handedOff: Bool? = nil) -> BlendReadout {
        BlendReadout(
            spec: TransitionSpec(startTime: 100, overlap: overlap, handoff: handoff, isRealMix: true),
            progress: seconds / overlap, handedOff: handedOff ?? (seconds >= handoff * overlap),
            outgoingPosition: 100 + seconds, incomingPosition: seconds
        )
    }

    func testTheOutgoingCoverStaysPastTheHandoverThenDissolvesWithTheMix() {
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 7.9)), 0, "the outgoing song is still the current one")
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 8)), 1, "nothing changes at the hand-over itself")
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 8.6)), 1, accuracy: 1e-9)
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 9.9)), 0.5, accuracy: 1e-9, "half way through the 2.6 s")
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 11.2)), 0, accuracy: 1e-9)
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 16)), 0)

        let steps = stride(from: 8.0, through: 16, by: 0.05).map { MixArtDissolve.coverOpacity(blend(at: $0)) }
        XCTAssertEqual(steps, steps.sorted(by: >), "it never steps back towards the outgoing cover")
    }

    func testAnEarlyHandoverHoldsTheOutgoingCover() {
        // The outgoing song can run out before the planned point.
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 6, handedOff: true)), 1)
    }

    func testAShortTailIsStillDoneByTheEndOfTheMixAndTooShortAOneChangesAtOnce() {
        // 2 s left after the hand-over: no wait, and the dissolve takes all of it.
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 3, overlap: 4)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 4, overlap: 4)), 0, accuracy: 1e-9)
        // 0.5 s left: no dissolve, and the clip is left alone too.
        XCTAssertEqual(MixArtDissolve.coverOpacity(blend(at: 0.5, overlap: 1)), 0)
        XCTAssertEqual(MixArtDissolve.clipOpacity(blend(at: 0.4, overlap: 1)), 1)
    }

    func testTheOutgoingClipIsBackToItsCoverByTheHandover() {
        XCTAssertEqual(MixArtDissolve.clipOpacity(blend(at: 5)), 1, "it plays on through the first part of the mix")
        XCTAssertEqual(MixArtDissolve.clipOpacity(blend(at: 7.65)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(MixArtDissolve.clipOpacity(blend(at: 8, handedOff: false)), 0, accuracy: 1e-9)
        XCTAssertEqual(MixArtDissolve.clipOpacity(blend(at: 8)), 1, "the incoming song's clip is not held back")
    }

    func testOnlyTheIncomingSongIsDrawnUnderTheOutgoingCover() {
        func song(_ id: String, cover: String) -> Song {
            Song(videoId: id, title: id, artist: "A", thumbnailUrl: cover, queueEntryId: "row-\(id)")
        }
        let out = song("a", cover: "planned"), into = song("b", cover: "b"), other = song("c", cover: "c")
        let queue = [song("a", cover: "shown"), into, other]

        XCTAssertNil(MixArtDissolve.songLeft(out, for: into, current: out, queue: queue), "before the hand-over")
        XCTAssertEqual(MixArtDissolve.songLeft(out, for: into, current: into, queue: queue)?.thumbnailUrl, "shown")
        XCTAssertNil(MixArtDissolve.songLeft(out, for: into, current: other, queue: queue), "skipped on to a third song")
        XCTAssertNil(MixArtDissolve.songLeft(out, for: into, current: nil, queue: []))
    }
}
