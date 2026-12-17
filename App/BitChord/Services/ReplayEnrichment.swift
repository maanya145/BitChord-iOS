import BitChordCore
import Foundation
import Replay

// Ports what Android's ListeningRecorder (`enriched`) and ArtistFacts' worker do around the
// Replay: finds out what the queue didn't carry about a track, and fills in each artist's
// picture, page and genres.
//
// Most tracks reach the player with no album (a home card, a search hit, an AutoPlay suggestion),
// so the album chart would be empty for nearly everyone, and artist rows would have no page to
// open. The lookups run from the recorder's own ticks, so listening with the phone in a pocket
// is credited too, and never hold a sample back.

@MainActor
final class ReplayEnrichment {
    /// The gap between artist lookups (Android's `REQUEST_SPACING_MS`), so a backfill after an
    /// update doesn't hammer YouTube Music or MusicBrainz.
    static let requestSpacing: Duration = .milliseconds(1_500)
    private static let youTubeIdLength = 11

    private let stats: ReplayListeningStats
    private let facts: ReplayArtistFacts
    private let trackLinks: @Sendable (String) async throws -> Song
    private var extras: [String: Song] = [:]
    private var asked: Set<String> = []
    /// When a failed lookup may be tried again; a sample arrives every few seconds, so without a
    /// gap an offline device would make a request per tick.
    private var retryAt: [String: ContinuousClock.Instant] = [:]
    private let retryGap: Duration
    private var draining = false

    /// - `searchArtist`: the top hit of a YouTube Music artist search for the name.
    /// - `genres`: the artist's raw tag names from a MusicBrainz search, most voted first, or nil
    ///   when the request failed.
    init(
        stats: ReplayListeningStats,
        facts: ReplayArtistFacts,
        spacing: Duration = ReplayEnrichment.requestSpacing,
        retryGap: Duration = .seconds(60),
        trackLinks: @escaping @Sendable (String) async throws -> Song,
        searchArtist: @escaping @Sendable (String) async -> ReplayArtistCard?,
        genres: @escaping @Sendable (String) async -> [String]?
    ) {
        self.stats = stats
        self.facts = facts
        self.trackLinks = trackLinks
        self.retryGap = retryGap
        facts.cardProvider = { name in
            try? await Task.sleep(for: spacing)
            return await searchArtist(name)
        }
        facts.tagProvider = { name in
            try? await Task.sleep(for: spacing)
            return await genres(name)
        }
    }

    /// `song` with whatever the lookup has found so far.
    ///
    /// Returns the song unchanged while the request is in flight rather than holding the sample
    /// back: a few seconds filed without an album is a few seconds missing from the album chart,
    /// and waiting on the network would be a few seconds missing from everything.
    func enriched(_ song: Song) -> Song {
        if let extra = extras[song.videoId] {
            var filled = song
            filled.artistId = song.artistId ?? extra.artistId
            filled.albumId = song.albumId ?? extra.albumId
            filled.albumName = song.albumName ?? extra.albumName
            filled.thumbnailUrl = song.thumbnailUrl ?? extra.thumbnailUrl
            return filled
        }
        if song.albumName != nil && song.artistId != nil { return song }
        // Only tracks YouTube can answer for: a file on the device and an add-on's track carry
        // ids this endpoint has never heard of, and asking would be a failed request per play.
        if song.localUri != nil || song.videoId.count != Self.youTubeIdLength { return song }
        if let at = retryAt[song.videoId], ContinuousClock.now < at { return song }
        if asked.insert(song.videoId).inserted {
            let videoId = song.videoId
            Task {
                guard let found = try? await self.trackLinks(videoId) else {
                    // A failure is not an answer: forgotten, so a later sample asks again.
                    self.asked.remove(videoId)
                    self.retryAt[videoId] = .now + self.retryGap
                    return
                }
                self.extras[videoId] = found
                // Credits what was already banked for the track before the answer landed.
                self.stats.noteMetadata(found)
            }
        }
        return song
    }

    /// Looks up the artists the recorder has noticed, one at a time, when there are any waiting.
    func drainArtistsIfNeeded() {
        guard !draining, !facts.pendingArtists.isEmpty else { return }
        draining = true
        Task {
            await self.facts.resolvePending()
            self.draining = false
        }
    }
}

/// A MusicBrainz artist search, which is where Replay's genres come from. MusicBrainz needs no
/// key; it asks for an honest User-Agent and at most one request a second, which the drain's
/// spacing already keeps well under. Only the artist's name is sent.
enum MusicBrainzArtistGenres {
    /// A search for exactly this name: a quoted phrase in the `artist` field, with the two
    /// characters that would end the phrase early escaped.
    static func query(for name: String) -> String {
        let escaped = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "artist:\"" + escaped + "\""
    }

    static func url(for name: String) -> URL? {
        // The phrase is encoded by hand rather than left to `URLComponents`, which would let a
        // name's quotes and ampersands travel unencoded.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = query(for: name).addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/artist/")
        components?.percentEncodedQuery = "fmt=json&limit=5&query=" + encoded
        return components?.url
    }

    /// The matched artist's tag names, most voted first. A search always returns somebody, and
    /// only a result whose name, sort-name or an alias *is* the artist counts — one artist's tags
    /// filed under another's name is a wrong chart rather than an empty one. Among several
    /// artists sharing the name the first is taken, since MusicBrainz ranks the one people mean
    /// first.
    static func tagNames(in data: Data, artist: String) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let artists = json["artists"] as? [[String: Any]]
        else { return [] }
        let wanted = key(artist)
        let match = artists.first { row in
            let names = ([row["name"] as? String, row["sort-name"] as? String] as [String?]).compactMap { $0 }
                + ((row["aliases"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? [])
            return names.contains { key($0) == wanted }
        }
        guard let match else { return [] }
        let tags = (match["tags"] as? [[String: Any]]) ?? []
        return tags.map { (name: $0["name"] as? String ?? "", votes: $0["count"] as? Int ?? 0) }
            .sorted { $0.votes > $1.votes }
            .map(\.name)
    }

    /// The artist's tag names, or nil when the request failed (no network, a 503 shedding load,
    /// any non-200) — a failure, not an answer.
    static func fetch(artist: String, version: String? = nil, session: URLSession) async -> [String]? {
        guard let url = url(for: artist) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent(version: version), forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return tagNames(in: data, artist: artist)
    }

    /// MusicBrainz asks for an application name, a version and a way to reach its author.
    private static func userAgent(version: String?) -> String {
        BitChordHTTP.UserAgent.versioned(version) + " ( https://github.com/kushagrasinghx/BitChord )"
    }

    /// The normalisation the Replay already uses for artist keys: a MusicBrainz match must be the
    /// same artist, not the same capitalisation.
    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
