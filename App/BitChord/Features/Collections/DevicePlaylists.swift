import BitChordCore
import Foundation
import Observation

// Ports data/spotify/LocalPlaylistStore.kt: the playlists a Spotify import saved on this device,
// because the listener was signed out or YouTube Music refused the create.

/// A playlist kept on this device. Its songs are YouTube Music videos, so it plays and downloads as
/// any playlist does; it just has no page on YouTube Music.
struct DevicePlaylist: Codable, Hashable, Identifiable {
    /// "sp_local_" and the milliseconds it was saved at, as Android names them.
    let id: String
    var title: String
    var songs: [Song]

    /// Under ``LocalBrowseID/devicePlaylistPrefix``, so it routes to a playlist page and no download
    /// record claims it.
    var browseId: String { LocalBrowseID.playlistPrefix + id }

    /// Its card: "N songs · On this device", and the first song's cover there is.
    var browseItem: BrowseItem {
        BrowseItem(browseId: browseId, title: title, subtitle: L10n.localPlaylistSubtitle(songs.count),
                   thumbnailUrl: songs.lazy.compactMap(\.thumbnailUrl).first(where: { !$0.isEmpty }), type: .playlist)
    }
}

/// The device's playlists, newest first, in `playlists.json`, written whole after each change.
///
/// Unlike Android, a file that can't be used is never written over with an empty list: one that
/// won't decode is set aside as `playlists.json.corrupt` (a timestamped name if that is taken),
/// and one that can't be read (the device still locked, say) is read again before each write,
/// which waits until it can be.
@MainActor
@Observable
final class DevicePlaylistStore {
    private(set) var playlists: [DevicePlaylist] = []

    @ObservationIgnored private let files: JSONFileStore
    @ObservationIgnored private var loaded = false
    private static let fileName = "playlists.json"
    private static let idPrefix = String(LocalBrowseID.devicePlaylistPrefix.dropFirst(LocalBrowseID.playlistPrefix.count))

    init(files: JSONFileStore) {
        self.files = files
        load()
    }

    /// Saves `songs` as a new playlist, ahead of the others (LocalPlaylistStore's `savePlaylist`).
    @discardableResult
    func save(title: String, songs: [Song]) -> DevicePlaylist {
        load()
        let playlist = DevicePlaylist(id: Self.freeId(among: playlists), title: title, songs: songs)
        playlists.insert(playlist, at: 0)
        persist()
        return playlist
    }

    func playlist(_ browseId: String) -> DevicePlaylist? {
        load()
        return playlists.first { $0.browseId == browseId }
    }

    /// Renames the playlist at `browseId`, trimmed; a blank name changes nothing.
    func rename(_ browseId: String, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        edit(browseId) { $0.title = name }
    }

    func delete(_ browseId: String) {
        load()
        guard playlists.contains(where: { $0.browseId == browseId }) else { return }
        playlists.removeAll { $0.browseId == browseId }
        persist()
    }

    /// Takes out the first row of `videoId`; the rest stay in order. Rows carry no per-row id to
    /// say which copy was picked, and both copies play the same (LocalPlaylistStore's `removeSong`).
    func removeSong(_ browseId: String, videoId: String) {
        edit(browseId) { playlist in
            guard let index = playlist.songs.firstIndex(where: { $0.videoId == videoId }) else { return }
            playlist.songs.remove(at: index)
        }
    }

    private func edit(_ browseId: String, _ change: (inout DevicePlaylist) -> Void) {
        load()
        guard let index = playlists.firstIndex(where: { $0.browseId == browseId }) else { return }
        change(&playlists[index])
        persist()
    }

    /// "sp_local_" and the time in milliseconds, plus one until no playlist in `playlists` has it.
    private static func freeId(among playlists: [DevicePlaylist]) -> String {
        var stamp = Int64(Date().timeIntervalSince1970 * 1000)
        while playlists.contains(where: { $0.id == idPrefix + String(stamp) }) { stamp += 1 }
        return idPrefix + String(stamp)
    }

    /// Reads the file until a read succeeds. Playlists saved while it couldn't be read stay ahead
    /// of the ones it holds; one of those that shares a saved playlist's id (both made in the same
    /// millisecond) keeps it, and the one from the file, never seen this launch, takes a new one.
    private func load() {
        guard !loaded else { return }
        do {
            let stored = try files.load([DevicePlaylist].self, from: Self.fileName) ?? []
            var merged = playlists
            for playlist in stored {
                let taken = merged.contains { $0.id == playlist.id }
                merged.append(taken ? DevicePlaylist(id: Self.freeId(among: merged + stored), title: playlist.title, songs: playlist.songs) : playlist)
            }
            let hadPending = !playlists.isEmpty
            playlists = merged
            loaded = true
            if hadPending { persist() }
        } catch let error as DecodingError {
            DebugLog.e("DevicePlaylists", "device playlists corrupt; setting the file aside", error: error)
            let url = files.url(for: Self.fileName)
            var backup = url.appendingPathExtension("corrupt")
            if FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)) {
                backup = url.appendingPathExtension("corrupt-\(Int64(Date().timeIntervalSince1970 * 1000))")
            }
            do {
                try FileManager.default.moveItem(at: url, to: backup)
            } catch {
                DebugLog.e("DevicePlaylists", "could not set the damaged file aside; will retry", error: error)
                return
            }
            loaded = true
            if !playlists.isEmpty { persist() }
        } catch {
            DebugLog.e("DevicePlaylists", "could not read device playlists; will retry", error: error)
        }
    }

    private func persist() {
        guard loaded else { return }
        do {
            try files.save(playlists, to: Self.fileName)
        } catch {
            DebugLog.e("DevicePlaylists", "could not save device playlists", error: error)
        }
    }
}
