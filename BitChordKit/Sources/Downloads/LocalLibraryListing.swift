import Foundation
import BitChordCore

// Ports the list logic of ui/screens/LocalMusicScreen.kt (sortedForLibrary, matchesSearch, the
// Artists grouping and albumEntries), which is pure and belongs beside the library rather than in a
// view.

/// One row of the Artists tab: every track credited to exactly this artist string.
public struct LocalArtistGroup: Hashable, Sendable, Identifiable {
    public var name: String
    public var songs: [Song]
    public var id: String { name }
}

/// One row of the Albums tab: a release downloaded whole, or a grouping inferred from album tags.
public struct LocalAlbumGroup: Hashable, Sendable, Identifiable {
    public var title: String
    public var artist: String
    public var thumbnailUrl: String?
    /// Billed as a playlist rather than by artist.
    public var playlist: Bool
    /// In the order it was downloaded in, which is the release's own.
    public var songs: [Song]
    /// Whether this is a release the user asked for, or a grouping inferred.
    public var asked: Bool
    /// The release's own id where it has one (`asked:<id>`), else `tagged:<album>`. Not the title:
    /// an album and a playlist can share one, and two rows sharing a key breaks a `ForEach`.
    public var key: String
    /// Set for directory rows only. A picked root has an empty parent.
    public var folderParent: String?
    public var id: String { key }

    /// Device playlists use the same covers, counts and layouts as downloaded playlists.
    public static func devicePlaylist(id: String, title: String, songs: [Song]) -> Self {
        Self(title: title, artist: "", thumbnailUrl: songs.lazy.compactMap(\.thumbnailUrl).first,
             playlist: true, songs: songs, asked: false, key: id)
    }
}

/// Sorting, searching and grouping the Downloads page's songs into its Songs / Artists / Albums tabs.
public enum LocalLibraryListing {
    /// `songs` in the order the sort menu asks for. Date orders are newest first, with the title
    /// Comparable quality tuple `(tier, bitDepth, sampleRateHz, kbps)` where lower `tier` means higher audio quality.
    public struct QualityRank: Equatable, Hashable, Sendable {
        public var tier: Int
        public var bitDepth: Int
        public var sampleRateHz: Int
        public var kbps: Int

        public init(tier: Int, bitDepth: Int, sampleRateHz: Int, kbps: Int) {
            self.tier = tier
            self.bitDepth = bitDepth
            self.sampleRateHz = sampleRateHz
            self.kbps = kbps
        }
    }

