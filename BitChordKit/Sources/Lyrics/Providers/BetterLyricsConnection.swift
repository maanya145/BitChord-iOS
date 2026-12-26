// Manages the user-verified BetterLyrics session without passing credentials through lyric preferences.
import BitChordCore
import Foundation
import Observation

enum BetterLyricsService {
    static let baseURL: URL? = {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "BETTER_LYRICS_HOST") as? String,
              !host.isEmpty, host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        return components.url
    }()

    // Neither the short-lived challenge response nor the session can follow a redirect.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
}

@MainActor
@Observable
public final class BetterLyricsConnection {
    public static let shared = BetterLyricsConnection()
    public static var challengeURL: URL? { BetterLyricsService.baseURL?.appending(path: "challenge") }

    private let keychain = KeychainStore()
    private let account: String
    @ObservationIgnored private var jwt: String?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var retryAfter = Date.distantPast
    public private(set) var expiresAt: Date?
    public var isConnected: Bool { (expiresAt ?? .distantPast) > Date() }

    private init() {
        account = "betterLyrics.session." + (BetterLyricsService.baseURL?.host ?? "")
        do {
            if let saved = try keychain.string(forKey: account) {
                if let expiry = Self.expiration(saved), expiry > Date() {
                    activate(saved, until: expiry)
                } else {
                    try keychain.removeValue(forKey: account)
                }
            }
        } catch let error as KeychainError where error.isUnavailable {
            DebugLog.d("BetterLyrics", "Keychain unavailable for session restoration")
        } catch {
            DebugLog.w("BetterLyrics", "Couldn't restore the verification session")
        }
    }

    // Read exp only for local expiry. The service authenticates every request.
    private static func expiration(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var encoded = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        struct Claims: Decodable { let exp: TimeInterval }
        guard let data = Data(base64Encoded: encoded),
              let claims = try? JSONDecoder().decode(Claims.self, from: data) else { return nil }
        return Date(timeIntervalSince1970: claims.exp)
    }

    private func activate(_ token: String, until expiry: Date) {
        expiryTask?.cancel()
        jwt = token
        expiresAt = expiry
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                guard self?.expiresAt == expiry else { return }
                self?.disconnect()
            } catch is CancellationError {
                return
            } catch {
                DebugLog.w("BetterLyrics", "Session expiration timer failed")
            }
        }
    }

    public func connect(challenge: String) async throws {
        struct Response: Decodable { let jwt: String }
        guard let url = BetterLyricsService.baseURL?.appending(path: "verify-turnstile"),
              !challenge.isEmpty, challenge.utf8.count <= 8192 else { throw URLError(.badURL) }
        do {
            let body = try JSONEncoder().encode(["token": challenge])
            let raw = try await LyricsHTTP(session: BetterLyricsService.session).postJSON(
                url, body: body, headers: ["Content-Type": "application/json"], deadline: 12
            )
            let token = try JSONDecoder().decode(Response.self, from: Data(raw.utf8)).jwt
            guard let expiry = Self.expiration(token), expiry > Date() else { throw URLError(.badServerResponse) }
            try Task.checkCancellation()
            do {
                try keychain.setString(token, forKey: account)
            } catch let error as KeychainError where error.isUnavailable {
                // Unsigned builds can still connect for this launch. Never persist the JWT in plaintext.
                DebugLog.w("BetterLyrics", "Keychain unavailable, using an in-memory session")
            }
            activate(token, until: expiry)
        } catch {
            if !Task.isCancelled { DebugLog.w("BetterLyrics", "Verification failed") }
            throw error
        }
    }

    public func disconnect() {
        expiryTask?.cancel()
        expiryTask = nil
        jwt = nil
        expiresAt = nil
        do {
            try keychain.removeValue(forKey: account)
        } catch {
            DebugLog.w("BetterLyrics", "Couldn't remove the saved session")
        }
    }

    var token: String? { isConnected && retryAfter <= Date() ? jwt : nil }

    func rejected(_ token: String, status: Int, reason: String?, retryIn: TimeInterval?) {
        guard jwt == token else { return }
        if status == 429 || reason == "rate_limited" {
            retryAfter = Date().addingTimeInterval(max(1, retryIn ?? 60))
        } else if status == 401 || (status == 403 && reason != "error") {
            disconnect()
        }
    }
}
