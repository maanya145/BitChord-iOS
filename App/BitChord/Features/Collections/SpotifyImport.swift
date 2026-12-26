import BitChordCore
import Foundation
import Integrations
import Sources

/// Link import once the Spotify playlist is read: each song matched on YouTube Music as Android's
/// `SpotifyImporter.resolveToSongs` matches it, then the playlist, the notice and its page
/// (SpotifyImportAlert.kt's `start`, MainActivity's `onImported`).
enum SpotifyImport {
    typealias Track = SpotifyPlaylistImporter.Track
    /// A YouTube Music song search.
    typealias Search = @Sendable (String) async throws -> [Song]

    enum Failure: Error {
        /// None of the songs were found.
        case noneMatched
    }

    /// Languages whose mark on a candidate counts against it when another one was asked for.
    private static let markedLanguages = [
        "tamil", "telugu", "kannada", "malayalam", "hindi",
        "english", "punjabi", "marathi", "bengali", "bhojpuri", "gujarati",
    ]

    /// One song: the matcher's pick. Android falls back to the search's first song; that put
    /// unrelated songs into the owner's import (iPad, 2026-12-14), so a song the matcher can't vouch
    /// for is a miss, as is a search that finds nothing or fails. A YouTube network block is not a
    /// miss: it ends the import.
    ///
    /// A `language` joins the search, and candidates marked as another language are passed over
    /// unless all of them are (SpotifyImporter.kt's `resolveToSongs`). Blank, "No Preference" and
    /// "Multilingual" mean none. The added word can push the song itself out of the results (4 of 50
    /// on 2026-12-15, where Android takes the first result), so a miss is searched again without it.
    static func match(_ target: TrackMatcher.Target, language: String? = nil, search: Search) async throws -> Song? {
        var wanted = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if ["no preference", "multilingual"].contains(wanted.lowercased()) { wanted = "" }
        let query = [target.title, target.artist].filter { !$0.isEmpty }.joined(separator: " ")
        for text in wanted.isEmpty ? [query] : ["\(query) \(wanted)", query] {
            let candidates: [Song]
            do {
                candidates = try await search(text)
            } catch let error as YouTubeNetworkError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
            if let song = TrackMatcher.best(preferring(wanted, in: candidates), target) { return song }
            let top = candidates.prefix(3).map { "\($0.title) / \($0.artist) / \($0.durationText ?? "-")" }
            DebugLog.d("SpotifyImport", "no match for '\(target.title)' by '\(target.artist)'; \(candidates.count) results, top: \(top)")
        }
        return nil
    }

    /// `candidates` without those marked as a language other than `wanted`, or all of them when
    /// every one is marked or no language is wanted.
    private static func preferring(_ wanted: String, in candidates: [Song]) -> [Song] {
        guard !wanted.isEmpty else { return candidates }
        let others = markedLanguages.filter { $0 != wanted.lowercased() }
        let unmarked = candidates.filter { candidate in
            let text = "\(candidate.title) \(candidate.artist) \(candidate.albumName ?? "")".lowercased()
            return !others.contains {
                text.contains("(\($0))") || text.contains("\($0) version") || text.contains("\($0) song")
            }
        }
        return unmarked.isEmpty ? candidates : unmarked
    }

    /// Every track, four searches at a time, with `progress(done, total)` as each answers. Each
    /// track's song, nil for a miss, in the playlist's order.
    @MainActor
    static func matchAll(_ tracks: [Track], language: String? = nil, search: @escaping Search,
                         progress: (Int, Int) -> Void) async throws -> [Song?] {
        var found = [Song?](repeating: nil, count: tracks.count)
        let matchTrack: @Sendable (Int) async throws -> (Int, Song?) = { index in
            (index, try await SpotifyImport.match(TrackMatcher.Target(tracks[index].title, tracks[index].artist),
                                                 language: language, search: search))
        }
        try await withThrowingTaskGroup(of: (Int, Song?).self) { group in
            var next = min(4, tracks.count)
            for index in 0..<next { group.addTask { try await matchTrack(index) } }
            var done = 0
            while let answer = try await group.next() {
                found[answer.0] = answer.1
                done += 1
                progress(done, tracks.count)
                if next < tracks.count {
                    let index = next
                    next += 1
                    group.addTask { try await matchTrack(index) }
                }
            }
        }
        return found
    }

