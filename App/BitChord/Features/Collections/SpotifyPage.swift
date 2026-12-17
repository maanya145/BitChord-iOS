import BitChordCore
import Foundation
import Integrations
import Sources

/// A Spotify playlist opened as a playlist page (MainViewModel.kt's `openSpotifyPage`). Its rows
/// are Spotify's tracks until each is matched to a YouTube Music song; until then a row's video id
/// carries `pendingPrefix`, and one with no match carries `missingPrefix` (SpotifyMatch.kt).
/// Neither can be played, queued or opened in a menu.
enum SpotifyPage {
    /// A Spotify page's browse id: this, then Spotify's playlist id (or `SpotifyLibrary.likedID`).
    static let prefix = "spotify:playlist:"
    static let pendingPrefix = "sp:"
    static let missingPrefix = "sp-miss:"

    static func isPage(_ browseId: String) -> Bool { browseId.hasPrefix(prefix) }

    /// Spotify's own link to the page's playlist, for Share; nil for Liked Songs, which has none.
    static func shareURL(_ browseId: String) -> URL? {
        let id = String(browseId.dropFirst(prefix.count))
        guard isPage(browseId), id != SpotifyLibrary.likedID else { return nil }
        return URL(string: "https://open.spotify.com/playlist/\(id)")
    }

    /// The row a track shows as while it is matched: Spotify's title, artist, album, cover and length.
    static func pendingSong(_ track: SpotifyLibraryTrack) -> Song {
        Song(videoId: pendingPrefix + track.id, title: track.title, artist: track.artist, thumbnailUrl: track.imageUrl,
             durationText: track.durationMs > 0 ? DurationText.format(millis: track.durationMs) : nil, albumName: track.album)
    }

    /// The row a track stays as when YouTube Music has no song for it.
    static func missingSong(_ track: SpotifyLibraryTrack) -> Song {
        var song = pendingSong(track)
        song.videoId = missingPrefix + track.id
        return song
    }

    /// What the matcher looks for: title, artist, length and album (SpotifyImporter.kt's `matchTrack`).
    static func target(_ track: SpotifyLibraryTrack) -> TrackMatcher.Target {
        TrackMatcher.Target(track.title, track.artist, durationSec: track.durationMs > 0 ? track.durationMs / 1000 : nil,
                            album: track.album)
    }
}

extension Song {
    /// A Spotify page's row still being matched to its YouTube Music song.
    var isSpotifyPending: Bool { videoId.hasPrefix(SpotifyPage.pendingPrefix) }
    /// A Spotify page's row that YouTube Music has no song for.
    var isSpotifyMissing: Bool { videoId.hasPrefix(SpotifyPage.missingPrefix) }
    var isUnresolvedSpotify: Bool { isSpotifyPending || isSpotifyMissing }
}

extension [Song] {
    /// Without a Spotify page's songs that aren't found on YouTube Music (yet). Play and Shuffle are
    /// given these: starting on a song that can't play would play nothing.
    var playable: [Song] { filter { !$0.isUnresolvedSpotify } }
}
