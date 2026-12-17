import BitChordCore
import Foundation

/// A playlist in the user's connected Spotify library (ports `SpotifyLibrary.kt`).
public struct SpotifyLibraryPlaylist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let owner: String?
    public let imageUrl: String?

    public init(id: String, name: String, owner: String?, imageUrl: String?) {
        self.id = id
        self.name = name
        self.owner = owner
        self.imageUrl = imageUrl
    }
}

/// A Spotify playlist page's pictures. Many of Spotify's own playlists have two more made for the
/// page's header, with no name printed on them: `wide` (2660 x 1496, the desktop app's) and `tall`
/// (750 x 760, for a phone). Other playlists have only their square cover.
public struct SpotifyPlaylistArtwork: Equatable, Sendable {
    public var cover: String?
    public var wide: String?
    public var tall: String?

    public init(cover: String? = nil, wide: String? = nil, tall: String? = nil) {
        self.cover = cover
        self.wide = wide
        self.tall = tall
    }
}

/// A track of a connected Spotify playlist or of Liked Songs.
public struct SpotifyLibraryTrack: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    /// 0 when Spotify gave no length.
    public let durationMs: Int
    public let imageUrl: String?

    public init(id: String, title: String, artist: String, album: String?, durationMs: Int, imageUrl: String?) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.imageUrl = imageUrl
    }
}

/// Web-player bearer + client tokens minted from the user's `sp_dc` cookie.
public struct SpotifyLibraryTokens: Sendable, Equatable {
    public let bearer: String
    public let clientToken: String?

    public init(bearer: String, clientToken: String? = nil) {
        self.bearer = bearer
        self.clientToken = clientToken
    }
}

public protocol SpotifyLibraryAuth: Sendable {
    func tokens() async -> SpotifyLibraryTokens?
}

public enum SpotifyLibraryError: LocalizedError, Equatable {
    case signedOut
    case rateLimited
    case httpError(operation: String, statusCode: Int)
    case graphQLError(String)
    case emptyResponse(String)

    public var errorDescription: String? {
        switch self {
        case .signedOut:
            return "Spotify sign-in expired"
        case .rateLimited:
            return "Spotify rate limit reached. Try again in a moment."
        case .httpError(let operation, let statusCode):
            return "Spotify \(operation) failed (\(statusCode))"
        case .graphQLError(let message):
            return message
        case .emptyResponse(let operation):
            return "Spotify \(operation) response was empty"
        }
    }
}

/// Fetches the authenticated user's Spotify playlists via Spotify's
/// Pathfinder GraphQL API using harvested web-player tokens (`SpotifyLibrary.kt`).
public struct SpotifyLibrary: Sendable {
    public static let likedID = "liked"
    public static let likedCover = "https://misc.scdn.co/liked-songs/liked-songs-640.png"

    private static let gqlURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private static let libraryHash = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
    private static let playlistHash = "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"
    private static let likedHash = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    private let auth: any SpotifyLibraryAuth
    private let session: URLSession

    public init(auth: any SpotifyLibraryAuth, session: URLSession = BitChordHTTP.session) {
        self.auth = auth
        self.session = session
    }

