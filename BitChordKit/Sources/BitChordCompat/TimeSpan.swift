import Foundation

/// A length of time, standing in for Swift's `Duration` (iOS 16+).
///
/// The call sites read as they did with `Duration` (`.seconds(5)`, `.milliseconds(350)`, `+`,
/// `min(_:_:)`, `.components`), so ported code changes only its type name.
public struct TimeSpan: Hashable, Comparable, Sendable {
    /// The span in nanoseconds. An `Int64` holds about 292 years.
    public var totalNanoseconds: Int64

    public init(nanoseconds: Int64) { self.totalNanoseconds = nanoseconds }

    public static let zero = TimeSpan(nanoseconds: 0)

    public static func seconds<T: BinaryInteger>(_ value: T) -> TimeSpan {
        TimeSpan(nanoseconds: Int64(value) &* 1_000_000_000)
    }

    public static func seconds(_ value: Double) -> TimeSpan {
        TimeSpan(nanoseconds: clamped(value * 1e9))
    }

    public static func milliseconds<T: BinaryInteger>(_ value: T) -> TimeSpan {
        TimeSpan(nanoseconds: Int64(value) &* 1_000_000)
    }

    public static func milliseconds(_ value: Double) -> TimeSpan {
        TimeSpan(nanoseconds: clamped(value * 1e6))
    }

    public static func microseconds<T: BinaryInteger>(_ value: T) -> TimeSpan {
        TimeSpan(nanoseconds: Int64(value) &* 1_000)
    }

    public static func microseconds(_ value: Double) -> TimeSpan {
        TimeSpan(nanoseconds: clamped(value * 1e3))
    }

    public static func nanoseconds<T: BinaryInteger>(_ value: T) -> TimeSpan {
        TimeSpan(nanoseconds: Int64(value))
    }

    /// The span in seconds.
    public var timeInterval: TimeInterval { Double(totalNanoseconds) / 1e9 }

    /// Whole seconds and the remainder in attoseconds, as `Duration.components` reports them.
    public var components: (seconds: Int64, attoseconds: Int64) {
        let seconds = totalNanoseconds / 1_000_000_000
        let remainder = totalNanoseconds % 1_000_000_000
        return (seconds, remainder * 1_000_000_000)
    }

    public static func < (lhs: TimeSpan, rhs: TimeSpan) -> Bool { lhs.totalNanoseconds < rhs.totalNanoseconds }
    public static func + (lhs: TimeSpan, rhs: TimeSpan) -> TimeSpan { TimeSpan(nanoseconds: lhs.totalNanoseconds &+ rhs.totalNanoseconds) }
    public static func - (lhs: TimeSpan, rhs: TimeSpan) -> TimeSpan { TimeSpan(nanoseconds: lhs.totalNanoseconds &- rhs.totalNanoseconds) }
    public static func += (lhs: inout TimeSpan, rhs: TimeSpan) { lhs = lhs + rhs }
    public static func -= (lhs: inout TimeSpan, rhs: TimeSpan) { lhs = lhs - rhs }

    public static func * <T: BinaryInteger>(lhs: TimeSpan, rhs: T) -> TimeSpan {
        TimeSpan(nanoseconds: lhs.totalNanoseconds &* Int64(rhs))
    }

    public static func * (lhs: TimeSpan, rhs: Double) -> TimeSpan {
        TimeSpan(nanoseconds: clamped(Double(lhs.totalNanoseconds) * rhs))
    }

    public static func / <T: BinaryInteger>(lhs: TimeSpan, rhs: T) -> TimeSpan {
        TimeSpan(nanoseconds: lhs.totalNanoseconds / Int64(rhs))
    }

    public static func / (lhs: TimeSpan, rhs: Double) -> TimeSpan {
        TimeSpan(nanoseconds: clamped(Double(lhs.totalNanoseconds) / rhs))
    }

    public static func / (lhs: TimeSpan, rhs: TimeSpan) -> Double {
        Double(lhs.totalNanoseconds) / Double(rhs.totalNanoseconds)
    }

    private static func clamped(_ value: Double) -> Int64 {
        guard value.isFinite else { return value > 0 ? .max : (value < 0 ? .min : 0) }
        if value >= Double(Int64.max) { return .max }
        if value <= Double(Int64.min) { return .min }
        return Int64(value)
    }
}

/// A monotonic clock that keeps counting while the device sleeps, standing in for
/// `ContinuousClock` (iOS 16+): `MonotonicClock.now`, and `-` between two instants.
public enum MonotonicClock {
    public struct Instant: Hashable, Comparable, Sendable {
        fileprivate var nanoseconds: UInt64

        public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.nanoseconds < rhs.nanoseconds }

        public static func - (lhs: Instant, rhs: Instant) -> TimeSpan {
            // Subtract in a signed domain so an earlier `lhs` gives a negative span, not a trap.
            let difference = Int64(bitPattern: lhs.nanoseconds &- rhs.nanoseconds)
            return TimeSpan(nanoseconds: difference)
        }

        public func advanced(by span: TimeSpan) -> Instant {
            Instant(nanoseconds: UInt64(bitPattern: Int64(bitPattern: nanoseconds) &+ span.totalNanoseconds))
        }

        public static func + (lhs: Instant, rhs: TimeSpan) -> Instant { lhs.advanced(by: rhs) }
    }

    /// Now, from the kernel's continuous clock (CLOCK_MONOTONIC on Apple platforms ticks through sleep).
    public static var now: Instant {
        Instant(nanoseconds: clock_gettime_nsec_np(CLOCK_MONOTONIC))
    }
}
