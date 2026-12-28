import Dispatch

/// A serial executor backed by a private serial `DispatchQueue`.
///
/// Stands in for `DispatchSerialQueue` and `DispatchQueue.asUnownedSerialExecutor()` (both iOS 17+).
/// The older `SerialExecutor` requirement (`enqueue(_: UnownedJob)`) has been back-deployed since
/// Swift concurrency's introduction, so an actor can still keep its blocking disk work off the
/// cooperative thread pool on iOS 15 and 16.
public final class DispatchQueueSerialExecutor: SerialExecutor, @unchecked Sendable {
    private let queue: DispatchQueue

    public init(label: String, qos: DispatchQoS = .unspecified) {
        queue = DispatchQueue(label: label, qos: qos)
    }

    public func enqueue(_ job: UnownedJob) {
        queue.async {
            job.runSynchronously(on: self.asUnownedSerialExecutor())
        }
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
        UnownedSerialExecutor(ordinary: self)
    }
}
