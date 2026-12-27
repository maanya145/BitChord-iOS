import XCTest
@testable import BitChordCompat

/// `TimeSpan` stands in for `Duration` (iOS 16+). Its arithmetic backs real deadlines and
/// durations throughout the port (crossfade timing, sleep-timer countdowns, cache TTLs), so a
/// wrong conversion factor or a silent overflow would show up as audio or timers running off by
/// orders of magnitude, not as a crash — nothing here would be caught by just building the app.
final class TimeSpanTests: XCTestCase {

    func testSecondsMillisecondsAndMicrosecondsAgreeOnTheSameSpan() {
        XCTAssertEqual(TimeSpan.seconds(1), TimeSpan.milliseconds(1_000))
        XCTAssertEqual(TimeSpan.milliseconds(1), TimeSpan.microseconds(1_000))
        XCTAssertEqual(TimeSpan.microseconds(1), TimeSpan.nanoseconds(1_000))
        XCTAssertEqual(TimeSpan.seconds(2).totalNanoseconds, 2_000_000_000)
    }

    func testFractionalSecondsRoundToTheNearestNanosecond() {
        XCTAssertEqual(TimeSpan.seconds(1.5).totalNanoseconds, 1_500_000_000)
        XCTAssertEqual(TimeSpan.milliseconds(0.5).totalNanoseconds, 500_000)
        XCTAssertEqual(TimeSpan.microseconds(0.5).totalNanoseconds, 500)
    }

    func testAdditionSubtractionAndComparisonMatchPlainNanosecondArithmetic() {
        let a = TimeSpan.seconds(3)
        let b = TimeSpan.milliseconds(500)
        XCTAssertEqual((a + b).totalNanoseconds, 3_500_000_000)
        XCTAssertEqual((a - b).totalNanoseconds, 2_500_000_000)
        XCTAssertLessThan(b, a)
        XCTAssertLessThan(TimeSpan.zero, a)
        XCTAssertEqual(TimeSpan.zero, TimeSpan.seconds(0))
    }

    func testPlusEqualsAndMinusEqualsMutateInPlace() {
        var span = TimeSpan.seconds(1)
        span += TimeSpan.milliseconds(250)
        XCTAssertEqual(span, TimeSpan.milliseconds(1_250))
        span -= TimeSpan.milliseconds(250)
        XCTAssertEqual(span, TimeSpan.seconds(1))
    }

    func testScalingByAnIntegerOrADoubleMultipliesOrDividesTheNanoseconds() {
        XCTAssertEqual(TimeSpan.milliseconds(100) * 3, TimeSpan.milliseconds(300))
        XCTAssertEqual(TimeSpan.seconds(1) * 0.25, TimeSpan.milliseconds(250))
        XCTAssertEqual(TimeSpan.seconds(10) / 4, TimeSpan.milliseconds(2_500))
        XCTAssertEqual(TimeSpan.seconds(1) / 2.0, TimeSpan.milliseconds(500))
    }

    func testCompoundScalingMutatesInPlace() {
        var integer = TimeSpan.milliseconds(500)
        integer *= 2
        XCTAssertEqual(integer, TimeSpan.seconds(1))
        integer /= 4
        XCTAssertEqual(integer, TimeSpan.milliseconds(250))

        var fractional = TimeSpan.seconds(1)
        fractional *= 0.5
        XCTAssertEqual(fractional, TimeSpan.milliseconds(500))
        fractional /= 2.0
        XCTAssertEqual(fractional, TimeSpan.milliseconds(250))
    }

    func testDividingTwoSpansGivesTheirPlainRatio() {
        XCTAssertEqual(TimeSpan.seconds(9) / TimeSpan.seconds(3), 3, accuracy: 1e-9)
        XCTAssertEqual(TimeSpan.milliseconds(250) / TimeSpan.seconds(1), 0.25, accuracy: 1e-9)
    }

    func testComponentsSplitsWholeSecondsFromTheAttosecondRemainder() {
        let components = TimeSpan.milliseconds(1_250).components
        XCTAssertEqual(components.seconds, 1)
        XCTAssertEqual(components.attoseconds, 250_000_000_000_000_000)

        let whole = TimeSpan.seconds(4).components
        XCTAssertEqual(whole.seconds, 4)
        XCTAssertEqual(whole.attoseconds, 0)
    }

    func testTimeIntervalConvertsBackToFractionalSeconds() {
        XCTAssertEqual(TimeSpan.milliseconds(1_500).timeInterval, 1.5, accuracy: 1e-9)
        XCTAssertEqual(TimeSpan.zero.timeInterval, 0, accuracy: 1e-9)
    }

    /// `clamped(_:)` is what keeps a runaway calculation (say, a ratio blown up by a
    /// near-zero denominator elsewhere) from trapping the app instead of just producing a very
    /// long or very short `TimeSpan`.
    func testOutOfRangeOrNonFiniteDoublesClampInsteadOfTrapping() {
        XCTAssertEqual(TimeSpan.seconds(Double.infinity).totalNanoseconds, .max)
        XCTAssertEqual(TimeSpan.seconds(-Double.infinity).totalNanoseconds, .min)
        XCTAssertEqual(TimeSpan.seconds(Double.nan).totalNanoseconds, 0)
        XCTAssertEqual(TimeSpan.seconds(Double.greatestFiniteMagnitude).totalNanoseconds, .max)
    }

    /// The integer constructors used to multiply with `&*`, which wraps silently instead of
    /// trapping: `TimeSpan.seconds(Int64.max)` landed on a small *negative* span rather than a
    /// very large one, turning a bogus but obviously-too-big input into a timeout that looks valid
    /// but fires immediately. They (and `*`) now saturate like the `Double` path above.
    func testOutOfRangeIntegersSaturateInsteadOfWrappingNegative() {
        XCTAssertEqual(TimeSpan.seconds(Int64.max).totalNanoseconds, .max)
        XCTAssertEqual(TimeSpan.seconds(Int64.min).totalNanoseconds, .min)
        XCTAssertEqual(TimeSpan.milliseconds(Int64.max).totalNanoseconds, .max)
        XCTAssertEqual(TimeSpan.microseconds(Int64.max).totalNanoseconds, .max)

        // A value that doesn't even fit in Int64 to begin with (an oversized unsigned input).
        XCTAssertEqual(TimeSpan.nanoseconds(UInt64.max).totalNanoseconds, .max)
        XCTAssertEqual(TimeSpan.seconds(UInt64.max).totalNanoseconds, .max)

        // The integer `*` operator has the same shape of bug and the same fix.
        XCTAssertEqual((TimeSpan.seconds(1) * Int64.max).totalNanoseconds, .max)
        XCTAssertEqual((TimeSpan.seconds(1) * Int64.min).totalNanoseconds, .min)

        // An ordinary, representable value is untouched: saturation only kicks in once the exact
        // product genuinely doesn't fit.
        XCTAssertEqual(TimeSpan.seconds(1_000).totalNanoseconds, 1_000_000_000_000)
    }
}
