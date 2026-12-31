// Resilient CredentialStoring wrapper that falls back when Apple Keychain lacks entitlements (e.g. Simulator builds).

import Foundation
import OSLog

/// Stores credentials in ``KeychainStore`` when available, falling back cleanly when the host
/// returns ``KeychainError/isUnavailable`` (for example `-34018` `errSecMissingEntitlement` on
/// ad-hoc signed Simulator builds without a Development Team).
///
/// On physical devices, unavailable-keychain fallback stays in process memory so secrets are never
/// written unencrypted to disk. On Simulator only, fallback entries persist inside Application
/// Support (excluded from backups) so multi-account logins survive relaunches during development.
public final class ResilientCredentialStore: CredentialStoring, @unchecked Sendable {
    private let keychain: KeychainStore
    private let fallbackDirectory: URL?

    private struct FallbackState: Codable {
        var values: [String: Data] = [:]
        var deleted: Set<String> = []
    }

    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Keychain")
    private static let stateLock = NSLock()
    private static var stateByService: [String: FallbackState] = [:]
    private static var loadedServices: Set<String> = []
    private static var loggedUnavailableServices: Set<String> = []

    public init(
        service: String = KeychainStore.defaultService,
        accessGroup: String? = nil,
        fallbackDirectory: URL? = nil
    ) {
        self.keychain = KeychainStore(service: service, accessGroup: accessGroup)
        self.fallbackDirectory = fallbackDirectory
    }

    public func data(forKey key: String) throws -> Data? {
        if let override = authoritativeFallback(forKey: key) {
            return override
        }
        do {
            if let keychainData = try keychain.data(forKey: key) {
                return keychainData
            }
            return nil
        } catch let error as KeychainError where error.isUnavailable {
            logUnavailableOnce(error)
            return fallbackData(forKey: key)
        }
    }

    public func setData(_ data: Data?, forKey key: String) throws {
        do {
            try keychain.setData(data, forKey: key)
            clearFallbackOverride(forKey: key)
        } catch let error as KeychainError where error.isUnavailable {
            logUnavailableOnce(error)
            setFallbackData(data, forKey: key)
        }
    }

    private func logUnavailableOnce(_ error: KeychainError) {
        let shouldLog: Bool = Self.stateLock.withLock {
            Self.loggedUnavailableServices.insert(keychain.service).inserted
        }
        if shouldLog {
            Self.logger.warning("Keychain unavailable for \(self.keychain.service, privacy: .public) (\(String(describing: error), privacy: .public)); using fallback store")
        }
    }

    /// Returns a value stored when Keychain failed on write/delete so stale Keychain items never shadow newer fallback writes.
    private func authoritativeFallback(forKey key: String) -> Data?? {
        let fileURL = simulatorFallbackFileURL()
        return Self.stateLock.withLock {
            loadSimulatorFallbackIfNeededLocked(fileURL: fileURL)
            guard let state = Self.stateByService[keychain.service] else { return nil }
            if state.deleted.contains(key) { return .some(nil) }
            if let value = state.values[key] { return .some(value) }
            return nil
        }
    }

    private func fallbackData(forKey key: String) -> Data? {
        let fileURL = simulatorFallbackFileURL()
        return Self.stateLock.withLock {
            loadSimulatorFallbackIfNeededLocked(fileURL: fileURL)
            guard let state = Self.stateByService[keychain.service], !state.deleted.contains(key) else { return nil }
            return state.values[key]
        }
    }

    private func clearFallbackOverride(forKey key: String) {
        let fileURL = simulatorFallbackFileURL()
        Self.stateLock.withLock {
            loadSimulatorFallbackIfNeededLocked(fileURL: fileURL)
            var state = Self.stateByService[keychain.service] ?? FallbackState()
            let changed = state.values.removeValue(forKey: key) != nil || state.deleted.remove(key) != nil
            guard changed else { return }
            Self.stateByService[keychain.service] = state
            if let fileURL {
                saveSimulatorFallbackLocked(state, to: fileURL)
            }
        }
    }

    private func setFallbackData(_ data: Data?, forKey key: String) {
        let fileURL = simulatorFallbackFileURL()
        Self.stateLock.withLock {
            loadSimulatorFallbackIfNeededLocked(fileURL: fileURL)
            var state = Self.stateByService[keychain.service] ?? FallbackState()
            if let data {
                state.values[key] = data
                state.deleted.remove(key)
            } else {
                state.values.removeValue(forKey: key)
                state.deleted.insert(key)
            }
            Self.stateByService[keychain.service] = state
            if let fileURL {
                saveSimulatorFallbackLocked(state, to: fileURL)
            }
        }
    }

    private func simulatorFallbackFileURL() -> URL? {
        #if targetEnvironment(simulator)
        let dir = fallbackDirectory
            ?? URL.applicationSupportDirectory.appending(path: "BitChord", directoryHint: .isDirectory)
        let safeService = keychain.service.replacingOccurrences(of: "/", with: "_")
        return dir.appending(path: ".sim_credentials_\(safeService).json", directoryHint: .notDirectory)
        #else
        return nil
        #endif
    }

    private func loadSimulatorFallbackIfNeededLocked(fileURL: URL?) {
        guard let fileURL else { return }
        guard !Self.loadedServices.contains(keychain.service) else { return }
        Self.loadedServices.insert(keychain.service)
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }
        do {
            let raw = try Data(contentsOf: fileURL)
            if let decoded = try? JSONDecoder().decode(FallbackState.self, from: raw) {
                var merged = Self.stateByService[keychain.service] ?? FallbackState()
                for (k, v) in decoded.values where merged.values[k] == nil && !merged.deleted.contains(k) {
                    merged.values[k] = v
                }
                for d in decoded.deleted where merged.values[d] == nil {
                    merged.deleted.insert(d)
                }
                Self.stateByService[keychain.service] = merged
            } else if let legacy = try? JSONDecoder().decode([String: String].self, from: raw) {
                var merged = Self.stateByService[keychain.service] ?? FallbackState()
                for (k, b64) in legacy where merged.values[k] == nil && !merged.deleted.contains(k) {
                    if let value = Data(base64Encoded: b64) {
                        merged.values[k] = value
                    }
                }
                Self.stateByService[keychain.service] = merged
            }
        } catch {
            Self.logger.error("Failed reading simulator fallback credentials: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func saveSimulatorFallbackLocked(_ state: FallbackState, to fileURL: URL) {
        do {
            let manager = FileManager.default
            if state.values.isEmpty && state.deleted.isEmpty {
                if manager.fileExists(atPath: fileURL.path(percentEncoded: false)) {
                    try manager.removeItem(at: fileURL)
                }
                return
            }
            let dir = fileURL.deletingLastPathComponent()
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoded = try JSONEncoder().encode(state)
            try encoded.write(to: fileURL, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = fileURL
            try? mutableURL.setResourceValues(values)
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
        } catch {
            Self.logger.error("Failed writing simulator fallback credentials: \(error.localizedDescription, privacy: .public)")
        }
    }
}
