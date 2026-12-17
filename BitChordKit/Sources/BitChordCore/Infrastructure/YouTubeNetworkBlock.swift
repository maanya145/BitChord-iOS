import Foundation

public enum YouTubeNetworkError: Error, Equatable, Sendable, LocalizedError {
    case blocked(retryAt: Date)

    public var errorDescription: String? { "YouTube is limiting this network" }
}

/// A network-wide refusal, shared by player requests and ancillary YouTube work.
/// Only a player request can probe recovery; browse/search successes say nothing about it.
public actor YouTubeNetworkBlock {
    public static let shared = YouTubeNetworkBlock()

    private let now: @Sendable () -> Date
    private var failures = 0
    private var retryAt: Date?
    private var probe: UUID?
    private var recoveryProbe: (@Sendable (String) async -> Void)?
    private var recoveryVideoId: String?
    private var recoveryTask: Task<Void, Never>?
    private var refusedSongs: Set<String> = []

    /// Distinct songs every YouTube client must refuse, with no song served in between, before
    /// ``refusing`` turns on. One refused song is ordinary (a region-locked or removed upload) and
    /// two can be the same locked album; a DNS filter or VPN refuses nearly every song.
    public static let refusalHintSongs = 3

    /// YouTube keeps calling songs unavailable or region-locked on this network, which a VPN or DNS
    /// filter can cause. Unlike a block page this only informs: playback goes on as before.
    public private(set) var refusing = false

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public var cooldown: Date? { retryAt }

    public static func isBlock(status: Int, url: URL?, body: Data) -> Bool {
        guard status == 403 || status == 429, let host = url?.host?.lowercased(),
              ["youtube.com", "youtube-nocookie.com", "google.com", "googleapis.com"].contains(where: {
                  host == $0 || host.hasSuffix(".\($0)")
              }) else { return false }
        let text = String(decoding: body, as: UTF8.self).lowercased()
        return text.contains("<title>sorry...</title>") || text.contains("unusual traffic") || text.contains("/sorry/")
    }

    @discardableResult
    public func recordBlock(body: Data) -> YouTubeNetworkError {
        if retryAt == nil {
            DebugLog.w("YouTubeNetwork", "YouTube is blocking this network; first reply: \(String(String(decoding: body, as: UTF8.self).prefix(120)))")
        }
        // Concurrent requests already in flight must not keep extending a live cooldown.
        if retryAt == nil || retryAt! <= now() { backOff() }
        scheduleRecovery()
        return .blocked(retryAt: retryAt!)
    }

    /// A block page on browse, search or next. It can start the first pause, but only a player
    /// probe extends one: a search landing as the cooldown expires must not take the probe's turn.
    @discardableResult
    public func recordAncillaryBlock() -> YouTubeNetworkError {
        if retryAt == nil {
            DebugLog.w("YouTubeNetwork", "YouTube is blocking this network; first seen on a non-player request")
            backOff()
        }
        scheduleRecovery()
        return .blocked(retryAt: retryAt!)
    }

    /// Installed when the stream resolver is created, before any song needs a YouTube stream.
    public func setRecoveryProbe(_ action: @escaping @Sendable (String) async -> Void) {
        recoveryProbe = action
        scheduleRecovery()
    }

    /// A player or next request supplies the song to probe, including a radio-only session.
    public func setRecoveryVideoId(_ videoId: String) {
        recoveryVideoId = videoId
        scheduleRecovery()
    }

    private func scheduleRecovery() {
        guard retryAt != nil, recoveryProbe != nil, recoveryVideoId != nil, recoveryTask == nil else { return }
        recoveryTask = Task {
            defer { recoveryTask = nil }
            while !Task.isCancelled {
                do { try await waitForCooldown() } catch { return }
                guard retryAt != nil, let videoId = recoveryVideoId else { return }
                await recoveryProbe?(videoId)
                // A transport/preparation failure still needs a pause before the next probe.
                if let retryAt, retryAt <= now(), probe == nil { backOff() }
            }
        }
    }

    private func backOff() {
        let seconds = min(600, 30 * pow(2, Double(min(failures, 5))))
        failures += 1
        retryAt = now().addingTimeInterval(seconds)
        DebugLog.w("YouTubeNetwork", "YouTube network block: waiting \(Int(seconds))s before one player probe")
    }

    /// Claims the sole probe after a block's cooldown. Call before preparing visitor/token data.
    @discardableResult
    public func beginPlayer() throws -> UUID? {
        guard let retryAt else { return nil }
        guard now() >= retryAt, probe == nil else { throw YouTubeNetworkError.blocked(retryAt: retryAt) }
        let token = UUID()
        probe = token
        return token
    }

    /// The probe may walk past an ordinary client refusal, but a new block page stops it.
    public func checkPlayer(probe token: UUID?) throws {
        guard let retryAt else { return }
        guard let token, probe == token, now() >= retryAt else {
            throw YouTubeNetworkError.blocked(retryAt: retryAt)
        }
    }

    public func playerSucceeded() {
        if retryAt != nil { DebugLog.d("YouTubeNetwork", "YouTube network block cleared by player HTTP 200") }
        retryAt = nil
        failures = 0
        probe = nil
    }

    public func playerFailed(probe token: UUID?) {
        guard let token, probe == token else { return }
        probe = nil
        if let retryAt, retryAt <= now() { backOff() }
    }

    /// Every client refused `videoId` as unavailable or region-locked.
    public func recordRefusal(videoId: String) {
        guard !refusing else { return }
        refusedSongs.insert(videoId)
        guard refusedSongs.count >= Self.refusalHintSongs else { return }
        refusing = true
        DebugLog.w("YouTubeNetwork", "YouTube refused \(refusedSongs.count) songs in a row on this network; a VPN or DNS filter may be the cause")
    }

    /// YouTube served a playable stream: the refusal streak is over.
    public func recordServed() {
        if refusing { DebugLog.d("YouTubeNetwork", "YouTube served a song again; refusal hint cleared") }
        refusing = false
        refusedSongs = []
    }

    /// A pending song may try the one player probe when this returns.
    public func waitForCooldown(onUpdate: @Sendable (Date) async -> Void = { _ in }) async throws {
        while let retryAt, now() < retryAt || probe != nil {
            await onUpdate(retryAt)
            try await Task.sleep(for: .seconds(min(1, max(0.05, retryAt.timeIntervalSince(now())))))
        }
        try Task.checkCancellation()
    }

    /// Radio, links and speculative preparation wait until a player proves recovery.
    public func waitForRecovery() async throws {
        while retryAt != nil { try await Task.sleep(for: .seconds(1)) }
        try Task.checkCancellation()
    }
}
