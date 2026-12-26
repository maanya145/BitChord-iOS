// Google Drive appDataFolder OAuth, REST v3 client, and cross-device Replay sync compatible with BitChord Android.
import AuthenticationServices
import BackgroundTasks
import BitChordCore
import CryptoKit
import Downloads
import Foundation
import Observation
import OSLog
import Replay
import Security
import UIKit
import zlib

private let driveLog = Logger(subsystem: "com.music.bitchord", category: "DriveSync")

// MARK: - Gzip Codec (zlib RFC 1952)

enum GzipCodec {
    static func compress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        var status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw NSError(
                domain: "GzipCodec",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: L10n.driveGzipCompressionInitFailed]
            )
        }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(64, data.count / 2))
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                try buffer.withUnsafeMutableBytes { outRaw in
                    guard let outPtr = outRaw.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    if status == Z_STREAM_ERROR {
                        throw NSError(
                            domain: "GzipCodec",
                            code: Int(status),
                            userInfo: [NSLocalizedDescriptionKey: L10n.driveGzipCompressionFailed]
                        )
                    }
                    let have = chunkSize - Int(stream.avail_out)
                    if have > 0 { output.append(outPtr, count: have) }
                }
            } while stream.avail_out == 0
        }
        return output
    }

    static func decompress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw NSError(
                domain: "GzipCodec",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: L10n.driveGzipDecompressionInitFailed]
            )
        }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: data.count * 3)
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                buffer.withUnsafeMutableBytes { outRaw in
                    guard let outPtr = outRaw.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let have = chunkSize - Int(stream.avail_out)
                    if have > 0 { output.append(outPtr, count: have) }
                }
                if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR {
                    throw NSError(
                        domain: "GzipCodec",
                        code: Int(status),
                        userInfo: [NSLocalizedDescriptionKey: L10n.driveGzipDecompressionFailed]
                    )
                }
            } while status != Z_STREAM_END && stream.avail_out == 0
        }
        return output
    }
}

// Keep automatic transfers off metered routes even if the network changes mid-upload.
private enum DriveTransfer {
    @TaskLocal static var unmeteredOnly = false

    static func request(_ original: URLRequest) -> URLRequest {
        guard unmeteredOnly else { return original }
        var request = original
        request.allowsCellularAccess = false
        request.allowsExpensiveNetworkAccess = false
        request.allowsConstrainedNetworkAccess = false
        return request
    }
}

// MARK: - Keychain Storage

private enum DriveKeychain {
    private static let service = "com.music.bitchord.drive"
    /// Session fallback so OAuth tokens remain usable even if Keychain lacks entitlements (e.g. unsigned Simulator builds returning -34018).
    private static var memoryFallback: [String: String] = [:]

    static func save(_ value: String, account: String) {
        memoryFallback[account] = value
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status != errSecSuccess {
            driveLog.error("DriveKeychain.save(\(account, privacy: .public)) failed with status \(status)")
        }
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let str = String(data: data, encoding: .utf8) {
            memoryFallback[account] = str
            return str
        }
        if status != errSecItemNotFound && status != errSecSuccess {
            driveLog.error("DriveKeychain.load(\(account, privacy: .public)) failed with status \(status)")
        }
        return memoryFallback[account]
    }

    static func delete(account: String) {
        memoryFallback.removeValue(forKey: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            driveLog.error("DriveKeychain.delete(\(account, privacy: .public)) failed with status \(status)")
        }
    }
}

// MARK: - OAuth (PKCE via ASWebAuthenticationSession)

