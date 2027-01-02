import CryptoKit
import Foundation

/// The lyrics last found for each track, kept on disk so a track still has them with no
/// connection (the offline backup plays without one). Written whenever a lookup succeeds, read
/// only when one comes back empty: the network's answer always wins. The provider a listener
/// picked for a song is kept apart, with its lyrics, and is read first.
public final class LyricsDiskStore: Sendable {
    /// How many tracks are kept; the oldest go first.
    static let limit = 3_000

    private let directory: URL
    /// Where each song's choice is kept, one small file per song; nil keeps none.
    private let choicesDirectory: URL?

    /// - Parameters:
    ///   - directory: the lyrics found automatically, kept out of device backups since they can
    ///     be fetched again.
    ///   - choicesDirectory: what the listener chose for a song, which is theirs and is backed up
    ///     with the device, so it must not be inside `directory`.
    public init(directory: URL, choicesDirectory: URL? = nil) {
        self.directory = directory
        self.choicesDirectory = choicesDirectory
    }

    /// `Application Support/BitChord/Lyrics` for what was found, and `LyricsChoices` beside it for
    /// what the listener chose.
    public static var standard: LyricsDiskStore {
        let app = URL.applicationSupportDirectory.appending(path: "BitChord", directoryHint: .isDirectory)
        return LyricsDiskStore(directory: app.appending(path: "Lyrics", directoryHint: .isDirectory),
                               choicesDirectory: app.appending(path: "LyricsChoices", directoryHint: .isDirectory))
    }

    /// Bumped when the saved shape changes; a file of another version is treated as not saved.
    /// A change to how `LyricLine` is coded must bump `choiceVersion` too.
    private static let version = 1

    private struct Saved: Codable {
        var version: Int
        var source: String
        var lines: [LyricLine]
    }

