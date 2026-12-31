// Keeps imported Spotify playlists and on-device Local Music playlists in separate files.

import BitChordCore
import Downloads
import Foundation
import Observation
import os

private let localPlaylistLog = Logger(subsystem: "com.music.bitchord", category: "LocalPlaylistStore")

/// Local storage for imported playlists and playlists of device files.
@MainActor
@Observable
final class LocalPlaylistStore {
    struct LocalPlaylist: Codable, Hashable, Identifiable, Sendable {
        let id: String
        var title: String
        var thumbnailUrl: String?
        var songs: [Song]

        var browseId: String { LocalBrowseID.playlistPrefix + id }
    }

    /// Store stable import IDs and Media Library asset IDs, never sandbox paths.
    struct DevicePlaylist: Codable, Identifiable, Hashable {
        static let likedID = "liked"
        var id = UUID().uuidString
        var title: String
        var songIDs: [String] = []

        var isLiked: Bool { id == Self.likedID }
        var displayTitle: String { isLiked ? L10n.likedMusic : title }
    }

    // The built-in playlist keeps a stable ID across language changes, including when empty.
    private(set) var devicePlaylists = [DevicePlaylist(id: DevicePlaylist.likedID, title: "")]
    private(set) var likedDeviceIDs = Set<String>()
    @ObservationIgnored var onDeviceLikesChanged: ((Set<String>) -> Void)?
    private(set) var playlists: [LocalPlaylist] = []
    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private var importLoadError: Error?

