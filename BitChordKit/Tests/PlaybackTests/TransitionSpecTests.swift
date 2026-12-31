import AudioDSP
import XCTest
@testable import Playback

final class TransitionSpecTests: XCTestCase {
    func testStandardCrossfadeEndsWithTheOutgoingTrack() {
        let spec = TransitionSpec.crossfade(endingAt: 200, overlap: 8)
        XCTAssertEqual(spec.startTime, 192)
        XCTAssertEqual(spec.endTime, 200)
        XCTAssertEqual(spec.incomingCueTime, 0)
        XCTAssertEqual(spec.incomingRate, 1)
        XCTAssertEqual(spec.incomingStart, 0)
        XCTAssertEqual(spec.handoff, 0, "the session moves as the next track starts")
        XCTAssertEqual(spec.outgoing, .equalPowerOut)
        XCTAssertEqual(spec.incoming, .equalPowerIn)
        for progress in [0, 0.5, 1] {
            XCTAssertEqual(spec.effects(outgoing: true, at: progress), .open)
            XCTAssertEqual(spec.effects(outgoing: false, at: progress), .open)
        }
        XCTAssertFalse(spec.isRealMix, "a plain fade is not advertised as a mix")
    }

    func testNonsenseInputsAreSanitised() {
        let spec = TransitionSpec(startTime: 10, overlap: 4, incomingCueTime: -3, incomingRate: 0, incomingStart: 2, handoff: -1)
        XCTAssertEqual(spec.incomingCueTime, 0)
        XCTAssertEqual(spec.incomingRate, 1)
        XCTAssertEqual(spec.incomingStart, 0.9, "the incoming track always gets some of the transition")
        XCTAssertEqual(spec.handoff, 0)
    }

    /// The echo is engaged from where its send starts rising, and only on the track that is leaving.
    func testTheEchoTakesOverTheOutgoingTracksFader() throws {
        let lanes: MixLanes = [.gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0)], .echo: [MixKey(0, 0), MixKey(0.4, 0), MixKey(0.5, 1)]]
        let spec = TransitionSpec(startTime: 10, overlap: 8, outgoing: lanes, incoming: lanes, echoSeconds: 0.5)
        XCTAssertNil(spec.effects(outgoing: true, at: 0.39).echo)
        XCTAssertNotNil(spec.effects(outgoing: true, at: 0.41).echo)
        let ringing = try XCTUnwrap(spec.effects(outgoing: true, at: 0.6).echo)
        XCTAssertEqual(ringing.delaySeconds, 0.5)
        XCTAssertEqual(ringing.send, 1)
        XCTAssertEqual(ringing.dry, 0, accuracy: 0.0001, "the song itself is gone, its repeats are not")
        XCTAssertNil(spec.effects(outgoing: false, at: 0.6).echo)
    }
}

final class BeatGridTests: XCTestCase {
    private func assertPlace(_ grid: BeatGrid, at position: TimeInterval, since: TimeInterval, beat: TimeInterval, _ message: String, line: UInt = #line) {
        guard let place = grid.place(at: position) else { return XCTFail("no beat: \(message)", line: line) }
        XCTAssertEqual(place.since, since, accuracy: 1e-6, message, line: line)
        XCTAssertEqual(place.beat, beat, accuracy: 1e-6, message, line: line)
    }

    func testABeatIsReadOffItsOwnBar() {
        // A steady half-second beat, then a bar played slower: four beats over 2.2 s.
        let grid = BeatGrid(beat: 0.5, downbeats: [10, 12.2, 14.2], firstBeat: 0.3)
        assertPlace(grid, at: 10.6, since: 0.05, beat: 0.55, "the slow bar has its own beat")
        assertPlace(grid, at: 12.8, since: 0.1, beat: 0.5, "and the next bar its own")
        assertPlace(grid, at: 14.5, since: 0.3, beat: 0.5, "past the last downbeat it counts on from there")
        assertPlace(grid, at: 5, since: 0.2, beat: 0.5, "before the first downbeat, from the first beat")
        assertPlace(grid, at: 0.1, since: 0.3, beat: 0.5, "before the first beat, backwards from it")
    }

    func testAStretchWithNoDownbeatsKeepsTheSongsTempo() {
        let grid = BeatGrid(beat: 0.5, downbeats: [10, 20.2], firstBeat: 0)
        assertPlace(grid, at: 13.2, since: 0.2, beat: 0.5, "20 beats is no bar to divide up")
    }

    func testNoTempoMeansNoBeat() {
        XCTAssertNil(BeatGrid(beat: 0, downbeats: [1], firstBeat: 0).place(at: 2))
        XCTAssertNil(BeatGrid(beat: .nan, downbeats: [], firstBeat: 0).place(at: 2))
        XCTAssertNil(BeatGrid(beat: 0.5, downbeats: [], firstBeat: 0).place(at: .nan))
    }
}
