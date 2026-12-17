import BitChordCore
import Foundation

/// Fetches public Spotify playlist metadata and track lists without requiring Spotify OAuth
/// (SpotifyImporter.kt).
public enum SpotifyPlaylistImporter {
    public struct Track: Equatable, Sendable {
        public let title: String
        public let artist: String

        public init(title: String, artist: String) {
            self.title = title
            self.artist = artist
        }

        public var searchQuery: String {
            artist.isEmpty ? title : "\(title) \(artist)"
        }
    }

    public struct Playlist: Equatable, Sendable {
        public let name: String
        public let tracks: [Track]

        public init(name: String, tracks: [Track]) {
            self.name = name
            self.tracks = tracks
        }
    }

    /// What went wrong; the app words it.
    public enum ImportError: Error, Equatable {
        case invalidLink
        case emptyPlaylist
        case networkFailed
    }

    /// Extracts a Spotify playlist ID from `https://open.spotify.com/playlist/<id>` or `spotify:playlist:<id>`.
    /// Android's rule: http or https, a host that is `spotify.com` or ends in `.spotify.com`, and an
    /// id of exactly 22 base-62 characters.
    public static func parsePlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("spotify:playlist:") {
            let rest = trimmed.dropFirst("spotify:playlist:".count)
            let id = String(rest.prefix { $0 != "?" && $0 != "/" })
            return isValidID(id) ? id : nil
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(),
              host == "spotify.com" || host.hasSuffix(".spotify.com")
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let idx = parts.firstIndex(of: "playlist"), idx + 1 < parts.count else { return nil }
        let id = parts[idx + 1]
        return isValidID(id) ? id : nil
    }

    private static func isValidID(_ id: String) -> Bool {
        id.count == 22 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Fetches a public Spotify playlist via Spotify's public embed page (`__NEXT_DATA__`). That
    /// page lists 100 tracks at most; the rest are paged in with the anonymous token it carries,
    /// and if that fails the listed ones stand.
    public static func fetchPlaylist(id: String, session: URLSession = BitChordHTTP.session) async throws -> Playlist {
        guard isValidID(id), let url = URL(string: "https://open.spotify.com/embed/playlist/\(id)") else {
            throw ImportError.invalidLink
        }
        var request = URLRequest(url: url)
        request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8)
        else { throw ImportError.networkFailed }
        let embed = try parseEmbed(html)
        var tracks = embed.playlist.tracks
        if embed.listed >= 100, let token = embed.token {
            do {
                tracks += try await fetchTracks(id: id, token: token, from: embed.listed, session: session)
            } catch {
                try Task.checkCancellation()
            }
        }
        return Playlist(name: embed.playlist.name, tracks: tracks)
    }

    /// The web player's own playlist query, 100 tracks at a time, from `start` to the end
    /// (SpotifyImporter.kt's fetchRemainingTracks). Throws rather than return part of the rest.
    private static func fetchTracks(id: String, token: String, from start: Int, session: URLSession) async throws -> [Track] {
        var tracks: [Track] = []
        var offset = start
        while true {
            var components = URLComponents(string: "https://api-partner.spotify.com/pathfinder/v1/query")!
            components.queryItems = [
                URLQueryItem(name: "operationName", value: "fetchPlaylist"),
                URLQueryItem(name: "variables", value: #"{"uri":"spotify:playlist:\#(id)","offset":\#(offset),"limit":100,"enableWatchFeedEntrypoint":false}"#),
                URLQueryItem(name: "extensions", value: #"{"persistedQuery":{"version":1,"sha256Hash":"19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"}}"#),
            ]
            var request = URLRequest(url: components.url!)
            request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("WebPlayer", forHTTPHeaderField: "App-platform")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = ((root["data"] as? [String: Any])?["playlistV2"] as? [String: Any])?["content"] as? [String: Any],
                  let items = content["items"] as? [[String: Any]]
            else { throw ImportError.networkFailed }
            tracks += items.compactMap { item in
                guard let data = (item["itemV2"] as? [String: Any])?["data"] as? [String: Any],
                      let title = (data["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty
                else { return nil }
                let artists = (data["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
                let names = artists.compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
                return Track(title: title, artist: names.joined(separator: ", "))
            }
            offset += items.count
            guard let total = content["totalCount"] as? Int, !items.isEmpty, offset < total else { return tracks }
        }
    }

    /// Parses Spotify's `__NEXT_DATA__` JSON embedded in `/embed/playlist/<id>`, in either of the
    /// shapes Android reads.
    public static func parseEmbedHTML(_ html: String) throws -> Playlist {
        try parseEmbed(html).playlist
    }

    /// The page's playlist, how many entries it listed (nameless ones are left out of the playlist),
    /// and the anonymous access token it hands its own player.
    private static func parseEmbed(_ html: String) throws -> (playlist: Playlist, listed: Int, token: String?) {
        let marker = #"<script id="__NEXT_DATA__" type="application/json">"#
        guard let startRange = html.range(of: marker),
              let endRange = html[startRange.upperBound...].range(of: "</script>")
        else { throw ImportError.networkFailed }

        let jsonSlice = html[startRange.upperBound..<endRange.lowerBound]
        guard let jsonData = String(jsonSlice).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let entity = (((pageProps["state"] as? [String: Any])?["data"] as? [String: Any])?["entity"] as? [String: Any])
                ?? (pageProps["entity"] as? [String: Any])
        else { throw ImportError.networkFailed }

        let name = ((entity["name"] as? String) ?? (entity["title"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "Imported Spotify Playlist"
        let rawTracks = (entity["trackList"] as? [[String: Any]]) ?? (entity["tracks"] as? [[String: Any]]) ?? []
        let tracks: [Track] = rawTracks.compactMap { item in
            guard let title = ((item["title"] as? String) ?? (item["name"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty
            else { return nil }
            let artists = (item["artists"] as? [[String: Any]])?.map { $0["name"] as? String ?? "" }.joined(separator: ", ")
            let artist = ((item["subtitle"] as? String) ?? artists)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Track(title: title, artist: artist)
        }
        guard !tracks.isEmpty else { throw ImportError.emptyPlaylist }
        let settings = (pageProps["state"] as? [String: Any])?["settings"] as? [String: Any]
        let token = (settings?["session"] as? [String: Any])?["accessToken"] as? String
        return (Playlist(name: name, tracks: tracks), rawTracks.count, token)
    }
}
