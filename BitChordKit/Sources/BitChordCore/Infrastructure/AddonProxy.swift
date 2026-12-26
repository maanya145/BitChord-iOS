// Stores network and add-on proxy routes and supplies isolated HTTP CONNECT and SOCKS5 sessions.
import Foundation
import Network

public struct AddonProxy: Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case inherit, direct, custom }
    public enum Transport: String, Codable, Sendable { case http, socks5 }
    public enum Failure: Error { case host, port, credentials, unavailable, rejected, unsupportedStream }

    public var mode: Mode
    public var transport: Transport = .http
    public var host = ""
    public var port = ""
    public var username = ""
    public var password = ""

    public init(mode: Mode) { self.mode = mode }

    private func endpoint() throws -> NWEndpoint {
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("["), name.hasSuffix("]") {
            name = String(name.dropFirst().dropLast())
            guard IPv6Address(name) != nil else { throw Failure.host }
        }
        if name.isEmpty || name.contains("%") { throw Failure.host }
        if IPv4Address(name) == nil && IPv6Address(name) == nil {
            if name.hasSuffix(".") { name.removeLast() }
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            guard !name.isEmpty, name.utf8.count <= 253, !name.allSatisfy({ $0.isNumber || $0 == "." }),
                  labels.allSatisfy({ label in
                      (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                      label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }) else { throw Failure.host }
        }
        guard port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = UInt16(port),
              number > 0, let service = NWEndpoint.Port(rawValue: number) else { throw Failure.port }
        guard username.isEmpty == password.isEmpty,
              !username.contains(":"), username.utf8.count <= 255, password.utf8.count <= 255,
              !(username + password).unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw Failure.credentials }
        return .hostPort(host: NWEndpoint.Host(name), port: service)
    }

    public func validate() throws {
        if mode == .custom { _ = try endpoint() }
    }

    fileprivate func makeSession() throws -> URLSession {
        let address = try endpoint()
        var proxy: ProxyConfiguration = switch transport {
        case .http: ProxyConfiguration(httpCONNECTProxy: address)
        case .socks5: ProxyConfiguration(socksv5Proxy: address)
        }
        proxy.allowFailover = false
        if !username.isEmpty { proxy.applyCredential(username: username, password: password) }
        let configuration = BitChordHTTP.makeConfiguration()
        configuration.urlCredentialStorage = nil
        configuration.proxyConfigurations = [proxy]
        return URLSession(configuration: configuration)
    }

    /// Probe the origin only. Never send an addon's token, query or authorization headers to test a draft.
    public func checkConnection(to destination: URL) async throws {
        do {
            guard mode == .custom, var origin = URLComponents(url: destination, resolvingAgainstBaseURL: false),
                  ["http", "https"].contains(origin.scheme?.lowercased()), origin.host?.isEmpty == false
            else { throw Failure.unavailable }
            origin.user = nil
            origin.password = nil
            origin.path = "/"
            origin.query = nil
            origin.fragment = nil
            guard let url = origin.url else { throw Failure.unavailable }
            let session = try makeSession()
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.httpMethod = "HEAD"
            let (_, response) = try await AddonAddress.data(for: request, using: session)
            try Task.checkCancellation()
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
            if status == 407 { throw Failure.rejected }
            // A 401/404/405 at the root is normal for a token- or GET-only addon.
            guard (200..<500).contains(status) else { throw Failure.unavailable }
        } catch {
            if !Task.isCancelled { DebugLog.w("AddonProxy", "Proxy connection check failed") }
            if (error as? URLError)?.code == .userAuthenticationRequired { throw Failure.rejected }
            throw error
        }
    }
}

/// A nil ID denotes the default for addons. Each override is keyed by the stable source ID,
/// never a URL, since independent sources can return links to the very same CDN.
public final class AddonProxyStore: @unchecked Sendable {
    public enum SaveResult: Sendable { case saved, sessionOnly }
    public static let shared = AddonProxyStore(isNetwork: false)
    public static let network = AddonProxyStore(isNetwork: true)
    private let isNetwork: Bool
    private let lock = NSLock()
    private let keychain = KeychainStore()
    private let defaults = UserDefaults.standard
    private var sessions: [String: URLSession] = [:]
    private var temporaryCredentials: [UUID: Credentials] = [:]

    private struct Record: Codable {
        let mode: AddonProxy.Mode
        let transport: AddonProxy.Transport
        let host: String
        let port: String
        let credentialID: UUID?
        let sessionOnly: Bool?
    }

    private struct Credentials: Codable {
        let username: String
        let password: String
    }

    private init(isNetwork: Bool) { self.isNetwork = isNetwork }

    /// An unreadable saved route must still prevent AVFoundation from going direct.
    public static var requiresRoutedMedia: Bool {
        network.defaults.object(forKey: network.key(nil)) != nil
    }

    private func key(_ id: String?) -> String {
        if isNetwork { return "networkProxy.default" }
        return id.map { "addonProxy.source." + $0 } ?? "addonProxy.default"
    }