    /// Returns every playlist in the user's library, led by Liked Songs.
    public func playlists() async throws -> [SpotifyLibraryPlaylist] {
        let headers = try await authHeaders()
        var collected: [SpotifyLibraryPlaylist] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let (items, total, rawCount) = try await playlistPage(headers: headers, offset: offset)
            collected.append(contentsOf: items)
            offset += rawCount
            if rawCount == 0 || offset >= total { break }
        }
        return [
            SpotifyLibraryPlaylist(id: Self.likedID, name: "Liked Songs", owner: nil, imageUrl: Self.likedCover)
        ] + collected
    }

    /// Every track of a playlist (Liked Songs when `playlistId` is `likedID`), however long.
    /// `onPage` gets the running list after each page, so a long playlist fills in as it loads.
    public func tracks(
        playlistId: String,
        onPage: (@Sendable ([SpotifyLibraryTrack]) async -> Void)? = nil
    ) async throws -> [SpotifyLibraryTrack] {
        let headers = try await authHeaders()
        var collected: [SpotifyLibraryTrack] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let (items, total, rawCount) = try await (playlistId == Self.likedID
                ? likedPage(headers: headers, offset: offset)
                : trackPage(headers: headers, playlistId: playlistId, offset: offset))
            collected.append(contentsOf: items)
            offset += rawCount
            await onPage?(collected)
            if rawCount == 0 || offset >= total { break }
        }
        return collected
    }

    /// The playlist's cover at its largest, and the pictures Spotify puts across the page's
    /// header when the playlist has them. The library list only carries a thumbnail, which looks
    /// soft across a playlist page's header, so the page asks for these once it opens.
    public func artwork(playlistId: String) async throws -> SpotifyPlaylistArtwork {
        if playlistId == Self.likedID { return SpotifyPlaylistArtwork(cover: Self.likedCover) }
        let variables: [String: Any] = [
            "uri": "spotify:playlist:\(playlistId)",
            "offset": 0,
            "limit": 1,
            "enableWatchFeedEntrypoint": false,
        ]
        let headers = try await authHeaders()
        let root = try await gql(operation: "fetchPlaylist", hash: Self.playlistHash, variables: variables, headers: headers)
        let playlist = (root["data"] as? [String: Any])?["playlistV2"] as? [String: Any]
        let attributes = playlist?["attributes"] as? [[String: Any]]
        func picture(_ key: String) -> String? {
            let value = attributes?.first { $0["key"] as? String == key }?["value"] as? String
            return value.flatMap { $0.hasPrefix("https://") ? $0 : nil }
        }
        return SpotifyPlaylistArtwork(cover: Self.largestCoverURL(from: playlist?["images"] as? [String: Any]),
                                      wide: picture("header_image_url_desktop"), tall: picture("image_url"))
    }

    private func trackPage(headers: [String: String], playlistId: String, offset: Int) async throws -> ([SpotifyLibraryTrack], Int, Int) {
        let variables: [String: Any] = [
            "uri": "spotify:playlist:\(playlistId)",
            "offset": offset,
            "limit": 100,
            "enableWatchFeedEntrypoint": false,
        ]
        let root = try await gql(operation: "fetchPlaylist", hash: Self.playlistHash, variables: variables, headers: headers)
        return try Self.parseTrackPage(root: root)
    }

    private func likedPage(headers: [String: String], offset: Int) async throws -> ([SpotifyLibraryTrack], Int, Int) {
        let variables: [String: Any] = [
            "offset": offset,
            "limit": 100,
        ]
        let root = try await gql(operation: "fetchLibraryTracks", hash: Self.likedHash, variables: variables, headers: headers)
        return try Self.parseLikedPage(root: root)
    }

    private func playlistPage(headers: [String: String], offset: Int) async throws -> ([SpotifyLibraryPlaylist], Int, Int) {
        let variables: [String: Any] = [
            "filters": ["Playlists"],
            "order": NSNull(),
            "textFilter": "",
            "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
            "limit": 50,
            "offset": offset,
            "flatten": true,
            "expandedFolders": [String](),
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": false,
        ]
        let root = try await gql(operation: "libraryV3", hash: Self.libraryHash, variables: variables, headers: headers)
        return try Self.parsePlaylistPage(root: root)
    }

    private func authHeaders() async throws -> [String: String] {
        guard let tokens = await auth.tokens(), !tokens.bearer.isEmpty else {
            throw SpotifyLibraryError.signedOut
        }
        var headers: [String: String] = [
            "Authorization": "Bearer \(tokens.bearer)",
            "Accept": "application/json",
            "Content-Type": "application/json; charset=utf-8",
            "app-platform": "WebPlayer",
            "Origin": "https://open.spotify.com",
            "Referer": "https://open.spotify.com/",
            "User-Agent": Self.userAgent,
        ]
        if let clientToken = tokens.clientToken, !clientToken.isEmpty {
            headers["Client-Token"] = clientToken
        }
        return headers
    }

    private func gql(
        operation: String,
        hash: String,
        variables: [String: Any],
        headers: [String: String]
    ) async throws -> [String: Any] {
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operation,
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": hash,
                ]
            ],
        ]
        var request = URLRequest(url: Self.gqlURL)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw SpotifyLibraryError.signedOut }
            if http.statusCode == 429 { throw SpotifyLibraryError.rateLimited }
            guard (200..<300).contains(http.statusCode) else {
                throw SpotifyLibraryError.httpError(operation: operation, statusCode: http.statusCode)
            }
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse(operation)
        }
        if let errors = root["errors"] as? [[String: Any]],
           let message = errors.first?["message"] as? String,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw SpotifyLibraryError.graphQLError(message)
        }
        return root
    }

    // MARK: - GraphQL Parsers

    public static func parsePlaylistPage(data: Data) throws -> ([SpotifyLibraryPlaylist], Int, Int) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("libraryV3")
        }
        return try parsePlaylistPage(root: root)
    }

    private static func parsePlaylistPage(root: [String: Any]) throws -> ([SpotifyLibraryPlaylist], Int, Int) {
        guard let dataObj = root["data"] as? [String: Any],
              let me = dataObj["me"] as? [String: Any],
              let library = me["libraryV3"] as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("libraryV3")
        }
        let rawItems = library["items"] as? [[String: Any]] ?? []
        let items: [SpotifyLibraryPlaylist] = rawItems.compactMap { element in
            guard let wrapper = element["item"] as? [String: Any] else { return nil }
            let typeName = wrapper["__typename"] as? String ?? ""
            guard typeName.localizedCaseInsensitiveContains("Playlist"),
                  let data = wrapper["data"] as? [String: Any],
                  (data["__typename"] as? String) == "Playlist",
                  let uri = wrapper["_uri"] as? String,
                  let name = data["name"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let id = uri.split(separator: ":").last.map(String.init) ?? uri
            let owner = ((data["ownerV2"] as? [String: Any])?["data"] as? [String: Any])?["name"] as? String
            let imageUrl = largestCoverURL(from: data["images"] as? [String: Any])
            return SpotifyLibraryPlaylist(id: id, name: name, owner: owner, imageUrl: imageUrl)
        }
        let total = library["totalCount"] as? Int ?? rawItems.count
        return (items, total, rawItems.count)
    }

    public static func parseTrackPage(data: Data) throws -> ([SpotifyLibraryTrack], Int, Int) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("fetchPlaylist")
        }
        return try parseTrackPage(root: root)
    }

    public static func parseLikedPage(data: Data) throws -> ([SpotifyLibraryTrack], Int, Int) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("fetchLibraryTracks")
        }
        return try parseLikedPage(root: root)
    }

    /// The tracks kept, the playlist's total, and how many entries the page held before filtering.
    private static func parseTrackPage(root: [String: Any]) throws -> ([SpotifyLibraryTrack], Int, Int) {
        guard let dataObj = root["data"] as? [String: Any],
              let playlistV2 = dataObj["playlistV2"] as? [String: Any],
              let content = playlistV2["content"] as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("fetchPlaylist")
        }
        let rawItems = content["items"] as? [[String: Any]] ?? []
        let items: [SpotifyLibraryTrack] = rawItems.compactMap { element in
            guard let data = (element["itemV2"] as? [String: Any])?["data"] as? [String: Any],
                  let title = data["name"] as? String,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let uri = (data["uri"] as? String) ?? (data["_uri"] as? String)
            else { return nil }
            return makeTrack(uri: uri, title: title, data: data, durationKey: "duration")
        }
        let total = content["totalCount"] as? Int ?? rawItems.count
        return (items, total, rawItems.count)
    }

    /// Liked Songs: `me.library.tracks`, each entry wrapping the track under `track`.
    private static func parseLikedPage(root: [String: Any]) throws -> ([SpotifyLibraryTrack], Int, Int) {
        guard let dataObj = root["data"] as? [String: Any],
              let me = dataObj["me"] as? [String: Any],
              let library = me["library"] as? [String: Any],
              let tracks = library["tracks"] as? [String: Any] else {
            throw SpotifyLibraryError.emptyResponse("fetchLibraryTracks")
        }
        let rawItems = tracks["items"] as? [[String: Any]] ?? []
        let items: [SpotifyLibraryTrack] = rawItems.compactMap { element in
            guard let wrapper = element["track"] as? [String: Any],
                  let data = wrapper["data"] as? [String: Any],
                  let title = data["name"] as? String,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let uri = (wrapper["_uri"] as? String) ?? (data["uri"] as? String)
            else { return nil }
            return makeTrack(uri: uri, title: title, data: data, durationKey: "trackDuration")
        }
        let total = tracks["totalCount"] as? Int ?? rawItems.count
        return (items, total, rawItems.count)
    }

    private static func makeTrack(uri: String, title: String, data: [String: Any], durationKey: String) -> SpotifyLibraryTrack {
        let id = uri.split(separator: ":").last.map(String.init) ?? uri
        let artistItems = (data["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        let artist = artistItems.compactMap { item -> String? in
            let name = (item["profile"] as? [String: Any])?["name"] as? String
            return name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name : nil
        }.joined(separator: ", ")
        let album = data["albumOfTrack"] as? [String: Any]
        let durationObj = (data[durationKey] as? [String: Any]) ?? (data["duration"] as? [String: Any])
        let coverSources = (album?["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]]
        return SpotifyLibraryTrack(
            id: id,
            title: title,
            artist: artist,
            album: album?["name"] as? String,
            durationMs: durationObj?["totalMilliseconds"] as? Int ?? 0,
            imageUrl: coverSources?.compactMap { $0["url"] as? String }.last
        )
    }

    private static func largestCoverURL(from images: [String: Any]?) -> String? {
        guard let items = images?["items"] as? [[String: Any]],
              let sources = items.first?["sources"] as? [[String: Any]] else { return nil }
        return sources.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }?["url"] as? String
    }
}
