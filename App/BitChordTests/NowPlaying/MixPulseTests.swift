import BitChordCore
import Playback
import XCTest
@testable import BitChord

/// The beat the seek bar and "Mixing" breathe on during a real mix.
@MainActor
final class MixPulseTests: XCTestCase {
    private let frame = 1.0 / 60

    private func blend(handedOff: Bool) -> BlendReadout {
        BlendReadout(spec: TransitionSpec(startTime: 0, overlap: 8, incomingRate: 1.25), progress: 0.5,
                     handedOff: handedOff, outgoingPosition: 10.125, incomingPosition: 3.15)
    }

    func testTheBeatIsTheOutgoingSongsUntilTheHandOverAndTheIncomingOnesAfter() throws {
        let outgoing = BeatGrid(beat: 0.5, downbeats: [], firstBeat: 0)
        let incoming = BeatGrid(beat: 0.6, downbeats: [], firstBeat: 0)

        let before = try XCTUnwrap(MixBeat(blend: blend(handedOff: false), speed: 2, outgoing: outgoing, incoming: incoming))
        XCTAssertEqual(before.phase, 0.25, accuracy: 0.001)
        XCTAssertEqual(before.length, 0.25, accuracy: 0.001, "at the listener's speed")

        let after = try XCTUnwrap(MixBeat(blend: blend(handedOff: true), speed: 1, outgoing: outgoing, incoming: incoming))
        XCTAssertEqual(after.phase, 0.25, accuracy: 0.001)
        XCTAssertEqual(after.length, 0.48, accuracy: 0.001, "at the rate it is stretched to")

        let standIn = try XCTUnwrap(MixBeat(blend: blend(handedOff: true), speed: 1, outgoing: outgoing, incoming: nil))
        XCTAssertEqual(standIn.length, 0.5, accuracy: 0.001, "the other song's, when this one's tempo isn't known")
        XCTAssertNil(MixBeat(blend: blend(handedOff: true), speed: 1, outgoing: nil, incoming: nil))
    }

    func testABeatReadElsewhereIsLeantTowardsAndNeverJumpedTo() {
        var clock = MixClock()
        clock.advance(by: 0, beat: MixBeat(phase: 0.2, length: 0.5), beating: true)
        XCTAssertEqual(clock.phase, 0.2, accuracy: 0.001, "the first beat is taken as it is")

        // The grid moves to a song whose beat is 0.4 further on.
        var beat = 0.6
        var last = clock.phase
        for _ in 0..<120 {
            beat = (beat + frame / 0.5).truncatingRemainder(dividingBy: 1)
            clock.advance(by: frame, beat: MixBeat(phase: beat, length: 0.5), beating: true)
            let moved = (clock.phase - last + 1).truncatingRemainder(dividingBy: 1)
            XCTAssertLessThan(moved, 0.07)
            last = clock.phase
        }
        let error = beat - clock.phase
        XCTAssertEqual(error - error.rounded(), 0, accuracy: 0.01, "on the new beat within two seconds")
    }

    func testThePulseIsFullOnTheBeatAndSettlesThenStopsWhenTheMixEndsOrIsPaused() {
        let pulse = MixPulse()
        XCTAssertFalse(pulse.isRunning, "nothing runs outside a mix")

        var now = Date(timeIntervalSinceReferenceDate: 0)
        pulse.setBeating(true)
        XCTAssertTrue(pulse.isRunning)
        for _ in 0..<70 {
            now += frame
            pulse.tick(at: now, beat: MixBeat(phase: 0, length: 1_000_000))
        }
        XCTAssertEqual(pulse.dip, 0, accuracy: 0.01, "full on the beat")
        for _ in 0..<240 {
            now += frame
            pulse.tick(at: now, beat: MixBeat(phase: 0.5, length: 1_000_000))
        }
        XCTAssertEqual(pulse.dip, 1, accuracy: 0.01, "lowest halfway to the next")

        pulse.setBeating(false)
        for _ in 0..<60 {
            now += frame
            pulse.tick(at: now, beat: nil)
        }
        XCTAssertEqual(pulse.dip, 0)
        XCTAssertFalse(pulse.isRunning)
    }

    func testTheNextMixsMarkerDissolvesOverAShareOfItWithinLimits() {
        XCTAssertEqual(MixWindowMarker.feather(of: 50), 20)
        XCTAssertEqual(MixWindowMarker.feather(of: 13), 6, "never shorter than 6 points")
        XCTAssertEqual(MixWindowMarker.feather(of: 300), 40, "never longer than 40")
        XCTAssertEqual(MixWindowMarker.feather(of: 8), 4, "both ends fit in a narrow one")
    }
}