    /// Adds `songs` to a new playlist through `add`, 50 at a time. A refused batch waits for
    /// `pause` and goes once more; refused again, its songs go one at a time, so one song YouTube
    /// won't take doesn't keep out the rest. A YouTube network block ends the adding, as it ends
    /// matching. The songs that landed, in order.
    @MainActor
    static func addInBatches(_ songs: [Song], add: ([String]) async throws -> Void,
                             pause: () async -> Void) async -> [Song] {
        func landedAll(_ songs: [Song]) async throws -> Bool {
            do {
                try await add(songs.map(\.videoId))
                return true
            } catch let error as YouTubeNetworkError {
                throw error
            } catch {
                return false
            }
        }
        var landed: [Song] = []
        do {
            for start in stride(from: 0, to: songs.count, by: 50) {
                let batch = Array(songs[start..<min(start + 50, songs.count)])
                if try await landedAll(batch) {
                    landed += batch
                    continue
                }
                await pause()
                if try await landedAll(batch) {
                    landed += batch
                    continue
                }
                for song in batch {
                    if try await landedAll([song]) { landed.append(song) }
                }
            }
        } catch {}
        return landed
    }

    /// Matches `playlist`, creates what matched through `store`, posts "Imported 'X'" and opens the
    /// new playlist. Returns, in playlist order, the songs that aren't in it: not found, a video an
    /// earlier track already took (YouTube refuses a batch holding a repeat), or refused by YouTube.
    ///
    /// Signed out, or when YouTube Music won't make it, every match is saved on this device instead,
    /// repeats included as Android keeps them, and only the songs not found are missed
    /// (MainViewModel's `createPlaylistWithVideoIds`).
    @MainActor
    static func run(_ playlist: SpotifyPlaylistImporter.Playlist, language: String? = nil, privacy: PlaylistPrivacy,
                    store: CollectionsStore, search: @escaping Search, progress: (Int, Int) -> Void,
                    open: (BrowseItem) -> Void) async throws -> [Track] {
        let matched = try await matchAll(playlist.tracks, language: language, search: search, progress: progress)
        var seen = Set<String>()
        let found = matched.map { song in song.flatMap { seen.insert($0.videoId).inserted ? $0 : nil } }
        let songs = found.compactMap { $0 }
        guard !songs.isEmpty else { throw Failure.noneMatched }
        let wasSignedIn = store.service.isSignedIn
        guard let made = await store.createPlaylist(title: playlist.name, privacy: privacy, songs: songs, addRest: { rest, add in
            await SpotifyImport.addInBatches(rest, add: add, pause: { _ = try? await Task.sleep(for: .seconds(1)) })
        }) else {
            let saved = store.saveDevicePlaylist(title: playlist.name, songs: matched.compactMap { $0 })
            store.notify(wasSignedIn ? L10n.spotifyImportLocalFallback(saved.title) : L10n.spotifyImportDone(saved.title), AppSymbol.playlistAdd)
            open(saved.browseItem)
            return playlist.tracks.indices.filter { matched[$0] == nil }.map { playlist.tracks[$0] }
        }
        store.notify(L10n.spotifyImportDone(made.playlist.title), AppSymbol.playlistAdd)
        open(BrowseItem(browseId: made.playlist.browseId, title: made.playlist.title, subtitle: made.playlist.subtitle,
                        thumbnailUrl: made.playlist.thumbnailUrl, type: .playlist))
        let landed = Set(made.landed.map(\.videoId))
        return playlist.tracks.indices.filter { found[$0].map { !landed.contains($0.videoId) } ?? true }.map { playlist.tracks[$0] }
    }

    /// The status line for a failed import.
    static func message(for error: Error) -> String {
        switch error {
        case SpotifyPlaylistImporter.ImportError.invalidLink: return L10n.spotifyImportInvalid
        case SpotifyPlaylistImporter.ImportError.emptyPlaylist: return L10n.spotifyImportFailed(L10n.spotifyImportEmptyPlaylist)
        case Failure.noneMatched: return L10n.spotifyImportFailed(L10n.spotifyImportNone)
        case is YouTubeNetworkError: return L10n.spotifyImportFailed(L10n.youtubeNetworkLimited)
        case is URLError: return L10n.spotifyImportFailed(error.localizedDescription)
        default: return L10n.spotifyImportFailed(L10n.somethingWentWrong)
        }
    }
}
