// Limits plain HTTP addon requests and redirects to this device and local networks.
import Foundation
import Network
import os

public enum AddonAddress {
    public enum Failure: LocalizedError, Hashable, Sendable {
        case invalid, httpsRequired

        public var errorDescription: String? {
            switch self {
            case .invalid: return "Enter a valid HTTP or HTTPS addon address."
            case .httpsRequired: return "Use HTTPS for public addons. HTTP is only allowed on this device or your local network."
            }
        }
    }

    public static func issue(for url: URL?) -> Failure? {
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host(percentEncoded: false), !host.isEmpty,
              url.port.map({ (1...65535).contains($0) }) ?? true else { return .invalid }
        if scheme == "https" { return nil }
        return isLocal(host) ? nil : .httpsRequired
    }

    // Match the literal host, never a DNS lookup that could change before the request.
    private static func isLocal(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, !name.contains("%") else { return false }
        if name.contains(":") {
            if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
            guard let ip = IPv6Address(name) else { return false }
            if ip == .loopback { return true }
            if ip.isIPv4Mapped, let mapped = ip.asIPv4 { return isLocal(mapped) }
            return ip.rawValue[0] & 0xfe == 0xfc
        }
        if let ip = IPv4Address(name) { return isLocal(ip) }
        guard name == "localhost" || name.hasSuffix(".localhost") || name.hasSuffix(".local") else {
            return false
        }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
        }
    }

    private static func isLocal(_ ip: IPv4Address) -> Bool {
        let bytes = ip.rawValue
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _), (172, 16...31), (192, 168), (100, 64...127): return true
        default: return false
        }
    }

    /// Use the caller's direct or proxied session and scope redirect checks to this task.
    public static func data(for request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        do {
            if let failure = issue(for: request.url) { throw failure }
            let redirects = Redirects()
            let result = try await session.data(for: request, delegate: redirects)
            // Declining a redirect returns the original 3xx response, even on a HEAD request.
            if let failure = redirects.blocked.withLock({ $0 }) { throw failure }
            return result
        } catch {
            if error is Failure { DebugLog.w("AddonAddress", "Blocked an addon address or redirect") }
            throw error
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let blocked = OSAllocatedUnfairLock<Failure?>(initialState: nil)

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let failure = AddonAddress.issue(for: request.url)
            if let failure { blocked.withLock { $0 = failure } }
            completionHandler(failure == nil ? request : nil)
        }
    }
}
