import Foundation

public extension Task where Success == Never, Failure == Never {
    /// Sleeps for `span`; throws `CancellationError` if the task is cancelled first.
    ///
    /// Stands in for `Task.sleep(for: Duration)` (iOS 16+). A zero or negative span returns after
    /// a cancellation check, as the standard one does.
    static func sleep(span: TimeSpan) async throws {
        if span.totalNanoseconds <= 0 {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(nanoseconds: UInt64(span.totalNanoseconds))
    }
}
