import Foundation
import os

/// A lock that guards a value, standing in for `OSAllocatedUnfairLock` (iOS 16+).
///
/// `os_unfair_lock` must not move once it is in use, so the lock lives in its own allocation.
public final class UnfairLock<State>: @unchecked Sendable {
    private let lockPointer: UnsafeMutablePointer<os_unfair_lock>
    private var state: State

    public init(initialState: State) {
        lockPointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lockPointer.initialize(to: os_unfair_lock())
        state = initialState
    }

    deinit {
        lockPointer.deinitialize(count: 1)
        lockPointer.deallocate()
    }

    /// Runs `body` with exclusive access to the guarded value.
    @discardableResult
    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        os_unfair_lock_lock(lockPointer)
        defer { os_unfair_lock_unlock(lockPointer) }
        return try body(&state)
    }

    /// Like ``withLock(_:)`` for a closure that isn't `Sendable`; the standard type spells this out.
    @discardableResult
    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        try withLock(body)
    }

    /// Runs `body` only if the lock is free right now; nil when another thread holds it.
    public func withLockIfAvailable<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard os_unfair_lock_trylock(lockPointer) else { return nil }
        defer { os_unfair_lock_unlock(lockPointer) }
        return try body(&state)
    }
}

public extension UnfairLock where State == Void {
    convenience init() { self.init(initialState: ()) }

    func lock() { os_unfair_lock_lock(lockPointer) }
    func unlock() { os_unfair_lock_unlock(lockPointer) }

    @discardableResult
    func withLock<R>(_ body: () throws -> R) rethrows -> R {
        lock()
        defer { unlock() }
        return try body()
    }
}
