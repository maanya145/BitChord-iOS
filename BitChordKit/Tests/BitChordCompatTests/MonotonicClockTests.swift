import XCTest
@testable import BitChordCompat

/// `MonotonicClock` stands in for `ContinuousClock` (iOS 16+): the point of reaching for it over
/// `Date` is that it has to keep advancing while the device sleeps, so a sleep-timer countdown or
/// a crossfade deadline built on it doesn't silently freeze across a lock screen. A unit test can't
/// put the host to sleep, so this checks the cheaper but still real property: time keeps moving
/// forward, and the span between two instants matches how long actually passed between them.
final class MonotonicClockTests: XCTestCase {

    func testNowNeverMovesBackward() {
        let first = MonotonicClock.now
        let second = MonotonicClock.now
        XCTAssertFalse(second < first)
    }

    func testTheGapBetweenTwoInstantsMatchesHowLongActuallyPassed() {
        let start = MonotonicClock.now
        Thread.sleep(forTimeInterval: 0.05)
        let end = MonotonicClock.now
        let elapsed = end - start
        XCTAssertGreaterThanOrEqual(elapsed.timeInterval, 0.05)
        // Generous upper bound: this only needs to catch a wrong unit (microseconds mistaken for
        // nanoseconds, say), not assert tight scheduling on a shared CI runner.
        XCTAssertLessThan(elapsed.timeInterval, 2.0, "way more than the 50 ms slept; the clock or the subtraction is probably using the wrong unit")
    }

    func testAdvancingByASpanAndSubtractingItBackGivesTheSameSpan() {
        let start = MonotonicClock.now
        let span = TimeSpan.milliseconds(1_234)
        let advanced = start.advanced(by: span)
        XCTAssertEqual(advanced - start, span)
        XCTAssertEqual(start.advanced(by: span), start + span)
    }

    func testSubtractingALaterInstantGivesANegativeSpanInsteadOfTrapping() {
        let earlier = MonotonicClock.now
        let later = earlier.advanced(by: .seconds(1))
        XCTAssertEqual(earlier - later, TimeSpan.seconds(-1))
        XCTAssertEqual(later - earlier, TimeSpan.seconds(1))
    }

    func testDurationToMeasuresForwardFromTheReceiver() {
        let start = MonotonicClock.now
        let end = start.advanced(by: .milliseconds(250))
        XCTAssertEqual(start.duration(to: end), .milliseconds(250))
        XCTAssertEqual(end.duration(to: start), .milliseconds(-250))
    }

    func testInstantNowIsUsableAsAnImplicitMember() {
        let first = MonotonicClock.Instant.now
        let second = MonotonicClock.now
        XCTAssertFalse(second < first)
        XCTAssertGreaterThanOrEqual(second.duration(to: .now), .zero)
    }

    func testOrderingAgreesWithWhichInstantIsLater() {
        let earlier = MonotonicClock.now
        let later = earlier.advanced(by: .milliseconds(1))
        XCTAssertTrue(earlier < later)
        XCTAssertFalse(later < earlier)
    }
}