/// Handles Google OAuth 2.0 PKCE sign-in, token refresh, and revocation for `drive.appdata` and `drive.file`.
@MainActor
final class DriveAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let appDataScope = "https://www.googleapis.com/auth/drive.appdata"
    static let fileScope = "https://www.googleapis.com/auth/drive.file"
    private static let combinedScope = "\(appDataScope) \(fileScope)"
    private static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"

    private static let accessTokenKey = "drive_access_token"
    private static let refreshTokenKey = "drive_refresh_token"
    private static let expiresAtKey = "drive_expires_at"
    private static let grantedScopeKey = "drive_granted_scope"
    /// Whether a Google Drive iOS OAuth Client ID is bundled or injected in the environment.
    nonisolated static var isConfigured: Bool {
        resolvedClientId() != nil
    }

    var hasFileScope: Bool {
        let raw = DriveKeychain.load(account: Self.grantedScopeKey)
            ?? UserDefaults.standard.string(forKey: "drive_backup_granted_scope")
        guard let raw else { return false }
        let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        return parts.contains(Self.fileScope) || parts.contains("https://www.googleapis.com/auth/drive")
    }

    /// Resolves the iOS OAuth Client ID from environment or Info.plist build configuration.
    nonisolated static func resolvedClientId() -> String? {
        if let env = ProcessInfo.processInfo.environment["GOOGLE_DRIVE_CLIENT_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty,
           !env.hasPrefix("$(") {
            return env
        }
        if let plist = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_DRIVE_CLIENT_ID") as? String {
            let trimmed = plist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("$(") {
                return trimmed
            }
        }
        return nil
    }

    static func redirectScheme(for clientId: String) -> String {
        let prefix = clientId.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps.\(prefix)"
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    func validAccessToken(requiringFileScope: Bool = false) async throws -> String {
        do {
            if requiringFileScope && !hasFileScope {
                throw NSError(domain: "DriveAuth", code: 401, userInfo: [NSLocalizedDescriptionKey: L10n.driveFolderAccessRequired])
            }
            if let token = DriveKeychain.load(account: Self.accessTokenKey),
               let expRaw = DriveKeychain.load(account: Self.expiresAtKey),
               let exp = Double(expRaw),
               Date().timeIntervalSince1970 < exp - 60 {
                return token
            }
            if let refresh = DriveKeychain.load(account: Self.refreshTokenKey),
               let clientId = Self.resolvedClientId() {
                let refreshed = try await refreshAccessToken(refreshToken: refresh, clientId: clientId)
                if requiringFileScope && !hasFileScope {
                    throw NSError(domain: "DriveAuth", code: 401, userInfo: [NSLocalizedDescriptionKey: L10n.driveFolderAccessRequired])
                }
                return refreshed
            }
            throw NSError(
                domain: "DriveAuth",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: L10n.driveSignInRequired]
            )
        } catch {
            driveLog.error("Unable to obtain valid access token: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Obtains a valid access token, prompting Google sign-in if stored credentials are missing or expired.
    func interactiveAccessToken(requiringFileScope: Bool = false) async throws -> String {
        do {
            return try await validAccessToken(requiringFileScope: requiringFileScope)
        } catch let err as NSError where err.code == 401 {
            return try await signIn(scope: Self.combinedScope, includeGrantedScopes: true)
        } catch {
            driveLog.error("Interactive Google Drive auth failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func signIn(scope requestedScope: String? = nil, includeGrantedScopes: Bool = false) async throws -> String {
        do {
            guard let clientId = Self.resolvedClientId() else {
                throw NSError(
                    domain: "DriveAuth",
                    code: 400,
                    userInfo: [
                        NSLocalizedDescriptionKey: L10n.driveUnavailable,
                    ]
                )
            }
            let verifier = Self.randomVerifier()
            let challenge = Self.codeChallenge(for: verifier)
            let scheme = Self.redirectScheme(for: clientId)
            let redirectURI = "\(scheme):/oauth2redirect"

            var components = URLComponents(string: Self.authEndpoint)!
            var queryItems = [
                URLQueryItem(name: "client_id", value: clientId),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: requestedScope ?? Self.combinedScope),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
            ]
            if includeGrantedScopes {
                queryItems.append(URLQueryItem(name: "include_granted_scopes", value: "true"))
            }
            components.queryItems = queryItems
            guard let authURL = components.url else {
                throw URLError(.badURL)
            }

            let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(
                    url: authURL,
                    callbackURLScheme: scheme
                ) { url, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: URLError(.cancelled))
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                if !session.start() {
                    driveLog.error("ASWebAuthenticationSession failed to start for Google Drive OAuth")
                    continuation.resume(
                        throwing: NSError(
                            domain: "DriveAuth",
                            code: 500,
                            userInfo: [
                                NSLocalizedDescriptionKey: L10n.driveSignInOpenFailed,
                            ]
                        )
                    )
                }
            }

            let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let err = items.first(where: { $0.name == "error" })?.value {
                throw NSError(
                    domain: "DriveAuth",
                    code: 403,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveGoogleSignInFailed(err)]
                )
            }
            guard let code = items.first(where: { $0.name == "code" })?.value else {
                throw NSError(
                    domain: "DriveAuth",
                    code: 400,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveMissingAuthCode]
                )
            }
            return try await exchangeCode(code: code, clientId: clientId, verifier: verifier, redirectURI: redirectURI)
        } catch {
            driveLog.error("Google Drive OAuth sign-in failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func revokeAndClear() async {
        let token = DriveKeychain.load(account: Self.refreshTokenKey) ?? DriveKeychain.load(account: Self.accessTokenKey)
        DriveKeychain.delete(account: Self.accessTokenKey)
        DriveKeychain.delete(account: Self.refreshTokenKey)
        DriveKeychain.delete(account: Self.expiresAtKey)
        DriveKeychain.delete(account: Self.grantedScopeKey)
        UserDefaults.standard.removeObject(forKey: "drive_backup_granted_scope")
        guard let token, var components = URLComponents(string: Self.revokeEndpoint) else { return }
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components.url else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        do {
            _ = try await URLSession.shared.data(for: req)
        } catch {
            driveLog.error("Failed to revoke Google Drive token: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func exchangeCode(code: String, clientId: String, verifier: String, redirectURI: String) async throws -> String {
        do {
            return try await requestToken(params: [
                "client_id": clientId,
                "code": code,
                "code_verifier": verifier,
                "redirect_uri": redirectURI,
                "grant_type": "authorization_code",
            ])
        } catch {
            driveLog.error("OAuth code exchange failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private func refreshAccessToken(refreshToken: String, clientId: String) async throws -> String {
        do {
            return try await requestToken(params: [
                "client_id": clientId,
                "refresh_token": refreshToken,
                "grant_type": "refresh_token",
            ])
        } catch {
            driveLog.error("OAuth token refresh failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private func requestToken(params: [String: String]) async throws -> String {
        do {
            var req = URLRequest(url: URL(string: Self.tokenEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var components = URLComponents()
            components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            req.httpBody = components.percentEncodedQuery?.data(using: .utf8)

            let (data, response) = try await URLSession.shared.data(for: DriveTransfer.request(req))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? L10n.driveTokenExchangeFailed
                throw NSError(
                    domain: "DriveAuth",
                    code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                    userInfo: [NSLocalizedDescriptionKey: text]
                )
            }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            guard let access = json["access_token"] as? String else {
                throw NSError(
                    domain: "DriveAuth",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveMissingAccessToken]
                )
            }
            let expiresIn = (json["expires_in"] as? Double) ?? 3600
            DriveKeychain.save(access, account: Self.accessTokenKey)
            DriveKeychain.save(String(Date().timeIntervalSince1970 + expiresIn), account: Self.expiresAtKey)
            if let refresh = json["refresh_token"] as? String {
                DriveKeychain.save(refresh, account: Self.refreshTokenKey)
            }
            if let scope = json["scope"] as? String, !scope.isEmpty {
                DriveKeychain.save(scope, account: Self.grantedScopeKey)
                UserDefaults.standard.set(scope, forKey: "drive_backup_granted_scope")
            }
            return access
        } catch {
            driveLog.error("OAuth token request failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Drive REST API v3

struct DriveFileInfo: Identifiable {
    let id: String
    let name: String
    let md5: String?
    let modifiedAt: String
    let sizeBytes: Int64
    let properties: [String: String]
}

struct DriveProfile {
    let email: String?
    let name: String?
}

/// Google Drive REST v3 client targeting both hidden `appDataFolder` and visible `drive.file` folders.
enum DriveApi {
    private static let apiBase = "https://www.googleapis.com/drive/v3"
    private static let uploadBase = "https://www.googleapis.com/upload/drive/v3"
    private static let fields = "id,name,md5Checksum,modifiedTime,size,appProperties"
    private static let folderMimeType = "application/vnd.google-apps.folder"

    static func profile(token: String) async throws -> DriveProfile {
        do {
            var components = URLComponents(string: "\(apiBase)/about")!
            components.queryItems = [URLQueryItem(name: "fields", value: "user(emailAddress,displayName)")]
            var req = URLRequest(url: components.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await execute(req)
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let user = root?["user"] as? [String: Any]
            return DriveProfile(
                email: user?["emailAddress"] as? String,
                name: user?["displayName"] as? String
            )
        } catch {
            driveLog.error("DriveApi.profile failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func listAll(token: String) async throws -> [DriveFileInfo] {
        try await listFiles(token: token, spaces: "appDataFolder", query: "trashed = false")
    }

    static func listFiles(token: String, spaces: String, query: String? = nil) async throws -> [DriveFileInfo] {
        do {
            var all: [DriveFileInfo] = []
            var pageToken: String?
            repeat {
                var components = URLComponents(string: "\(apiBase)/files")!
                var items = [
                    URLQueryItem(name: "spaces", value: spaces),
                    URLQueryItem(name: "fields", value: "nextPageToken,files(\(fields))"),
                    URLQueryItem(name: "pageSize", value: "200"),
                ]
                if let query, !query.isEmpty {
                    items.append(URLQueryItem(name: "q", value: query))
                }
                if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
                components.queryItems = items

                var req = URLRequest(url: components.url!)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (data, _) = try await execute(req)
                guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let files = root["files"] as? [[String: Any]] else {
                    throw URLError(.cannotParseResponse)
                }
                for item in files {
                    guard let parsed = parseFileInfo(from: item) else { throw URLError(.cannotParseResponse) }
                    all.append(parsed)
                }
                pageToken = root["nextPageToken"] as? String
            } while pageToken != nil
            return all
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw err
        } catch {
            driveLog.error("DriveApi.listFiles(\(spaces, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func findFolder(token: String, name: String, parentId: String? = nil) async throws -> String? {
        do {
            let escaped = name.replacingOccurrences(of: "'", with: "\\'")
            let parentClause = parentId.map { "'\($0)' in parents" } ?? "'root' in parents"
            let query = "mimeType = '\(folderMimeType)' and name = '\(escaped)' and \(parentClause) and trashed = false"
            let existing = try await listFiles(token: token, spaces: "drive", query: query)
            return existing.first?.id
        } catch {
            driveLog.error("DriveApi.findFolder(\(name, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func findOrCreateFolder(token: String, name: String, parentId: String? = nil) async throws -> String {
        do {
            if let existingId = try await findFolder(token: token, name: name, parentId: parentId) {
                return existingId
            }

            var components = URLComponents(string: "\(apiBase)/files")!
            components.queryItems = [URLQueryItem(name: "fields", value: "id,name")]
            var req = URLRequest(url: components.url!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let metadata: [String: Any] = [
                "name": name,
                "mimeType": folderMimeType,
                "parents": [parentId ?? "root"],
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: metadata)
            let (data, _) = try await execute(req)
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            guard let id = root["id"] as? String, !id.isEmpty else {
                throw NSError(
                    domain: "DriveApi",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveFolderCreateFailed(name)]
                )
            }
            return id
        } catch {
            driveLog.error("DriveApi.findOrCreateFolder(\(name, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func download(token: String, fileId: String) async throws -> Data {
        do {
            var components = URLComponents(string: "\(apiBase)/files/\(fileId)")!
            components.queryItems = [URLQueryItem(name: "alt", value: "media")]
            var req = URLRequest(url: components.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await execute(req)
            return data
        } catch {
            driveLog.error("DriveApi.download(\(fileId, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func downloadToFile(token: String, fileId: String, to destinationURL: URL) async throws {
        do {
            var components = URLComponents(string: "\(apiBase)/files/\(fileId)")!
            components.queryItems = [URLQueryItem(name: "alt", value: "media")]
            var req = URLRequest(url: components.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (tempURL, response) = try await URLSession.shared.download(for: req)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(http.statusCode) else {
                let errData = (try? Data(contentsOf: tempURL)) ?? Data()
                throw mapHttpError(statusCode: http.statusCode, data: errData)
            }
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
        } catch where Task.isCancelled || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        } catch {
            driveLog.error("DriveApi.downloadToFile(\(fileId, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func uploadGzip(
        token: String,
        name: String,
        existingId: String?,
        gzipData: Data,
        properties: [String: String]
    ) async throws -> DriveFileInfo {
        try await uploadMultipart(
            token: token,
            name: name,
            mimeType: "application/gzip",
            parentId: "appDataFolder",
            existingId: existingId,
            data: gzipData,
            properties: properties
        )
    }

    static func uploadMultipart(
        token: String,
        name: String,
        mimeType: String,
        parentId: String,
        existingId: String?,
        data payload: Data,
        properties: [String: String]
    ) async throws -> DriveFileInfo {
        do {
            let boundary = "BitChordBoundary-\(UUID().uuidString)"
            var metadata: [String: Any] = [
                "name": name,
                "mimeType": mimeType,
                "appProperties": properties,
            ]
            if existingId == nil {
                metadata["parents"] = [parentId]
            }
            let metaData = try JSONSerialization.data(withJSONObject: metadata)

            var body = Data()
            body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
            body.append(metaData)
            body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
            body.append(payload)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))

            let endpoint = existingId.map { "\(uploadBase)/files/\($0)" } ?? "\(uploadBase)/files"
            var components = URLComponents(string: endpoint)!
            components.queryItems = [
                URLQueryItem(name: "uploadType", value: "multipart"),
                URLQueryItem(name: "fields", value: fields),
            ]
            var req = URLRequest(url: components.url!)
            req.httpMethod = existingId == nil ? "POST" : "PATCH"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            let (data, _) = try await execute(req)
            let item = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            return parseFileInfo(from: item, fallbackId: existingId, fallbackName: name, fallbackSize: Int64(payload.count), fallbackProps: properties)
        } catch {
            driveLog.error("DriveApi.uploadMultipart(\(name, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Streams a local file to Google Drive via `uploadType=resumable` to avoid loading large audio files into memory.
    static func uploadResumableFile(
        token: String,
        fileURL: URL,
        name: String,
        mimeType: String,
        parentId: String,
        existingId: String?,
        properties: [String: String]
    ) async throws -> DriveFileInfo {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

            let endpoint = existingId.map { "\(uploadBase)/files/\($0)" } ?? "\(uploadBase)/files"
            var components = URLComponents(string: endpoint)!
            components.queryItems = [
                URLQueryItem(name: "uploadType", value: "resumable"),
                URLQueryItem(name: "fields", value: fields),
            ]
            var metadata: [String: Any] = [
                "name": name,
                "mimeType": mimeType,
                "appProperties": properties,
            ]
            if existingId == nil {
                metadata["parents"] = [parentId]
            }

            var initReq = URLRequest(url: components.url!)
            initReq.httpMethod = existingId == nil ? "POST" : "PATCH"
            initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            initReq.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
            initReq.setValue(String(fileSize), forHTTPHeaderField: "X-Upload-Content-Length")
            initReq.httpBody = try JSONSerialization.data(withJSONObject: metadata)

            let (_, initResponse) = try await execute(initReq)
            guard let location = initResponse.value(forHTTPHeaderField: "Location"),
                  let uploadURL = URL(string: location) else {
                throw NSError(
                    domain: "DriveApi",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveMissingUploadUrl]
                )
            }

            var putReq = URLRequest(url: uploadURL)
            putReq.httpMethod = "PUT"
            putReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            let (respData, putResponse) = try await URLSession.shared.upload(for: DriveTransfer.request(putReq), fromFile: fileURL)
            guard let http = putResponse as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw mapHttpError(statusCode: http.statusCode, data: respData)
            }
            let item = try JSONSerialization.jsonObject(with: respData) as? [String: Any] ?? [:]
            return parseFileInfo(from: item, fallbackId: existingId, fallbackName: name, fallbackSize: fileSize, fallbackProps: properties)
        } catch {
            driveLog.error("DriveApi.uploadResumableFile(\(name, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func delete(token: String, fileId: String) async throws {
        do {
            var req = URLRequest(url: URL(string: "\(apiBase)/files/\(fileId)")!)
            req.httpMethod = "DELETE"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try await execute(req)
        } catch {
            driveLog.error("DriveApi.delete(\(fileId, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func parseFileInfo(from item: [String: Any]) -> DriveFileInfo? {
        guard let id = item["id"] as? String,
              let name = item["name"] as? String else { return nil }
        return parseFileInfo(from: item, fallbackId: id, fallbackName: name, fallbackSize: 0, fallbackProps: [:])
    }

    private static func parseFileInfo(
        from item: [String: Any],
        fallbackId: String?,
        fallbackName: String,
        fallbackSize: Int64,
        fallbackProps: [String: String]
    ) -> DriveFileInfo {
        let sizeStr = item["size"] as? String
        let size = sizeStr.flatMap(Int64.init) ?? (item["size"] as? Int64) ?? fallbackSize
        return DriveFileInfo(
            id: (item["id"] as? String) ?? fallbackId ?? "",
            name: (item["name"] as? String) ?? fallbackName,
            md5: item["md5Checksum"] as? String,
            modifiedAt: (item["modifiedTime"] as? String) ?? "",
            sizeBytes: size,
            properties: item["appProperties"] as? [String: String] ?? fallbackProps
        )
    }

    private static func execute(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: DriveTransfer.request(req))
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw mapHttpError(statusCode: http.statusCode, data: data)
            }
            return (data, http)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw err
        } catch {
            driveLog.error("DriveApi HTTP request failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func mapHttpError(statusCode: Int, data: Data) -> NSError {
        if statusCode == 401 {
            return NSError(
                domain: "DriveApi",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: L10n.driveAuthExpired]
            )
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any] {
            let errors = err["errors"] as? [[String: Any]] ?? []
            let reason = errors.first?["reason"] as? String ?? ""
            if reason == "storageQuotaExceeded" || reason == "quotaExceeded" {
                return NSError(
                    domain: "DriveApi",
                    code: statusCode,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveStorageFull]
                )
            }
            if statusCode == 403 && (reason.localizedCaseInsensitiveContains("insufficient") || reason == "forbidden") {
                return NSError(
                    domain: "DriveApi",
                    code: 403,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveFolderPermissionRequired]
                )
            }
            if let message = err["message"] as? String, !message.isEmpty {
                return NSError(
                    domain: "DriveApi",
                    code: statusCode,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
        }
        let msg = String(data: data, encoding: .utf8) ?? L10n.driveHttpError(statusCode)
        return NSError(
            domain: "DriveApi",
            code: statusCode,
            userInfo: [NSLocalizedDescriptionKey: msg]
        )
    }
}

// MARK: - Sync Models & Compatibility Decoder

enum BackupFrequency: String, CaseIterable, Identifiable {
    case off = "OFF"
    case daily = "DAILY"
    case weekly = "WEEKLY"
    case monthly = "MONTHLY"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return L10n.off
        case .daily: return L10n.driveDaily
        case .weekly: return L10n.driveWeekly
        case .monthly: return L10n.driveMonthly
        }
    }

    var intervalSeconds: TimeInterval {
        switch self {
        case .off: return 0
        case .daily: return 86_400
        case .weekly: return 7 * 86_400
        case .monthly: return 30 * 86_400
        }
    }
}

struct DeviceManifest: Codable {
    var schema: Int = 1
    var deviceId: String
    var name: String
    var ownerInstall: String
    var updatedAt: Int64
    var versionName: String
    var months: [String: String]
    // Previous iOS backups contain Replay only.
    var settings: [String: SettingValue]?
}

struct RemoteDriveDevice: Identifiable {
    let deviceId: String
    let name: String
    let updatedAt: Date
    let monthCount: Int
    let sizeBytes: Int64
    let manifestFileId: String
    let revision: String
    let manifest: DeviceManifest
    var id: String { deviceId }
}

/// Read-only discovery shared by first connection, the device picker and Replay sync.
private struct DriveDeviceIndex {
    let manifests: [String: DriveFileInfo]
    let months: [String: [String: DriveFileInfo]]

    init(_ files: [DriveFileInfo]) throws {
        var manifests: [String: DriveFileInfo] = [:]
        var months: [String: [String: DriveFileInfo]] = [:]
        for file in files.sorted(by: { $0.modifiedAt < $1.modifiedAt }) {
            let kind = file.properties["kind"]
            guard kind == "device" || kind == "replay" else { continue }
            guard let id = file.properties["deviceId"], !id.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            if kind == "device" {
                manifests[id] = file
            } else if let month = file.properties["month"] {
                months[id, default: [:]][month] = file
            }
        }
        self.manifests = manifests
        self.months = months
    }

    func device(_ id: String, token: String) async throws -> RemoteDriveDevice {
        do {
            guard let file = manifests[id] else { throw CocoaError(.fileNoSuchFile) }
            let data = try await DriveApi.download(token: token, fileId: file.id)
            let manifest = try JSONDecoder().decode(DeviceManifest.self, from: GzipCodec.decompress(data))
            guard manifest.deviceId == id, manifest.schema == 1 else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = manifest.months.keys.reduce(file.sizeBytes) { $0 + (months[id]?[$1]?.sizeBytes ?? 0) }
            return RemoteDriveDevice(
                deviceId: id, name: manifest.name.isEmpty ? L10n.driveDeviceGeneric : manifest.name,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(manifest.updatedAt) / 1000),
                monthCount: manifest.months.count, sizeBytes: bytes, manifestFileId: file.id,
                revision: file.modifiedAt, manifest: manifest
            )
        } catch {
            driveLog.error("Reading Drive device failed: \(error.localizedDescription)")
            throw error
        }
    }

    func listening(for device: RemoteDriveDevice, token: String) async throws -> [ReplayStoredBucket] {
        do {
            var result: [ReplayStoredBucket] = []
            let decoder = JSONDecoder()
            for (month, hash) in device.manifest.months {
                guard ReplayMonth(key: month)?.key == month, let file = months[device.id]?[month] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let data = try await DriveApi.download(token: token, fileId: file.id)
                let raw = try GzipCodec.decompress(data)
                let bucket = try DriveBucketDecoder.decode(raw, using: decoder)
                guard bucket.month == month,
                      SHA256.hash(data: raw).map({ String(format: "%02x", $0) }).joined() == hash else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                result.append(bucket)
            }
            return result
        } catch {
            driveLog.error("Reading Drive listening history failed: \(error.localizedDescription)")
            throw error
        }
    }
}

/// Decodes monthly buckets written by both integer-ms clients (Android / BitChordKit) and float-ms iOS builds.
private enum DriveBucketDecoder {
    private struct FloatTrack: Codable {
        var id: String
        var title: String?
        var artist: String?
        var album: String?
        var albumId: String?
        var artistId: String?
        var art: String?
        var ms: Double?
        var plays: Int?
        var last: Double?
    }

    private struct FloatNameEntry: Codable {
        var name: String?
        var sub: String?
        var art: String?
        var id: String?
        var ms: Double?
        var plays: Int?
        var key: String?
    }

    private struct FloatBucket: Codable {
        var version: Int?
        var month: String
        var tracks: [FloatTrack]?
        var artists: [FloatNameEntry]?
        var albums: [FloatNameEntry]?
        var hours: [Double]?
        var days: [Int: Double]?
    }

    static func decode(_ data: Data, using decoder: JSONDecoder) throws -> ReplayStoredBucket {
        if let exact = try? decoder.decode(ReplayStoredBucket.self, from: data) {
            return exact
        }
        let fallback = try decoder.decode(FloatBucket.self, from: data)
        return ReplayStoredBucket(
            version: fallback.version ?? 1,
            month: fallback.month,
            tracks: (fallback.tracks ?? []).map {
                ReplayTrackEntry(
                    id: $0.id,
                    title: $0.title ?? "",
                    artist: $0.artist ?? "",
                    album: $0.album,
                    albumId: $0.albumId,
                    artistId: $0.artistId,
                    art: $0.art,
                    ms: Int64(($0.ms ?? 0).rounded()),
                    plays: $0.plays ?? 0,
                    last: Int64(($0.last ?? 0).rounded())
                )
            },
            artists: (fallback.artists ?? []).map {
                ReplayNameEntry(
                    name: $0.name ?? "",
                    sub: $0.sub,
                    art: $0.art,
                    id: $0.id,
                    ms: Int64(($0.ms ?? 0).rounded()),
                    plays: $0.plays ?? 0,
                    key: $0.key
                )
            },
            albums: (fallback.albums ?? []).map {
                ReplayNameEntry(
                    name: $0.name ?? "",
                    sub: $0.sub,
                    art: $0.art,
                    id: $0.id,
                    ms: Int64(($0.ms ?? 0).rounded()),
                    plays: $0.plays ?? 0,
                    key: $0.key
                )
            },
            hours: (0..<24).map { idx in
                let hours = fallback.hours ?? []
                return idx < hours.count ? Int64(hours[idx].rounded()) : 0
            },
            days: (fallback.days ?? [:]).mapValues { Int64($0.rounded()) }
        )
    }
}

// MARK: - Backup Manager

/// Coordinates Google Drive OAuth, automatic scheduled sync, peer bucket merging, and restore.
@Observable
@MainActor
final class DriveBackupManager {
    static let shared = DriveBackupManager()

    var accountEmail: String?
    var accountName: String?
    var frequency: BackupFrequency = .daily
    var overCellular: Bool = false
    var lastSyncAt: Date?
    var lastError: String?
    var deviceId: String?
    var deviceName: String = ""
    var installId: String = ""
    var isSyncing: Bool = false
    var statusText: String?
    var devices: [RemoteDriveDevice] = []
    var needsDevice: Bool { isConnected && deviceId == nil }
    var keepsLocalListening: Bool { needsDevice || lastSyncAt == nil }
    private(set) var deviceListError: String?
    var hasDownloadsFileScope: Bool = false

    private let authSession = DriveAuthSession()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let email = "drive_backup_email"
        static let name = "drive_backup_name"
        static let frequency = "drive_backup_frequency"
        static let cellular = "drive_backup_cellular"
        static let lastSync = "drive_backup_last_sync"
        static let deviceId = "drive_backup_device_id"
        static let deviceAccount = "drive_backup_device_account_hash"
        static let adoptedRevision = "drive_backup_adopted_revision"
        static let deviceName = "drive_backup_device_name"
        static let installId = "drive_backup_install_id"
    }

    private init() {
        accountEmail = defaults.string(forKey: Keys.email)
        accountName = defaults.string(forKey: Keys.name)
        if let rawFreq = defaults.string(forKey: Keys.frequency), let parsed = BackupFrequency(rawValue: rawFreq) {
            frequency = parsed
        }
        overCellular = defaults.bool(forKey: Keys.cellular)
        let ts = defaults.double(forKey: Keys.lastSync)
        lastSyncAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        if let savedID = defaults.string(forKey: Keys.deviceId), !savedID.isEmpty {
            deviceId = savedID
        }
        deviceName = defaults.string(forKey: Keys.deviceName) ?? Self.defaultDeviceName()
        if let existingInstall = defaults.string(forKey: Keys.installId), !existingInstall.isEmpty {
            installId = existingInstall
        } else {
            let created = UUID().uuidString
            installId = created
            defaults.set(created, forKey: Keys.installId)
        }
        hasDownloadsFileScope = authSession.hasFileScope
    }

    var isConnected: Bool { accountEmail != nil }

    private func syncScopeState() {
        hasDownloadsFileScope = authSession.hasFileScope
    }

    func accessToken(requiringFileScope: Bool = false, interactive: Bool = false) async throws -> String {
        do {
            let token = interactive
                ? try await authSession.interactiveAccessToken(requiringFileScope: requiringFileScope)
                : try await authSession.validAccessToken(requiringFileScope: requiringFileScope)
            syncScopeState()
            return token
        } catch {
            syncScopeState()
            driveLog.error("Failed getting Google Drive access token: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func authorizeDownloadsFolderAccess() async -> Bool {
        lastError = nil
        statusText = L10n.driveAuthorizingFolder
        defer { statusText = nil }
        do {
            _ = try await authSession.interactiveAccessToken(requiringFileScope: true)
            syncScopeState()
            guard hasDownloadsFileScope else {
                lastError = L10n.drivePermissionNotGranted
                return false
            }
            return true
        } catch {
            syncScopeState()
            driveLog.error("Failed authorizing My Drive folder scope: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
            return false
        }
    }

    func setFrequency(_ freq: BackupFrequency) {
        frequency = freq
        defaults.set(freq.rawValue, forKey: Keys.frequency)
    }

    func setOverCellular(_ enabled: Bool) {
        overCellular = enabled
        defaults.set(enabled, forKey: Keys.cellular)
    }

    func setDeviceName(_ name: String) {
        deviceName = name
        defaults.set(name, forKey: Keys.deviceName)
    }

    private static func accountHash(_ email: String) -> String {
        Data(SHA256.hash(data: Data(email.lowercased().utf8))).base64EncodedString()
    }

    /// Interactive token renewal can switch accounts. Never adopt or update a different Drive.
    private func replayToken(interactive: Bool) async throws -> String {
        do {
            let token = try await accessToken(interactive: interactive)
            let profile = try await DriveApi.profile(token: token)
            guard let email = profile.email, accountEmail?.caseInsensitiveCompare(email) == .orderedSame else {
                throw URLError(.userAuthenticationRequired)
            }
            return token
        } catch {
            driveLog.error("Checking Replay backup account failed: \(error.localizedDescription)")
            throw error
        }
    }

    private func clearSelection() {
        deviceId = nil
        lastSyncAt = nil
        defaults.removeObject(forKey: Keys.deviceId)
        defaults.removeObject(forKey: Keys.adoptedRevision)
        defaults.removeObject(forKey: Keys.lastSync)
    }

    private func selectDevice(_ id: String, name: String, adopting revision: String? = nil) {
        deviceId = id
        deviceName = name
        defaults.set(id, forKey: Keys.deviceId)
        defaults.set(name, forKey: Keys.deviceName)
        defaults.set(revision, forKey: Keys.adoptedRevision)
        lastSyncAt = nil
        defaults.removeObject(forKey: Keys.lastSync)
    }

    func connect(stats: ReplayListeningStats) async {
        guard !isConnected, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false; statusText = nil }
        lastError = nil
        statusText = L10n.driveConnecting
        do {
            let token = try await authSession.signIn()
            syncScopeState()
            let profile = try await DriveApi.profile(token: token)
            guard let email = profile.email, !email.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            // A saved selection belongs to one account. A pending choice survives relaunch
            // because the account is connected but there is no selected device ID.
            if defaults.string(forKey: Keys.deviceAccount) != Self.accountHash(email) {
                clearSelection()
            }
            accountEmail = email
            accountName = profile.name
            defaults.set(email, forKey: Keys.email)
            defaults.set(accountName, forKey: Keys.name)
            if needsDevice {
                try await discoverDevices(token: token)
                guard devices.isEmpty else { return }
                selectDevice(UUID().uuidString, name: deviceName)
            }
            try await performSync(token: token, stats: stats)
        } catch {
            syncScopeState()
            driveLog.error("Google Drive connect failed: \(error.localizedDescription, privacy: .public)")
            if needsDevice { deviceListError = error.localizedDescription }
            else { lastError = error.localizedDescription }
        }
    }

    private func discoverDevices(token: String) async throws {
        statusText = L10n.driveDevicesChecking
        deviceListError = nil
        do {
            let index = try DriveDeviceIndex(await DriveApi.listAll(token: token))
            var found: [RemoteDriveDevice] = []
            for id in index.manifests.keys {
                found.append(try await index.device(id, token: token))
            }
            devices = found.sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            driveLog.error("Drive device discovery failed: \(error.localizedDescription)")
            throw error
        }
    }

    func refreshDevices(interactive: Bool = false) async {
        guard isConnected, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false; statusText = nil }
        deviceListError = nil
        statusText = L10n.driveDevicesChecking
        do {
            let token = try await replayToken(interactive: interactive)
            try await discoverDevices(token: token)
        } catch {
            driveLog.error("Refreshing Drive devices failed: \(error.localizedDescription)")
            deviceListError = error.localizedDescription
        }
    }

    func chooseNewDevice(stats: ReplayListeningStats) async {
        guard needsDevice, !isSyncing, deviceListError == nil else { return }
        selectDevice(UUID().uuidString, name: deviceName)
        await syncNow(stats: stats)
    }

    func disconnect(stats: ReplayListeningStats) async {
        guard !isSyncing, let email = accountEmail else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            defaults.set(Self.accountHash(email), forKey: Keys.deviceAccount)
            deviceListError = nil
            await authSession.revokeAndClear()
            stats.replacePeerMonths([:])
            DriveDownloadsBackup.shared.resetOnDisconnect()
            accountEmail = nil
            accountName = nil
            hasDownloadsFileScope = false
            devices = []
            lastError = nil
            statusText = nil
            defaults.removeObject(forKey: Keys.email)
            defaults.removeObject(forKey: Keys.name)
        }
    }

    func syncNow(stats: ReplayListeningStats, downloadLibrary: DownloadLibrary? = nil) async {
        guard isConnected, !needsDevice, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        lastError = nil
        do {
            let token = try await replayToken(interactive: true)
            try await performSync(token: token, stats: stats)
        } catch {
            syncScopeState()
            driveLog.error("Google Drive sync failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
        statusText = nil
        if let downloadLibrary, hasDownloadsFileScope {
            await DriveDownloadsBackup.shared.backUpDownloads(library: downloadLibrary, interactive: true)
        }
    }

    // MARK: - Automatic Drive sync

    private static let backgroundID = "com.music.bitchord.drive-sync"
    @ObservationIgnored private var scheduleTracker: ChangeTracker?

    private struct Schedule: Equatable {
        let replay: Date?
        let downloads: Date?
        var next: Date? { [replay, downloads].compactMap { $0 }.min() }
    }

    private var schedule: Schedule {
        guard isConnected, frequency != .off, DriveAuthSession.isConfigured else {
            return Schedule(replay: nil, downloads: nil)
        }
        let songs = DriveDownloadsBackup.shared
        let interval = frequency.intervalSeconds
        func due(_ last: Date?) -> Date {
            last?.addingTimeInterval(interval) ?? .distantPast
        }
        return Schedule(
            replay: needsDevice ? nil : due(lastSyncAt),
            downloads: songs.autoBackupEnabled && hasDownloadsFileScope ? due(songs.lastCheckAt) : nil
        )
    }

    static func registerBackgroundSync() {
        guard !RootView.isUnitTestHost else { return }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundID, using: .main) { task in
            let work = Task { @MainActor in
                let manager = DriveBackupManager.shared
                var success = false
                defer {
                    manager.updateSchedule()
                    task.setTaskCompleted(success: success && !Task.isCancelled)
                }
                guard manager.schedule.next != nil else { success = true; return }
                guard !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable,
                      let app = SystemAppAccess.model() else { return }
                do {
                    // NWPathMonitor starts offline on a cold launch.
                    for _ in 0..<10 {
                        if app.network.status.isOnline { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    try Task.checkCancellation()
                    success = await manager.syncIfDue(in: app)
                } catch {
                    driveLog.debug("Drive sync expired during network startup")
                }
            }
            task.expirationHandler = { work.cancel() }
        }
        guard registered else {
            driveLog.error("Could not register Drive background sync")
            return
        }
        shared.scheduleTracker = ChangeTracker.track({ DriveBackupManager.shared.schedule }) { _ in
            DriveBackupManager.shared.updateSchedule()
        }
    }

    private func updateSchedule() {
        guard let next = schedule.next else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundID)
            return
        }
        let request = BGProcessingTaskRequest(identifier: Self.backgroundID)
        request.requiresNetworkConnectivity = true
        // Retry overdue work without repeatedly waking for a locked device or an expired grant.
        request.earliestBeginDate = next > Date() ? next : Date(timeIntervalSinceNow: 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            driveLog.warning("Unable to schedule Drive sync: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Launch catch-up and iOS background wakes share the same silent authorization and lock.
    @discardableResult
    func syncIfDue(in app: AppModel) async -> Bool {
        let songs = DriveDownloadsBackup.shared
        let now = Date()
        guard let next = schedule.next, next <= now else { return true }
        let network = app.network.status
        guard !Task.isCancelled, !isSyncing, !songs.isRunning, network.isOnline,
              overCellular || network.isMetered == false else { return false }
        isSyncing = true
        defer { isSyncing = false; statusText = nil }
        return await DriveTransfer.$unmeteredOnly.withValue(!overCellular) {
            do {
                // Verify the connected account even on a downloads-only wake.
                let token = try await replayToken(interactive: false)
                try Task.checkCancellation()
                if let date = schedule.replay, date <= now {
                    try await performSync(token: token, stats: app.replayStats)
                }
                try Task.checkCancellation()
                statusText = nil
                if let date = schedule.downloads, date <= now {
                    let current = app.network.status
                    guard current.isOnline, overCellular || current.isMetered == false else { return false }
                    await songs.backUpDownloads(library: app.downloadLibrary, interactive: false)
                    return !Task.isCancelled && songs.lastError == nil && (songs.lastCheckAt ?? .distantPast) >= now
                }
                return true
            } catch {
                driveLog.error("Automatic Drive sync deferred: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }
    }

    func restore(device: RemoteDriveDevice, stats: ReplayListeningStats) async {
        guard isConnected, device.id != deviceId, !isSyncing else { return }
        isSyncing = true
        lastError = nil
        statusText = L10n.driveRestoringDevice(device.name)
        defer { isSyncing = false; statusText = nil }
        do {
            let token = try await replayToken(interactive: true)
            let index = try DriveDeviceIndex(await DriveApi.listAll(token: token))
            let selected = try await index.device(device.id, token: token)
            guard selected.manifestFileId == device.manifestFileId, selected.revision == device.revision else {
                throw CocoaError(.fileReadCorruptFile)
            }
            // Verify the whole snapshot before touching local listening, settings or identity.
            let remote = try await index.listening(for: selected, token: token)
            var months = Dictionary(uniqueKeysWithValues: remote.map { ($0.month, $0) })
            if keepsLocalListening {
                for local in stats.exportAll() {
                    months[local.month] = months[local.month]?.retainingUnsynced(local) ?? local
                }
            }
            try Task.checkCancellation()
            try stats.importAll(Array(months.values))
            if let prefs = selected.manifest.settings, !prefs.isEmpty {
                AppSettings.shared.importPrefs(prefs, replacing: false)
                SearchHistory.shared.reload()
            }
            selectDevice(selected.id, name: selected.name, adopting: selected.revision)
            // The adopted device must no longer count as a peer, even if the next sync fails.
            stats.replacePeerMonths([:])
            try await performSync(token: token, stats: stats)
        } catch {
            driveLog.error("Failed to restore Drive device: \(error.localizedDescription)")
            lastError = error.localizedDescription
        }
    }

    func deleteRemoteDevice(_ device: RemoteDriveDevice) async {
        guard isConnected, !needsDevice, !isSyncing, device.id != deviceId else { return }
        isSyncing = true
        defer { isSyncing = false }
        lastError = nil
        statusText = L10n.driveRemovingDevice(device.name)
        defer { statusText = nil }
        do {
            let token = try await replayToken(interactive: true)
            let files = try await DriveApi.listAll(token: token)
            var idsToDelete = Set(
                files.filter { file in
                    file.properties["deviceId"] == device.deviceId
                        || file.id == device.manifestFileId
                        || file.name == "device-\(device.deviceId).json.gz"
                        || file.name.hasPrefix("replay-\(device.deviceId)-")
                }
                .map(\.id)
            )
            if !device.manifestFileId.isEmpty {
                idsToDelete.insert(device.manifestFileId)
            }
            for fileId in idsToDelete {
                do {
                    try await DriveApi.delete(token: token, fileId: fileId)
                } catch let err as NSError where err.code == 404 {
                    continue
                }
            }
            devices.removeAll { $0.deviceId == device.deviceId }
        } catch {
            driveLog.error("Failed to delete remote device: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    private func performSync(token: String, stats: ReplayListeningStats) async throws {
        guard isConnected, let myId = deviceId else { return }
        do {
            statusText = L10n.driveChecking
            let index = try DriveDeviceIndex(await DriveApi.listAll(token: token))
            // Another installation can take over a backup. Only the exact revision the user
            // confirmed may be claimed. A later hand-off needs a fresh choice before any writes.
            if let file = index.manifests[myId], file.modifiedAt != defaults.string(forKey: Keys.adoptedRevision) {
                let current = try await index.device(myId, token: token)
                let owner = current.manifest.ownerInstall
                if !owner.isEmpty && owner != installId {
                    clearSelection()
                    throw NSError(domain: "DriveSync", code: 409, userInfo: [
                        NSLocalizedDescriptionKey: L10n.driveDeviceConflict
                    ])
                }
            }
            let encoder = JSONEncoder()
            let localMonths = stats.exportAll()
            var monthHashes: [String: String] = [:]
            let myRemoteMonths = index.months[myId] ?? [:]
            for (idx, bucket) in localMonths.enumerated() {
                statusText = L10n.driveUploadingProgress(idx + 1, max(1, localMonths.count))
                let raw = try encoder.encode(bucket)
                let sha = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
                monthHashes[bucket.month] = sha
                let gz = try GzipCodec.compress(raw)
                let fileName = "replay-\(myId)-\(bucket.month).json.gz"
                _ = try await DriveApi.uploadGzip(
                    token: token,
                    name: fileName,
                    existingId: myRemoteMonths[bucket.month]?.id,
                    gzipData: gz,
                    properties: [
                        "kind": "replay",
                        "deviceId": myId,
                        "month": bucket.month,
                    ]
                )
            }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
            try Task.checkCancellation()
            let manifest = DeviceManifest(
                schema: 1,
                deviceId: myId,
                name: deviceName.isEmpty ? Self.defaultDeviceName() : deviceName,
                ownerInstall: installId,
                updatedAt: Int64(Date().timeIntervalSince1970 * 1000),
                versionName: version,
                months: monthHashes,
                settings: AppSettings.shared.exportPrefs()
            )
            let manifestRaw = try encoder.encode(manifest)
            let manifestGz = try GzipCodec.compress(manifestRaw)
            let existingManifest = index.manifests[myId]
            _ = try await DriveApi.uploadGzip(
                token: token,
                name: "device-\(myId).json.gz",
                existingId: existingManifest?.id,
                gzipData: manifestGz,
                properties: [
                    "kind": "device",
                    "deviceId": myId,
                ]
            )

            defaults.removeObject(forKey: Keys.adoptedRevision)
            statusText = L10n.driveDownloadingDevices
            let refreshed = try DriveDeviceIndex(await DriveApi.listAll(token: token))
            var remoteDevices: [RemoteDriveDevice] = []
            var peerBuckets: [String: [ReplayStoredBucket]] = [:]
            for id in refreshed.manifests.keys {
                let device = try await refreshed.device(id, token: token)
                remoteDevices.append(device)
                if id != myId {
                    peerBuckets[id] = try await refreshed.listening(for: device, token: token)
                }
            }
            deviceListError = nil
            stats.replacePeerMonths(peerBuckets)
            devices = remoteDevices.sorted { $0.updatedAt > $1.updatedAt }
            lastSyncAt = Date()
            defaults.set(lastSyncAt?.timeIntervalSince1970 ?? 0, forKey: Keys.lastSync)
        } catch {
            driveLog.error("Drive sync pipeline error: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func defaultDeviceName() -> String {
        UIDevice.current.name
    }
}
