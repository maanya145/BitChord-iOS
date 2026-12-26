// Reads local DRM-free audio tracks from Apple Music / Media Library via MPMediaLibrary on opt-in.
import BitChordCore
import Downloads
import Foundation
import OSLog
#if canImport(MediaPlayer)
@preconcurrency import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif

private let mediaLibrarySyncLog = Logger(subsystem: "com.music.bitchord", category: "MediaLibrarySync")

/// Current authorization state for Apple Music / Media Library scanning.
enum MediaLibraryPermission: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

/// Queries local non-cloud, DRM-free `MPMediaItem` tracks and caches artwork into `DownloadStore`.
@MainActor
final class LocalMediaLibrarySync {
    static let shared = LocalMediaLibrarySync()

    private(set) var cachedSongs: [Song] = []
    private var lastSyncedAt: Date?

    private init() {}

    var permission: MediaLibraryPermission {
        #if canImport(MediaPlayer) && os(iOS)
        switch MPMediaLibrary.authorizationStatus() {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        @unknown default: return .unavailable
        }
        #else
        return .unavailable
        #endif
    }

    /// Prompts for Media Library permission (called only when the user enables the toggle).
    func requestPermission() async -> MediaLibraryPermission {
        #if canImport(MediaPlayer) && os(iOS)
        let current = permission
        if current != .notDetermined { return current }
        let status = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { result in
                continuation.resume(returning: result)
            }
        }
        switch status {
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unavailable
        }
        #else
        return .unavailable
        #endif
    }

    /// Clears the in-memory Media Library song snapshot (for example when turned off in settings).
    func clearCache() {
        cachedSongs = []
        lastSyncedAt = nil
    }

    /// Refreshes local tracks from `MPMediaQuery.songs()` when authorized, returning the resulting rows.
    func refreshIfAuthorized(store: DownloadStore, force: Bool = false) async -> [Song] {
        guard permission == .authorized else {
            cachedSongs = []
            return []
        }
        if !force, let lastSyncedAt, Date().timeIntervalSince(lastSyncedAt) < 15, !cachedSongs.isEmpty {
            return cachedSongs
        }
        let artworkDirectory = store.artworkDirectory
        let songs = await Task.detached(priority: .utility) {
            Self.scanAuthorizedLibrary(artworkDirectory: artworkDirectory)
        }.value
        cachedSongs = songs
        lastSyncedAt = Date()
        return songs
    }

    private nonisolated static func scanAuthorizedLibrary(artworkDirectory: URL) -> [Song] {
        #if canImport(MediaPlayer) && os(iOS)
        do {
            try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        } catch {
            mediaLibrarySyncLog.error("Failed preparing artwork dir for Media Library: \(error.localizedDescription, privacy: .public)")
        }

        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(value: false, forProperty: MPMediaItemPropertyIsCloudItem))
        guard let items = query.items, !items.isEmpty else { return [] }

        var songs: [Song] = []
        var seenIds = Set<String>()
        songs.reserveCapacity(items.count)

        for item in items {
            guard !item.hasProtectedAsset, let assetURL = item.assetURL else { continue }
            let id = assetURL.absoluteString
            guard seenIds.insert(id).inserted else { continue }

            let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawArtist = (item.artist ?? item.albumArtist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let album = (item.albumTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let durationSeconds = Int(item.playbackDuration.rounded())
            let durationText = durationSeconds > 0 ? DurationText.format(seconds: durationSeconds) : nil
            let addedSeconds = Int64(item.dateAdded.timeIntervalSince1970)
            let modifiedDate = item.lastPlayedDate ?? item.dateAdded
            let modifiedSeconds = Int64(modifiedDate.timeIntervalSince1970)
            let ext = assetURL.pathExtension.uppercased()
            let formatHint = ext.isEmpty ? nil : ext

            var thumbnailUrl: String?
            let artFile = artworkDirectory.appending(path: "ml_\(item.persistentID).jpg")
            if FileManager.default.fileExists(atPath: artFile.path(percentEncoded: false)) {
                thumbnailUrl = artFile.absoluteString
            } else if let image = item.artwork?.image(at: CGSize(width: 600, height: 600)),
                      let data = image.jpegData(compressionQuality: 0.88) {
                do {
                    try data.write(to: artFile, options: .atomic)
                    thumbnailUrl = artFile.absoluteString
                } catch {
                    mediaLibrarySyncLog.error("Failed writing Media Library artwork \(item.persistentID): \(error.localizedDescription, privacy: .public)")
                }
            }

            songs.append(
                Song(
                    videoId: id,
                    title: title.isEmpty ? L10n.localMusicUnknownTrack : title,
                    artist: rawArtist.isEmpty ? L10n.unknownArtist : rawArtist,
                    thumbnailUrl: thumbnailUrl,
                    durationText: durationText,
                    albumName: album.isEmpty ? nil : album,
                    localUri: id,
                    downloadFormat: formatHint,
                    localDateAddedSeconds: addedSeconds,
                    localDateModifiedSeconds: modifiedSeconds
                )
            )
        }
        return songs
        #else
        return []
        #endif
    }
}