    init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageURL = appSupport.appendingPathComponent("BitChord", isDirectory: true)
                .appendingPathComponent("local_playlists.json")
        }
        load()
        do {
            if FileManager.default.fileExists(atPath: deviceURL.path) {
                let saved = try JSONDecoder().decode([DevicePlaylist].self, from: Data(contentsOf: deviceURL))
                if let liked = saved.first(where: \.isLiked) {
                    devicePlaylists[0].songIDs = liked.songIDs
                    likedDeviceIDs = Set(liked.songIDs)
                }
                devicePlaylists.append(contentsOf: saved.filter { !$0.isLiked })
            }
        } catch {
            deviceStoreReadable = false
            localPlaylistLog.error("Failed to load device playlists: \(error.localizedDescription, privacy: .public)")
        }
    }

    // Android's OfflinePlaylists are independent of imported playlists and the signed-in account.
    @ObservationIgnored private var deviceStoreReadable = true
    private var deviceURL: URL {
        storageURL.deletingLastPathComponent().appending(path: "offline_playlists.json")
    }

    static func isDeviceSong(_ song: Song) -> Bool {
        LocalMusicImporter.isImportedID(song.videoId) || PlaybackSourceFactory.mediaLibraryURL(of: song) != nil
    }

    func toggleDeviceLike(_ song: Song) -> Bool {
        guard Self.isDeviceSong(song) else { return false }
        var updated = devicePlaylists
        if likedDeviceIDs.contains(song.videoId) {
            updated[0].songIDs.removeAll { $0 == song.videoId }
        } else {
            updated[0].songIDs.insert(song.videoId, at: 0)
        }
        return commitDevicePlaylists(updated)
    }

    func saveDevicePlaylist(_ draft: DevicePlaylist) -> Bool {
        guard !draft.isLiked else { return false }
        var playlist = draft
        playlist.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playlist.title.isEmpty else { return false }
        var seen = Set<String>()
        playlist.songIDs = draft.songIDs.filter { seen.insert($0).inserted }
        var updated = devicePlaylists
        if let index = updated.firstIndex(where: { $0.id == playlist.id }) {
            updated[index] = playlist
        } else {
            updated.append(playlist)
        }
        return commitDevicePlaylists(updated)
    }

    func deleteDevicePlaylist(_ id: String) -> Bool {
        guard id != DevicePlaylist.likedID else { return false }
        return commitDevicePlaylists(devicePlaylists.filter { $0.id != id })
    }

    /// Returns the number of lists changed, zero for duplicates, or nil on a storage failure.
    func addDeviceSongs(_ songs: [Song], to ids: Set<String>) -> Int? {
        let incoming = songs.filter(Self.isDeviceSong).map(\.videoId)
        var updated = devicePlaylists
        var changed = 0
        for index in updated.indices where ids.contains(updated[index].id) {
            var known = Set(updated[index].songIDs)
            let fresh = incoming.filter { known.insert($0).inserted }
            guard !fresh.isEmpty else { continue }
            if updated[index].isLiked {
                updated[index].songIDs.insert(contentsOf: fresh, at: 0)
            } else {
                updated[index].songIDs.append(contentsOf: fresh)
            }
            changed += 1
        }
        return commitDevicePlaylists(updated) ? changed : nil
    }

    private func commitDevicePlaylists(_ updated: [DevicePlaylist]) -> Bool {
        guard deviceStoreReadable else { return false }
        guard updated != devicePlaylists else { return true }
        do {
            try FileManager.default.createDirectory(at: deviceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: deviceURL, options: .atomic)
            let likesChanged = devicePlaylists[0].songIDs != updated[0].songIDs
            devicePlaylists = updated
            if likesChanged {
                let next = Set(updated[0].songIDs)
                let changed = likedDeviceIDs.symmetricDifference(next)
                likedDeviceIDs = next
                onDeviceLikesChanged?(changed)
            }
            return true
        } catch {
            localPlaylistLog.error("Failed to save device playlists: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    @discardableResult
    func savePlaylist(title: String, thumbnailUrl: String?, songs: [Song]) throws -> LocalPlaylist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "sp_local_\(UUID().uuidString)"
        let playlist = LocalPlaylist(
            id: id,
            title: trimmed.isEmpty ? L10n.newPlaylist : trimmed,
            thumbnailUrl: thumbnailUrl ?? songs.first?.thumbnailUrl,
            songs: songs
        )
        try commitImports([playlist] + playlists)
        return playlist
    }

    /// An imported playlist keeps its identity and position when a suggestion is added.
    func appendSong(_ song: Song, to browseId: String) throws {
        guard let index = playlists.firstIndex(where: { $0.browseId == browseId }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard !playlists[index].songs.contains(where: { $0.videoId == song.videoId }) else { return }
        var updated = playlists
        updated[index].songs.append(song)
        try commitImports(updated)
    }

    func deletePlaylist(_ idOrBrowseId: String) throws {
        let cleanId = stripPrefix(idOrBrowseId)
        let next = playlists.filter { $0.id != cleanId && $0.id != idOrBrowseId && $0.browseId != idOrBrowseId }
        guard next.count != playlists.count else { return }
        try commitImports(next)
    }

    func renamePlaylist(_ idOrBrowseId: String, to newTitle: String) throws {
        let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        let cleanId = stripPrefix(idOrBrowseId)
        guard let index = playlists.firstIndex(where: {
            $0.id == cleanId || $0.id == idOrBrowseId || $0.browseId == idOrBrowseId
        }), playlists[index].title != cleanTitle else { return }
        var updated = playlists
        updated[index].title = cleanTitle
        try commitImports(updated)
    }

    func removeSong(from browseId: String, song: Song) throws {
        guard let index = playlists.firstIndex(where: { $0.browseId == browseId }),
              let row = playlists[index].songs.firstIndex(where: { $0.videoId == song.videoId }) else { return }
        var updated = playlists
        updated[index].songs.remove(at: row)
        try commitImports(updated)
    }

    func playlist(for idOrBrowseId: String) -> LocalPlaylist? {
        let cleanId = stripPrefix(idOrBrowseId)
        return playlists.first { $0.id == cleanId || $0.id == idOrBrowseId || $0.browseId == idOrBrowseId }
    }

    private func stripPrefix(_ id: String) -> String {
        var result = id
        if result.hasPrefix(LocalBrowseID.playlistPrefix) {
            result = String(result.dropFirst(LocalBrowseID.playlistPrefix.count))
        }
        if result.hasPrefix("VL") {
            result = String(result.dropFirst(2))
        }
        return result
    }

    private func load() {
        do {
            let data = try Data(contentsOf: storageURL)
            playlists = try JSONDecoder().decode([LocalPlaylist].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            // The first import creates the file.
            return
        } catch {
            importLoadError = error
            localPlaylistLog.error("Failed to load local playlists: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Publish only a saved snapshot. An unreadable file may still hold recoverable playlists.
    private func commitImports(_ updated: [LocalPlaylist]) throws {
        do {
            if let importLoadError { throw importLoadError }
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: storageURL, options: .atomic)
            playlists = updated
        } catch {
            localPlaylistLog.error("Failed to save local playlists: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}