    private func record(_ id: String?) throws -> Record? {
        guard let stored = defaults.object(forKey: key(id)) else { return nil }
        guard let data = stored as? Data else { throw AddonProxy.Failure.unavailable }
        return try JSONDecoder().decode(Record.self, from: data)
    }

    private func read(_ id: String?, includeCredentials: Bool = true) throws -> AddonProxy {
        guard let record = try record(id) else { return AddonProxy(mode: isNetwork ? .direct : .inherit) }
        var result = AddonProxy(mode: record.mode)
        result.transport = record.transport
        result.host = record.host
        result.port = record.port
        if includeCredentials, let token = record.credentialID {
            let pair: Credentials
            if record.sessionOnly == true {
                // The route must remain mandatory after restart, even though
                // the user has to supply its credentials again.
                guard let temporary = temporaryCredentials[token] else { throw AddonProxy.Failure.credentials }
                pair = temporary
            } else {
                do {
                    guard let data = try keychain.data(forKey: "addonProxy." + token.uuidString) else {
                        throw AddonProxy.Failure.credentials
                    }
                    pair = try JSONDecoder().decode(Credentials.self, from: data)
                } catch let error as KeychainError where error.isUnavailable {
                    // Keep the saved route intact. The editor can offer re-entry
                    // without resetting the proxy or allowing direct traffic.
                    throw AddonProxy.Failure.credentials
                }
            }
            result.username = pair.username
            result.password = pair.password
        }
        return result
    }

    public func settings(for id: String?, includeCredentials: Bool = true) throws -> AddonProxy {
        try lock.withLock { try read(id, includeCredentials: includeCredentials) }
    }

    @discardableResult
    public func save(_ draft: AddonProxy, for id: String?) throws -> SaveResult {
        guard !isNetwork || (id == nil && draft.mode != .inherit) else { throw AddonProxy.Failure.unavailable }
        try draft.validate()
        let (stale, result) = try lock.withLock { () throws -> (URLSession?, SaveResult) in
            // Only an explicit save can replace a damaged record. Requests must still fail closed.
            let old = try? record(id)
            let name = key(id)
            let credentialID = draft.mode == .custom && !draft.username.isEmpty ? UUID() : nil
            var result = SaveResult.saved
            if draft.mode == (isNetwork ? .direct : .inherit) {
                defaults.removeObject(forKey: name)
            } else {
                if let credentialID {
                    let pair = Credentials(username: draft.username, password: draft.password)
                    let data = try JSONEncoder().encode(pair)
                    if try !keychain.setDataIfAvailable(data, forKey: "addonProxy." + credentialID.uuidString) {
                        temporaryCredentials[credentialID] = pair
                        result = .sessionOnly
                    }
                }
                let route = Record(mode: draft.mode, transport: draft.transport,
                                   host: draft.mode == .custom ? draft.host.trimmingCharacters(in: .whitespacesAndNewlines) : "",
                                   port: draft.mode == .custom ? draft.port : "", credentialID: credentialID,
                                   sessionOnly: result == .sessionOnly ? true : nil)
                defaults.set(try JSONEncoder().encode(route), forKey: name)
            }
            if let token = old?.credentialID {
                if old?.sessionOnly == true {
                    temporaryCredentials.removeValue(forKey: token)
                } else {
                    do { try keychain.removeValue(forKey: "addonProxy." + token.uuidString) }
                    catch { DebugLog.w("AddonProxy", "Could not remove a retired proxy credential") }
                }
            }
            return (sessions.removeValue(forKey: name), result)
        }
        stale?.invalidateAndCancel()
        return result
    }

    /// Nil is an intentional direct route. An unreadable or invalid route always throws.
    public func session(for id: String?) throws -> URLSession? {
        try lock.withLock {
            let owner: String?
            if let id, let override = try record(id), override.mode != .inherit {
                owner = id
            } else {
                owner = nil
            }
            let name = key(owner)
            if let session = sessions[name] { return session }
            let route = try read(owner)
            if route.mode == .inherit {
                guard !isNetwork else { throw AddonProxy.Failure.unavailable }
                return try Self.network.session(for: nil)
            }
            guard route.mode == .custom else { return nil }
            let session = try route.makeSession()
            sessions[name] = session
            return session
        }
    }
}

extension URLSession {
    /// Resolve at request time so long-lived clients pick up edits. Keep injected transports intact.
    public func musicSession() throws -> URLSession {
        guard self === BitChordHTTP.session else { return self }
        return try AddonProxyStore.network.session(for: nil) ?? self
    }
}

extension ResolvedStream {
    public func routedProxySession() throws -> URLSession? {
        switch origin {
        case .local, .networkShare: return nil
        case .addon: return try AddonProxyStore.shared.session(for: sourceConfigId)
        case .youtube, .jioSaavn, .module: return try AddonProxyStore.network.session(for: nil)
        }
    }

    public func addonProxySession() throws -> URLSession? {
        guard origin == .addon else { return nil }
        return try routedProxySession()
    }
}