    /// A digest of the id: no two ids share a file, and no id can name a path outside the directory.
    private func file(for videoId: String, in folder: URL) -> URL? {
        guard !videoId.isEmpty else { return nil }
        let name = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    public func save(_ result: LyricsResult, for videoId: String) {
        guard let file = file(for: videoId, in: directory) else { return }
        if result.source == .spicyLyrics {
            // Older builds cached community lyrics. Keep any other provider's offline fallback.
            struct Header: Decodable { let source: String }
            if let data = try? Data(contentsOf: file),
               let header = try? JSONDecoder().decode(Header.self, from: data),
               header.source == LyricsSource.spicyLyrics.rawValue {
                try? FileManager.default.removeItem(at: file)
            }
            return
        }
        guard let data = try? JSONEncoder().encode(Saved(version: Self.version, source: result.source.rawValue, lines: result.lines)) else { return }
        Self.prepare(directory, excludedFromBackup: true)
        try? data.write(to: file, options: .atomic)
        // ponytail: pruned on a random one in fifty saves, off the caller's thread; an index if
        // the listing ever shows up in a profile.
        if Int.random(in: 0..<50) == 0 { Task.detached(priority: .utility) { [directory] in LyricsDiskStore.prune(directory) } }
    }

    public func load(_ videoId: String) -> LyricsResult? {
        guard let file = file(for: videoId, in: directory), let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == Self.version,
              let source = LyricsSource(rawValue: saved.source), !saved.lines.isEmpty else { return nil }
        if source == .spicyLyrics {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // Saved before last words were given a length, a file keeps the clipped ones until the
        // next lookup that succeeds writes it again.
        return LyricsResult(source: source, lines: saved.lines.holdingClippedLastWords())
    }

    /// Creates `folder` if it is missing.
    private static func prepare(_ folder: URL, excludedFromBackup: Bool) {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard excludedFromBackup else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = folder
        try? folder.setResourceValues(values)
    }

    /// Keeps the newest `limit` files in `folder`; a folder inside it is not one of them.
    static func prune(_ folder: URL, keeping limit: Int = LyricsDiskStore.limit) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let listed = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        let files: [(URL, Date)] = listed.compactMap { file in
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (file, values.contentModificationDate ?? .distantPast)
        }
        guard files.count > limit else { return }
        for (file, _) in files.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: The listener's choice for a song

    /// Reads and writes of choices, in the order they were made: a choice forgotten and then
    /// read back must not find the old one. No lowered priority: every song's lookup waits on a
    /// read here.
    private let choices = DispatchQueue(label: "LyricsDiskStore.choices")

    /// Bumped when the saved choice's shape changes; a file of another version is no choice. 2
    /// keeps an offset per provider; version 1 never shipped, so it is not read.
    private static let choiceVersion = 2

    private struct SavedChoice: Codable {
        var version: Int
        var source: String?
        var lines: [LyricLine]?
        var offsets: [SavedOffset]?
    }

    private struct SavedOffset: Codable {
        /// Nil for the lyrics read out of the song's own file.
        var source: String?
        var ms: Int
    }

    func choiceFile(for videoId: String) -> URL? {
        choicesDirectory.flatMap { file(for: videoId, in: $0) }
    }

    /// What the listener chose for `videoId`; a missing, unreadable or outdated file is no choice.
    func choice(for videoId: String) async -> LyricsSongChoice {
        await withCheckedContinuation { continuation in
            choices.async { continuation.resume(returning: self.readChoice(videoId)) }
        }
    }

    /// Keeps `choice` for `videoId`; an empty one removes the song's file.
    func saveChoice(_ choice: LyricsSongChoice, for videoId: String) {
        choices.async { self.writeChoice(choice, for: videoId) }
    }

    private func readChoice(_ videoId: String) -> LyricsSongChoice {
        guard let file = choiceFile(for: videoId), let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(SavedChoice.self, from: data), saved.version == Self.choiceVersion else { return LyricsSongChoice() }
        // Pruned by last use, so a song still played keeps a choice made long ago.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        var choice = LyricsSongChoice()
        if let source = saved.source.flatMap(LyricsSource.init(rawValue:)), let lines = saved.lines, !lines.isEmpty {
            if source != .spicyLyrics {
                choice.picked = LyricsResult(source: source, lines: lines.holdingClippedLastWords())
            }
        }
        for offset in saved.offsets ?? [] {
            let source = offset.source.flatMap(LyricsSource.init(rawValue:))
            if offset.source == nil || source != nil { choice.offsets[source] = LyricsOffset.clamp(offset.ms) }
        }
        return choice
    }

    private func writeChoice(_ choice: LyricsSongChoice, for videoId: String) {
        guard let file = choiceFile(for: videoId), let folder = choicesDirectory else { return }
        var choice = choice
        if choice.picked?.source == .spicyLyrics { choice.picked = nil }
        guard choice != LyricsSongChoice() else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let saved = SavedChoice(version: Self.choiceVersion, source: choice.picked?.source.rawValue, lines: choice.picked?.lines,
                                offsets: choice.offsets.map { SavedOffset(source: $0.key?.rawValue, ms: $0.value) })
        guard let data = try? JSONEncoder().encode(saved) else { return }
        Self.prepare(folder, excludedFromBackup: false)
        try? data.write(to: file, options: .atomic)
        // Off the queue, so no song's read waits behind a listing of the folder.
        if Int.random(in: 0..<50) == 0 { Task.detached(priority: .utility) { LyricsDiskStore.prune(folder) } }
    }
}

/// What the listener settled for one song, kept on the device apart from the automatic results.
struct LyricsSongChoice: Equatable, Sendable {
    /// The provider picked for the song in the provider sheet, with the lyrics it gave, so they
    /// show again with no connection. Nil leaves the choice to the lookup.
    var picked: LyricsResult? = nil
    /// The song's own timing offsets, in place of the one every song shares, each for the
    /// provider whose lyrics it was set on (nil for the lyrics read out of the song's own file):
    /// providers time the same song differently, so one means nothing for another's lines.
    var offsets: [LyricsSource?: Int] = [:]
}
