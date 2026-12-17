// Persistent offline FIFO queue and retry flusher for failed Last.fm and ListenBrainz scrobbles.
import BitChordCore
import Foundation

public enum ScrobbleSubmissionOutcome: Sendable, Hashable {
    case sent
    case retryLater
    case rejectedPermanent
}

public struct PendingScrobble: Codable, Hashable, Sendable {
    public enum Service: String, Codable, Hashable, Sendable {
        case lastFM
        case listenBrainz
    }

    public var service: Service
    public var artist: String
    public var title: String
    public var album: String?
    public var durationSeconds: Int?
    public var timestamp: Int64

    public init(
        service: Service,
        artist: String,
        title: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        timestamp: Int64
    ) {
        self.service = service
        self.artist = artist
        self.title = title
        self.album = album
        self.durationSeconds = durationSeconds
        self.timestamp = timestamp
    }

    var listenBrainzSong: Song {
        Song(videoId: "queued", title: title, artist: artist, albumName: album)
    }
}

/// Stores offline/failed scrobble submissions to disk and replays them once connectivity returns.
public actor ScrobbleQueue {
    public static let maxEntries = 500

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "BitChord", directoryHint: .isDirectory)
            .appending(path: "pending_scrobbles.json", directoryHint: .notDirectory)
    }

    private let fileURL: URL
    private let maxEntries: Int
    private var entries: [PendingScrobble] = []
    private var loaded = false
    private var isFlushing = false
    private var pendingFlush: (@Sendable () async -> Void)?
    private var accountGenerations: [PendingScrobble.Service: Int] = [:]

    public init(fileURL: URL = ScrobbleQueue.defaultFileURL, maxEntries: Int = ScrobbleQueue.maxEntries) {
        self.fileURL = fileURL
        self.maxEntries = min(ScrobbleQueue.maxEntries, max(1, maxEntries))
    }

    public func pendingCount() async -> Int {
        loadIfNeeded()
        return entries.count
    }

    /// Generations live only in memory. A changed account discards only that service's listens.
    public func synchronizeAccount(_ service: PendingScrobble.Service, generation: Int) {
        loadIfNeeded()
        guard generation > accountGenerations[service, default: 0] else { return }
        accountGenerations[service] = generation
        entries.removeAll { $0.service == service }
        save()
    }

    public func enqueue(_ item: PendingScrobble, generation: Int = 0) async {
        loadIfNeeded()
        guard generation == accountGenerations[item.service, default: 0] else { return }
        guard !item.title.isEmpty else { return }
        if entries.contains(where: {
            $0.service == item.service
                && $0.timestamp == item.timestamp
                && $0.title == item.title
                && $0.artist == item.artist
        }) {
            return
        }
        entries.append(item)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        save()
        TrackLog.d("Scrobbling", "queued offline \(item.service.rawValue) scrobble (\(entries.count) pending)")
    }

    /// Replays queued scrobbles FIFO; stops per-provider when a transient failure is hit.
    @discardableResult
    public func flush(
        lastFM: LastFMClient? = nil,
        canSendLastFM: Bool = false,
        lastFMGeneration: Int = 0,
        listenBrainz: ListenBrainzClient? = nil,
        listenBrainzToken: String? = nil,
        canSendListenBrainz: Bool = false,
        listenBrainzGeneration: Int = 0
    ) async -> Int {
        loadIfNeeded()
        if isFlushing {
            pendingFlush = { [weak self] in
                _ = await self?.flush(
                    lastFM: lastFM, canSendLastFM: canSendLastFM, lastFMGeneration: lastFMGeneration,
                    listenBrainz: listenBrainz, listenBrainzToken: listenBrainzToken,
                    canSendListenBrainz: canSendListenBrainz, listenBrainzGeneration: listenBrainzGeneration
                )
            }
            return 0
        }
        guard !entries.isEmpty else { return 0 }
        isFlushing = true
        defer {
            isFlushing = false
            if let followUp = pendingFlush {
                pendingFlush = nil
                Task { await followUp() }
            }
        }

        var sentCount = 0
        var lastFMBlocked = !canSendLastFM || lastFM == nil
        let token = listenBrainzToken ?? ""
        var listenBrainzBlocked = !canSendListenBrainz || listenBrainz == nil || token.isEmpty

        // Snapshot the work, but mutate the live queue after each receipt. Enqueues may arrive
        // while a service request suspends this actor.
        for item in entries {
            let outcome: ScrobbleSubmissionOutcome
            switch item.service {
            case .lastFM:
                guard !lastFMBlocked, lastFMGeneration == accountGenerations[.lastFM, default: 0], let lastFM else { continue }
                outcome = await lastFM.scrobbleOutcome(
                    artist: item.artist, track: item.title, timestamp: item.timestamp,
                    album: item.album, durationSeconds: item.durationSeconds
                )
                if outcome == .retryLater { lastFMBlocked = true }
            case .listenBrainz:
                guard !listenBrainzBlocked, listenBrainzGeneration == accountGenerations[.listenBrainz, default: 0], let listenBrainz else { continue }
                outcome = await listenBrainz.submitFinishedOutcome(
                    token: token, song: item.listenBrainzSong,
                    startMs: item.timestamp * 1_000,
                    endMs: (item.timestamp + Int64(item.durationSeconds ?? 0)) * 1_000,
                    durationMsOverride: item.durationSeconds.map { Int64($0) * 1_000 }
                )
                if outcome == .retryLater { listenBrainzBlocked = true }
            }
            if outcome == .sent {
                sentCount += 1
                let generation = item.service == .lastFM ? lastFMGeneration : listenBrainzGeneration
                if generation == accountGenerations[item.service, default: 0],
                   let index = entries.firstIndex(of: item) {
                    entries.remove(at: index)
                    save()
                }
            }
        }

        return sentCount
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        do {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            let data = try Data(contentsOf: fileURL)
            entries = Array(try JSONDecoder().decode([PendingScrobble].self, from: data).suffix(maxEntries))
        } catch {
            TrackLog.w("Scrobbling", "failed reading pending scrobbles", error: error)
            entries = []
        }
    }

    private func save() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: [.atomic])
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            TrackLog.w("Scrobbling", "failed saving pending scrobbles", error: error)
        }
    }
}
