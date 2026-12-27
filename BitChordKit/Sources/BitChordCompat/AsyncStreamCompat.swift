import Foundation

// `AsyncStream.makeStream(of:bufferingPolicy:)` / `AsyncThrowingStream.makeStream(of:bufferingPolicy:)`
// (iOS 17+): a stream and its continuation, returned together instead of handed to a `build`
// closure. Built the same way Apple's own implementation is: the iOS 13+ closure initializer runs
// synchronously, so it can hand its continuation out through a `var` captured before the call.

public extension AsyncStream {
    /// `AsyncStream.makeStream(of:bufferingPolicy:)` (iOS 17+).
    static func compatMakeStream(
        of elementType: Element.Type = Element.self,
        bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded
    ) -> (stream: AsyncStream<Element>, continuation: AsyncStream<Element>.Continuation) {
        var continuation: Continuation!
        let stream = AsyncStream<Element>(elementType, bufferingPolicy: limit) { continuation = $0 }
        return (stream, continuation)
    }
}

public extension AsyncThrowingStream where Failure == Error {
    /// `AsyncThrowingStream.makeStream(of:bufferingPolicy:)` (iOS 17+).
    static func compatMakeStream(
        of elementType: Element.Type = Element.self,
        bufferingPolicy limit: Continuation.BufferingPolicy = .unbounded
    ) -> (stream: AsyncThrowingStream<Element, Error>, continuation: AsyncThrowingStream<Element, Error>.Continuation) {
        var continuation: Continuation!
        let stream = AsyncThrowingStream<Element, Error>(elementType, bufferingPolicy: limit) { continuation = $0 }
        return (stream, continuation)
    }
}
