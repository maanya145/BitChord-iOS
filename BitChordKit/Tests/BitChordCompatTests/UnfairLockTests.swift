import XCTest
@testable import BitChordCompat

/// `UnfairLock` stands in for `OSAllocatedUnfairLock` (iOS 16+). The risk isn't that it fails to
/// compile — it's that it fails to actually serialize access, so two threads that both think they
/// hold it quietly corrupt whatever it's guarding. These drive real concurrent access from many
/// threads at once and check the arithmetic came out exactly right, which a single-threaded test,
/// or just reading the code, can't tell you.
final class UnfairLockTests: XCTestCase {

    func testManyThreadsIncrementingThroughTheLockNeverLoseAnUpdate() {
        let counter = UnfairLock(initialState: 0)
        let iterations = 2_000
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            counter.withLock { $0 += 1 }
        }
        XCTAssertEqual(counter.withLock { $0 }, iterations)
    }

    func testWithLockHandsBackTheBodysReturnValueAndLeavesTheMutationInPlace() {
        let state = UnfairLock(initialState: ["a"])
        let countAfterAppending = state.withLock { box -> Int in
            box.append("b")
            return box.count
        }
        XCTAssertEqual(countAfterAppending, 2)
        XCTAssertEqual(state.withLock { $0 }, ["a", "b"])
    }

    func testWithLockUncheckedBehavesLikeWithLock() {
        let state = UnfairLock(initialState: 10)
        let doubled = state.withLockUnchecked { value -> Int in
            value *= 2
            return value
        }
        XCTAssertEqual(doubled, 20)
        XCTAssertEqual(state.withLock { $0 }, 20)
    }

    func testWithLockIfAvailableFailsWhileAnotherThreadHoldsItAndSucceedsOnceFree() {
        let lock = UnfairLock(initialState: 0)
        let holding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)

        DispatchQueue(label: "UnfairLockTests.holder").async {
            lock.withLock { _ in
                holding.signal() // tell the test thread the lock is now held
                release.wait() // and don't let go until it says so
            }
        }

        holding.wait()
        XCTAssertNil(lock.withLockIfAvailable { $0 }, "another thread holds the lock; this must not block or succeed")

        release.signal()
        // A blocking `withLock` only returns once the holder above has actually unlocked, so this
        // proves the lock was really released rather than `withLockIfAvailable` having just missed it.
        lock.withLock { $0 += 1 }
        XCTAssertEqual(lock.withLock { $0 }, 1)
    }

    func testTheVoidStateConvenienceInitializerSerializesAccessToExternalState() {
        let lock = UnfairLock()
        var counter = 0
        DispatchQueue.concurrentPerform(iterations: 2_000) { _ in
            lock.withLock {
                counter += 1
            }
        }
        XCTAssertEqual(counter, 2_000)
    }

    func testPlainLockAndUnlockOnTheVoidStateLockAlsoSerializeAccess() {
        let lock = UnfairLock()
        var counter = 0
        DispatchQueue.concurrentPerform(iterations: 2_000) { _ in
            lock.lock()
            counter += 1
            lock.unlock()
        }
        XCTAssertEqual(counter, 2_000)
    }
}
