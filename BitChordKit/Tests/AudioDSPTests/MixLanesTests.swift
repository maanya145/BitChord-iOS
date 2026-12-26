import XCTest
@testable import AudioDSP

final class MixLanesTests: XCTestCase {
    func testTheEqualPowerPairHoldsConstantPower() {
        for step in 0...20 {
            let progress = Double(step) / 20
            let rise = MixLanes.equalPowerIn.value(.gain, at: progress)
            let fall = MixLanes.equalPowerOut.value(.gain, at: progress)
            XCTAssertEqual(rise * rise + fall * fall, 1, accuracy: 0.0001)
        }
        XCTAssertEqual(MixLanes.equalPowerIn.value(.gain, at: 0), 0)
        XCTAssertEqual(MixLanes.equalPowerIn.value(.gain, at: 1), 1, accuracy: 0.0001)
        XCTAssertEqual(MixLanes.equalPowerOut.value(.gain, at: 1), 0, accuracy: 0.0001)
    }

    func testKeysAreInterpolatedAndHeldAtTheEnds() {
        let lanes: MixLanes = [.gain: [MixKey(0.2, 0), MixKey(0.5, 0.9), MixKey(0.8, 1)]]
        XCTAssertEqual(lanes.value(.gain, at: -1), 0)
        XCTAssertEqual(lanes.value(.gain, at: 0), 0)
        XCTAssertEqual(lanes.value(.gain, at: 0.35), 0.45, accuracy: 0.0001)
        XCTAssertEqual(lanes.value(.gain, at: 0.65), 0.95, accuracy: 0.0001)
        XCTAssertEqual(lanes.value(.gain, at: 2), 1)
    }

    func testCutoffsTravelInPitchNotInHertz() {
        let lanes: MixLanes = [.highPass: [MixKey(0, 1_000), MixKey(1, 10)], .lowPass: [MixKey(0, 100), MixKey(1, 10_000)]]
        XCTAssertEqual(lanes.value(.highPass, at: 0.5), 100, accuracy: 0.01)
        XCTAssertEqual(lanes.value(.lowPass, at: 0.5), 1_000, accuracy: 0.01)
    }

    /// Two keys at one point are a cut, as a bass swap on the beat is.
    func testTwoKeysAtOnePointAreACut() {
        let lanes: MixLanes = [.low: [MixKey(0, -12), MixKey(0.5, -12), MixKey(0.5, 0)]]
        XCTAssertEqual(lanes.value(.low, at: 0.499), -12, accuracy: 0.0001)
        XCTAssertEqual(lanes.value(.low, at: 0.501), 0)
    }

    func testALaneNobodyNamedLeavesTheTrackAlone() {
        let lanes: MixLanes = [:]
        XCTAssertEqual(lanes.value(.gain, at: 0.5), 1)
        XCTAssertEqual(TransitionEffects(
            lowPassHz: Float(lanes.value(.lowPass, at: 0.5)), highPassHz: Float(lanes.value(.highPass, at: 0.5)),
            lowDb: Float(lanes.value(.low, at: 0.5)), midDb: Float(lanes.value(.mid, at: 0.5)), highDb: Float(lanes.value(.high, at: 0.5))
        ), .open)
    }
}
