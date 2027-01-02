import XCTest
@testable import Playback

final class TapSoundProblemTests: XCTestCase {
    func testSilentOutputIsReportedOnlyAgainstAnAudibleInput() {
        XCTAssertNotNil(TapContext.soundProblem(frames: 88_200, inPeak: 0.5, outPeak: 0, nonFinite: false, positionMoved: true))
        XCTAssertNil(TapContext.soundProblem(frames: 88_200, inPeak: 0, outPeak: 0, nonFinite: false, positionMoved: true))
    }
}