    /// breaking ties; a track with no date sorts last.
    public static func sorted(_ songs: [Song], by order: LocalMusicSort,
                              qualityOverrides: [String: QualityRank] = [:],
                              customOrder: [String] = []) -> [Song] {
        let indexed = Array(songs.enumerated())
        func titleAscending(_ a: Song, _ b: Song) -> Bool? {
            let result = a.title.compare(b.title, options: .caseInsensitive)
            return result == .orderedSame ? nil : result == .orderedAscending
        }
        let ordered: [(offset: Int, element: Song)]
        switch order {
        case .titleAsc:
            ordered = indexed.sorted { lhs, rhs in titleAscending(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset) }
        case .titleDesc:
            // Lowercased once per song rather than twice per comparison.
            let keys = songs.map { $0.title.lowercased() }
            ordered = indexed.sorted { lhs, rhs in
                let a = keys[lhs.offset], b = keys[rhs.offset]
                return a == b ? lhs.offset < rhs.offset : a > b
            }
        case .dateAdded, .dateModified:
            ordered = indexed.sorted { lhs, rhs in
                let key: (Song) -> Int64 = order == .dateAdded
                    ? { $0.localDateAddedSeconds ?? .min }
                    : { $0.localDateModifiedSeconds ?? .min }
                let a = key(lhs.element), b = key(rhs.element)
                if a != b { return a > b }
                return titleAscending(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
            }
        case .qualityDesc:
            let keys = songs.map { song -> QualityRank in
                if let measured = qualityOverrides[song.videoId] { return measured }
                let parsed = qualitySortKey(for: song)
                return QualityRank(tier: parsed.tier, bitDepth: parsed.bitDepth,
                                   sampleRateHz: parsed.sampleRateHz, kbps: parsed.kbps)
            }
            ordered = indexed.sorted { lhs, rhs in
                let a = keys[lhs.offset], b = keys[rhs.offset]
                if a.tier != b.tier { return a.tier < b.tier }
                if a.bitDepth != b.bitDepth { return a.bitDepth > b.bitDepth }
                if a.sampleRateHz != b.sampleRateHz { return a.sampleRateHz > b.sampleRateHz }
                if a.kbps != b.kbps { return a.kbps > b.kbps }
                return titleAscending(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
            }
        case .custom:
            var rankById: [String: Int] = [:]
            rankById.reserveCapacity(customOrder.count)
            for id in customOrder where rankById[id] == nil {
                rankById[id] = rankById.count
            }
            ordered = indexed.sorted { lhs, rhs in
                switch (rankById[lhs.element.videoId], rankById[rhs.element.videoId]) {
                case let (leftRank?, rightRank?):
                    return leftRank != rightRank ? leftRank < rightRank : lhs.offset < rhs.offset
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return titleAscending(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
                }
            }
        }
        return ordered.map(\.element)
    }

    /// Sort key `(tier, bitDepth, sampleRateHz, kbps)` parsed from `downloadFormat`, `sourceQuality`,
    /// or file extension so quality sorting works deterministically across downloads and local files.
    public static func qualitySortKey(for song: Song) -> (tier: Int, bitDepth: Int, sampleRateHz: Int, kbps: Int) {
        let format = song.downloadFormat?.uppercased() ?? ""
        let pathExt = (song.localPath ?? song.localUri ?? "")
            .split(separator: ".")
            .last?
            .lowercased() ?? ""

        let isLosslessFormat = format.contains("FLAC") || format.contains("ALAC")
            || format.contains("WAV") || format.contains("PCM") || format.contains("LOSSLESS")
            || ["flac", "alac", "wav", "aiff", "aif"].contains(pathExt)
        let isDolby = song.sourceQuality == .dolby
            || format.contains("DOLBY") || format.contains("ATMOS")
            || format.contains("EC-3") || format.contains("E-AC-3") || format.contains("AC-4")

        var bitDepth = 0
        var sampleRateHz = 0
        var kbps = 0

        let tokens = format.replacingOccurrences(of: "·", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        for (idx, token) in tokens.enumerated() {
            if token.contains("/") {
                let parts = token.split(separator: "/")
                if parts.count == 2, let bits = Int(parts[0]), let khz = Double(parts[1]) {
                    bitDepth = max(bitDepth, bits)
                    sampleRateHz = max(sampleRateHz, Int((khz * 1_000.0).rounded()))
                }
            }
            if token.hasSuffix("-BIT"), let bits = Int(token.dropLast(4)) {
                bitDepth = max(bitDepth, bits)
            } else if token == "BIT", idx > 0, let bits = Int(tokens[idx - 1]) {
                bitDepth = max(bitDepth, bits)
            } else if token == "KHZ", idx > 0, let khz = Double(tokens[idx - 1]) {
                sampleRateHz = max(sampleRateHz, Int((khz * 1_000.0).rounded()))
            } else if token.hasSuffix("KHZ"), let khz = Double(token.dropLast(3)) {
                sampleRateHz = max(sampleRateHz, Int((khz * 1_000.0).rounded()))
            } else if token == "KBPS", idx > 0, let rate = Int(tokens[idx - 1]) {
                kbps = max(kbps, rate)
            } else if token.hasSuffix("KBPS"), let rate = Int(token.dropLast(4)) {
                kbps = max(kbps, rate)
            } else if let plainNumber = Int(token), idx > 0,
                      ["AAC", "OPUS", "MP3", "M4A", "VORBIS"].contains(tokens[idx - 1]) {
                kbps = max(kbps, plainNumber)
            }
        }

        let isHiRes = song.sourceQuality == .hiRes
            || format.contains("HI-RES")
            || (isLosslessFormat && (bitDepth > 16 || sampleRateHz > 48_000))

        let tier: Int
        if isDolby {
            tier = 2
        } else if isHiRes {
            tier = 0
        } else if song.sourceQuality == .lossless || isLosslessFormat {
            tier = 1
        } else if song.sourceQuality == .high || kbps >= 220 {
            tier = 3
        } else if song.sourceQuality == .low || kbps > 0 || !format.isEmpty
            || ["aac", "m4a", "mp3", "opus", "ogg"].contains(pathExt) {
            tier = 4
        } else {
            tier = 5
        }
        return (tier, bitDepth, sampleRateHz, kbps)
    }

    /// Whether `song` is a hit for a query typed into the search field: title, artist or album,
    /// case-insensitively.
    public static func matches(_ song: Song, query: String) -> Bool {
        song.title.range(of: query, options: .caseInsensitive) != nil
            || song.artist.range(of: query, options: .caseInsensitive) != nil
            || song.albumName?.range(of: query, options: .caseInsensitive) != nil
    }

    /// The Songs tab: `songs` narrowed by `query` (blank = everything). Pass them already sorted.
    public static func songs(_ songs: [Song], matching query: String) -> [Song] {
        query.isBlank ? songs : songs.filter { matches($0, query: query) }
    }

    /// The Artists tab: one row per artist string, narrowed by name, in name order. Each row keeps
    /// the order of `songs`, so pass them already sorted.
    public static func artists(in songs: [Song], matching query: String = "") -> [LocalArtistGroup] {
        var order: [String] = []
        var groups: [String: [Song]] = [:]
        for song in songs {
            if groups[song.artist] == nil { order.append(song.artist) }
            groups[song.artist, default: []].append(song)
        }
        return order
            .filter { query.isBlank || $0.range(of: query, options: .caseInsensitive) != nil }
            .map { (key: $0.lowercased(), name: $0) }
            .sorted { $0.key < $1.key }
            .map { LocalArtistGroup(name: $0.name, songs: groups[$0.name] ?? []) }
    }

    /// Match Android's directory groups. Media Library assets have no Files directory.
    public static func folders(in songs: [Song], paths: [String: String], importedTitle: String) -> [LocalAlbumGroup] {
        let files = songs.filter { LocalMusicImporter.isImportedID($0.videoId) }
        let groups = Dictionary(grouping: files) { paths[$0.videoId] ?? "" }
        return groups.map { path, tracks in
            let components = path.split(separator: "/")
            let parent = components.dropLast().joined(separator: "/")
            let title = components.last.map(String.init) ?? importedTitle
            return LocalAlbumGroup(title: title, artist: "", thumbnailUrl: tracks.lazy.compactMap(\.thumbnailUrl).first,
                                   playlist: false, songs: sorted(tracks, by: .titleAsc), asked: false,
                                   key: "folder:\(path)", folderParent: parent)
        }.sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }
    }

    /// The Albums tab: the releases downloaded whole, then whatever else the files' own album tags
    /// group up, narrowed by title or artist.
    ///
    /// Merged rather than shown as separate sections because they are the same kind of thing to
    /// whoever is looking. What matters is that the *named* ones win a collision: an album
    /// downloaded whole also stamps its name onto each track, so without this every one would
    /// appear twice. Releases lead, because a tag grouping is a guess and a recorded release is not.
    public static func albums(in songs: [Song], collections: [DownloadedCollection], matching query: String = "") -> [LocalAlbumGroup] {
        let asked = collections.map { collection in
            LocalAlbumGroup(
                title: collection.title,
                artist: collection.subtitle.isBlank ? (collection.songs.first?.artist ?? "") : collection.subtitle,
                thumbnailUrl: collection.thumbnailUrl,
                playlist: collection.playlist,
                songs: collection.songs,
                asked: true,
                key: "asked:\(collection.id)"
            )
        }
        let claimed = Set(asked.map { $0.title.lowercased() })
        var order: [String] = []
        var groups: [String: [Song]] = [:]
        for song in songs {
            // No album is every track that never said what release it was off, and there is no row
            // to draw for "no album" — those are the Songs tab's alone.
            guard let name = song.albumName else { continue }
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(song)
        }
        let derived = order.compactMap { name -> LocalAlbumGroup? in
            guard !claimed.contains(name.lowercased()), let group = groups[name] else { return nil }
            return LocalAlbumGroup(
                title: name,
                artist: group.first?.artist ?? "",
                thumbnailUrl: group.lazy.compactMap(\.thumbnailUrl).first,
                playlist: false,
                songs: group,
                asked: false,
                key: "tagged:\(name)"
            )
        }
        return (asked + derived)
            .map { (key: $0.title.lowercased(), album: $0) }
            .sorted { lhs, rhs in
                if lhs.album.asked != rhs.album.asked { return lhs.album.asked }
                return lhs.key < rhs.key
            }
            .map(\.album)
            .filter { album in
                query.isBlank
                    || album.title.range(of: query, options: .caseInsensitive) != nil
                    || album.artist.range(of: query, options: .caseInsensitive) != nil
            }
    }
}
