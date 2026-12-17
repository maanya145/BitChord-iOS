import XCTest
@testable import BitChord

/// A held Home card grows as the Library tile's system lift does on the iPad.
final class CardHoldTests: XCTestCase {
    private func growth(after seconds: TimeInterval, reduceMotion: Bool = false) -> Double {
        Double(CardHold.scale(after: seconds, reduceMotion: reduceMotion)) - 1
    }

    func testAHeldCardFollowsTheMeasuredLibraryLift() {
        XCTAssertEqual(growth(after: 0.09), 0, "a tap or a scroll's start shows nothing")
        XCTAssertEqual(growth(after: 0.2), 0.03, accuracy: 0.005)
        XCTAssertEqual(growth(after: 0.33), 0.06, accuracy: 0.005)
        XCTAssertEqual(growth(after: 0.54), 0.08, accuracy: 0.0001)
        XCTAssertEqual(growth(after: 3), 0.08, accuracy: 0.0001)
    }

    func testTheCardGrowsWithoutOvershoot() {
        var last = growth(after: 0)
        for t in stride(from: 0.0, through: 1, by: 0.02) {
            XCTAssertGreaterThanOrEqual(growth(after: t), last, "at \(t) s")
            // 1.08 - 1 is a rounding error above 0.08.
            XCTAssertLessThanOrEqual(growth(after: t), Double(CardHold.growth) + 1e-9, "at \(t) s")
            last = growth(after: t)
        }
    }

    func testReduceMotionKeepsTheCardStill() {
        XCTAssertEqual(growth(after: 0.33, reduceMotion: true), 0)
        XCTAssertEqual(growth(after: 3, reduceMotion: true), 0)
    }
}
