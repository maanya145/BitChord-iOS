import BitChordCore
import Foundation
import os

// MARK: - BetterLyrics

/// Word-timed lyrics from BetterLyrics — the backend behind the YouTube Music browser
/// extension of the same name.
///
/// One key-less call keyed on title, artist and duration, answering with Apple Music's own
/// TTML: no track-id lookup, no token to scrape, no login, and per-syllable timing.
///
/// This is the extension's original host. The project's newer Cloudflare API puts the same
/// endpoint behind a Turnstile challenge, which a native client has no way to answer.
public struct BetterLyricsProvider: LyricsProvider {
    public enum Endpoint: String, Sendable {
        /// Apple Music TTML.
        case apple = "https://lyrics-api.boidu.dev/getLyrics"
        /// QQ Music's karaoke timings through BetterLyrics' Portato endpoint.
        case portato = "https://lyrics-api.boidu.dev/qq/getLyrics"
    }

    private let http: LyricsHTTP
    private let endpoint: Endpoint

    public init(endpoint: Endpoint = .apple, session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
        self.endpoint = endpoint
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        await lyrics(title: request.title, artist: request.artist, durationMs: request.durationMs, album: request.album)?.answer
    }

    public func lyrics(title: String, artist: String, durationMs: Int, album: String? = nil) async -> [LyricLine]? {
        var query = [("s", title), ("a", artist)]
        let seconds = durationMs / 1000
        if seconds > 0 { query.append(("d", String(seconds))) }
        if let album, !album.kIsBlank { query.append(("al", album)) }
        guard let body = await http.get(LyricsURL.make(endpoint.rawValue, query)) else { return nil }
        return ProviderLyrics.parse(body)
    }
}

// MARK: - lrc.red

/// lrc.red's documents, downloaded once for every source that wants one. BiniLyrics' search
/// answers with the very URL lrc.red asks for when handed the recording that search found, so
/// a lookup would otherwise fetch each document twice. A download runs in a task of its own:
/// the source that loses the race is cancelled, and that must not take the other's copy with it.
/// The cancelled source itself stops waiting at once, since the lookup waits for it to finish,
/// and a download nobody is waiting for any more is called off.
actor LyricsDocuments {
    private struct Download {
        let id: UUID
        let task: Task<String?, Never>
        var waiters = 0
        var done = false
    }

    /// Enough for the documents of the lookups a quick skip through a few songs starts.
    private static let kept = 4
    private let http: LyricsHTTP
    private var downloads: [URL: Download] = [:]
    private var order: [URL] = []

    init(session: URLSession) {
        http = LyricsHTTP(session: session)
    }

    func get(_ url: URL) async -> String? {
        if Task.isCancelled { return nil }
        let id = downloads[url]?.id ?? start(url)
        guard let task = downloads[url]?.task else { return nil }
        downloads[url]?.waiters += 1
        let body = await Self.value(of: task)
        guard downloads[url]?.id == id else { return body }
        downloads[url]?.waiters -= 1
        if Task.isCancelled, let left = downloads[url], left.waiters == 0, !left.done {
            task.cancel()
            forget(url, id: id)
        }
        return body
    }

    private func start(_ url: URL) -> UUID {
        let http = http
        let id = UUID()
        let task = Task {
            let body = await http.get(url)
            self.finished(url, id: id, kept: body != nil)
            return body
        }
        downloads[url] = Download(id: id, task: task)
        order.append(url)
        // Only a finished document is let go: one still downloading has waiters that may yet
        // call it off.
        if order.count > Self.kept, let oldest = order.firstIndex(where: { downloads[$0]?.done == true }) {
            downloads[order.remove(at: oldest)] = nil
        }
        return id
    }

    /// A failure is not kept: the next lookup asks again.
    private func finished(_ url: URL, id: UUID, kept: Bool) {
        guard downloads[url]?.id == id else { return }
        if kept { downloads[url]?.done = true } else { forget(url, id: id) }
    }

    private func forget(_ url: URL, id: UUID) {
        guard downloads[url]?.id == id else { return }
        downloads[url] = nil
        order.removeAll { $0 == url }
    }

    /// `download`'s body, or nil as soon as the waiting task is cancelled, leaving the download
    /// running for anyone else waiting on it.
    private static func value(of download: Task<String?, Never>) async -> String? {
        let waiting = OSAllocatedUnfairLock<CheckedContinuation<String?, Never>?>(initialState: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.withLock { $0 = continuation }
                if Task.isCancelled { waiting.withLock { waiter in defer { waiter = nil }; return waiter }?.resume(returning: nil); return }
                Task {
                    let body = await download.value
                    waiting.withLock { waiter in defer { waiter = nil }; return waiter }?.resume(returning: body)
                }
            }
        } onCancel: {
            waiting.withLock { waiter in defer { waiter = nil }; return waiter }?.resume(returning: nil)
        }
    }
}

/// Apple Music TTML, per syllable, filed by ISRC. Every document lives at
/// `https://lrc.red/s/{ISRC}.ttml`, so a track whose recording is already known costs one request
/// and cannot come back as the wrong edit. That is the usual case: BiniLyrics answers its searches
/// out of this same catalogue, and `LyricsRepository` hands the ISRC it settles on to every source.
///
/// Without one, lrc.red's own free-text search is asked with the title and artist, and its hits go
/// through the same matcher as BiniLyrics' rather than being taken in the order it ranks them.
/// Line-synced entries are TTML too, so one parser reads both.
public struct LrcRedProvider: LyricsProvider {
    private static let base = "https://lrc.red/"
    /// `CC-XXX-YY-NNNNN`, dashes dropped (a file's tag may keep them), and nothing else goes into a path.
    private static let isrcPattern = LyricsRegex("[A-Z]{2}[A-Z0-9]{3}[0-9]{7}")

    /// One search hit.
    struct Hit: Hashable, Sendable {
        var isrc: String?
        var title: String?
        var artist: String?
        /// Seconds, fractional.
        var duration: Double?
    }

    private let http: LyricsHTTP
    private let documents: LyricsDocuments

    public init(session: URLSession = BitChordHTTP.session) {
        self.init(session: session, documents: LyricsDocuments(session: session))
    }

    init(session: URLSession, documents: LyricsDocuments) {
        http = LyricsHTTP(session: session)
        self.documents = documents
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        let known = request.isrc.flatMap(Self.documentURL)
        if let known, let found = await document(known) { return found }
        if Task.isCancelled { return nil }
        // A known recording lrc.red doesn't have, such as a local file tagged with a release it
        // never indexed, still gets a search: the same song is often filed under a sibling
        // release's code.
        guard let hit = await search(request),
              let found = hit.isrc.flatMap(Self.documentURL), found != known
        else { return nil }
        // A sibling release can supply the words, but mustn't replace a known recording.
        if known == nil {
            var answer = await document(found)
            answer?.isrc = hit.isrc?.kTrimmed.uppercased().replacingOccurrences(of: "-", with: "")
            return answer
        }
        return await document(found)
    }

    static func documentURL(_ isrc: String) -> URL? {
        let code = isrc.kTrimmed.uppercased().replacingOccurrences(of: "-", with: "")
        return isrcPattern.matches(code) ? URL(string: base + "s/" + code + ".ttml") : nil
    }

    private func document(_ url: URL) async -> LyricsProviderAnswer? {
        guard let ttml = await documents.get(url) else { return nil }
        return TTMLLyrics.answer(ttml)
    }

    private func search(_ request: LyricsProviderRequest) async -> Hit? {
        let query = (request.title + " " + request.artist).kTrimmed
        guard !query.isEmpty else { return nil }
        guard let body = await http.get(LyricsURL.make(Self.base + "search.json", [("q", query)])) else { return nil }
        let hits = Self.hits(body).filter { $0.isrc.flatMap(Self.documentURL) != nil }
        return HitName.best(hits, title: request.title, artist: request.artist, durationMs: request.durationMs,
                            name: \.title, credited: \.artist, seconds: \.duration)
    }

    static func hits(_ body: String) -> [Hit] {
        guard let hits = LyricsJSON.parse(body)?.object?["hits"]?.array else { return [] }
        return hits.compactMap(\.object).map { hit in
            Hit(
                isrc: hit["isrc"]?.content,
                title: hit["title"]?.content,
                artist: hit["artist"]?.content,
                duration: hit["duration"]?.double
            )
        }
    }
}

// MARK: - BiniLyrics

/// Apple Music TTML again, from a third host — and the only one here that will answer to a
/// recording rather than to a name.
///
/// The catalogue is the same one BetterLyrics serves; what it adds is a different matcher
/// over it, which finds tracks BetterLyrics misses, particularly outside the
/// English-language releases, and an index by ISRC. A song can exist as a single at 205
/// seconds and an album cut at 206 with different words in places; an ISRC
/// names one recording, so a lookup that has one cannot come back with the wrong edit.
///
/// A search here also *reports* the ISRC of whatever it matched, which is where
/// `LyricsRepository` gets one to hand to the sources that can use it: this asks by name
/// once, and everything afterwards can ask by recording.
///
/// Two requests either way — the search returns a URL rather than the document, so the TTML
/// is a second fetch from the storage host. (The API host now redirects to lrc.red;
/// `URLSession` follows that the way OkHttp did.)
public final class BiniLyricsProvider: LyricsProvider, LyricsRecordingIdentifier, Sendable {
    private static let base = "https://lyrics-api.binimum.org/"

    /// One search hit.
    struct Hit: Hashable, Sendable {
        var trackName: String?
        var artistName: String?
        var albumName: String?
        var duration: Int?
        var isrc: String?
        /// `word` or `line`; the document itself is the authority.
        var timingType: String?
        var lyricsURL: String?
    }

    private let http: LyricsHTTP
    /// What the last searches `identify` made found, a miss included (nil), so the lyrics
    /// fetch that follows it in the same lookup does not search twice (Android handed the hit
    /// through the repository).
    private let recentHits = OSAllocatedUnfairLock(initialState: [LyricsProviderRequest: Hit?]())
    private let documents: LyricsDocuments

    public convenience init(session: URLSession = BitChordHTTP.session) {
        self.init(session: session, documents: LyricsDocuments(session: session))
    }

    init(session: URLSession, documents: LyricsDocuments) {
        http = LyricsHTTP(session: session)
        self.documents = documents
    }

    /// Which recording this is, without fetching its words. The search is a couple of
    /// hundred bytes, and it is the only request any source makes whose answer is useful to
    /// the *other* sources.
    public func identify(_ request: LyricsProviderRequest) async throws -> String? {
        let hit = await search(request)
        // Cut off by the deadline is not an answer.
        if Task.isCancelled { return nil }
        recentHits.withLock { hits in
            if hits.count > 16 { hits.removeAll() }
            hits.updateValue(hit, forKey: request.withoutISRC)
        }
        return hit?.isrc.flatMap { $0.kIsBlank ? nil : $0 }
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        switch recentHits.withLock({ $0[request.withoutISRC] }) {
        case let remembered??:
            if let found = await lyrics(for: remembered) { return found }
        case .some(.none) where request.isrc?.kIsBlank ?? true:
            // `identify` made this same search by name and nothing matched.
            return nil
        default:
            break
        }
        guard let hit = await search(request) else { return nil }
        return await lyrics(for: hit)
    }

    func search(_ request: LyricsProviderRequest) async -> Hit? {
        var query = [(String, String)]()
        let byRecording = request.isrc.map { !$0.kIsBlank } ?? false
        if byRecording, let isrc = request.isrc {
            // Nothing else is worth sending: the recording is named, and a title alongside
            // it could only ever disagree with it.
            query.append(("isrc", isrc))
        } else {
            query.append(("track", request.title))
            query.append(("artist", request.artist))
            if let album = request.album, !album.kIsBlank { query.append(("album", album)) }
            if request.seconds > 0 { query.append(("duration", String(request.seconds))) }
        }
        // A miss is a 404 here rather than an empty result set, which `get` turns into nil.
        guard let body = await http.get(LyricsURL.make(Self.base, query)) else { return nil }
        let hits = Self.hits(body)
        if byRecording { return hits.first }
        return HitName.best(hits, title: request.title, artist: request.artist, durationMs: request.durationMs,
                            name: \.trackName, credited: \.artistName, seconds: { $0.duration.map { Double($0) } })
    }

    /// The document a search already found, fetched and parsed.
    private func lyrics(for hit: Hit) async -> LyricsProviderAnswer? {
        guard let document = hit.lyricsURL.flatMap({ $0.kIsBlank ? nil : URL(string: $0) }),
              let ttml = await documents.get(document)
        else { return nil }
        return TTMLLyrics.answer(ttml, isrc: hit.isrc.flatMap { $0.kIsBlank ? nil : $0 })
    }

    static func hits(_ body: String) -> [Hit] {
        guard let results = LyricsJSON.parse(body)?.object?["results"]?.array else { return [] }
        return results.compactMap(\.object).map { hit in
            Hit(
                trackName: hit["track_name"]?.content,
                artistName: hit["artist_name"]?.content,
                albumName: hit["album_name"]?.content,
                duration: hit["duration"]?.long,
                isrc: hit["isrc"]?.content,
                timingType: hit["timing_type"]?.content,
                lyricsURL: hit["lyricsUrl"]?.content
            )
        }
    }
}

/// How a name search's hit, on BiniLyrics or lrc.red, is held up against the playing track.
private enum HitName {
    static let bracketed = LyricsRegex(#"[(\[][^)\]]*[)\]]"#)
    static let artistSeparators = LyricsRegex(
        javaSpace + "*(?:,|&|;|/|" + javaSpace + "+and" + javaSpace + "+|" + javaSpace + "+x" + javaSpace + "+|"
            + javaSpace + "+with" + javaSpace + "+|" + javaSpace + #"+feat\.?"# + javaSpace + "+|"
            + javaSpace + #"+ft\.?"# + javaSpace + "+)" + javaSpace + "*",
        caseInsensitive: true
    )

    /// Bracket words that make it a different recording, not a different label.
    static let versionWords: Set<String> = [
        "live", "remix", "remixed", "mix", "acoustic", "unplugged", "instrumental",
        "karaoke", "cappella", "acapella", "demo", "edit", "version", "cover",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "extended",
    ]

    /// "Song (Live) - 2011 Remaster" is "song".
    static func core(_ title: String) -> String {
        normalized(bracketed.replacing(in: title, with: " ").kSubstringBefore(" - ")).kIfBlank(normalized(title))
    }

    /// The version words in the parts `core` throws away.
    static func version(_ title: String) -> Set<String> {
        let extras = bracketed.allMatches(in: title).map(\.value).joined(separator: " ") + " " + title.kSubstringAfter(" - ", missing: "")
        return Set(normalized(extras).split(separator: " ").map(String.init).filter { versionWords.contains($0) })
    }

    static func artists(_ artist: String) -> Set<String> {
        Set(artistSeparators.split(artist).map(normalized).filter { !$0.isEmpty })
    }

    /// The hit that is this recording, or nil if none of them is sure to be. A name search ranks
    /// freely and can put a DJ-mix medley, a remix or an a cappella mix first, and an ISRC taken
    /// from BiniLyrics' hit is handed to every other source, so the wrong hit costs more than one
    /// source's own answer.
    ///
    /// Every test is a requirement rather than a score, since a miss lets the other sources
    /// try by name and the wrong words in time with the right song help nobody:
    ///  - the title outside its brackets and any " - " suffix is the same;
    ///  - the words in those brackets that name a different recording (live, remix,
    ///    acoustic…) are the same on both sides; "Remastered" or a film's name don't count;
    ///  - at least one credited artist is shared;
    ///  - the length is within 3 s, when both are known.
    ///
    /// Of the hits that pass, the closest in length wins, and the search's own rank breaks a tie.
    static func best<Hit>(
        _ hits: [Hit],
        title: String,
        artist: String,
        durationMs: Int,
        name: (Hit) -> String?,
        credited: (Hit) -> String?,
        seconds hitSeconds: (Hit) -> Double?
    ) -> Hit? {
        let wantedTitle = core(title)
        let wantedVersion = version(title)
        let wantedArtists = artists(artist)
        let seconds = Double(durationMs) / 1000

        func distance(_ hit: Hit) -> Double {
            guard durationMs > 0, let duration = hitSeconds(hit) else { return 0 }
            return abs(duration - seconds)
        }

        return hits.filter { hit in
            guard let hitName = name(hit) else { return false }
            return core(hitName) == wantedTitle
                && version(hitName) == wantedVersion
                && (wantedArtists.isEmpty || !artists(credited(hit) ?? "").isDisjoint(with: wantedArtists))
                && distance(hit) <= 3
        }.kMinBy(distance)
    }

    /// Lower case, accents off ("ROSÉ" is "rose"), and only letters and digits.
    static func normalized(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in value.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            out.append(scalar.kIsLetterOrDigit ? scalar : " " as Unicode.Scalar)
        }
        return String(out).split(separator: " ").joined(separator: " ")
    }
}

extension LyricsProviderRequest {
    /// The same search without the ISRC — what `identify` was asked before it knew one.
    fileprivate var withoutISRC: LyricsProviderRequest {
        var copy = self
        copy.isrc = nil
        copy.videoId = ""
        return copy
    }
}

// MARK: - LyricsPlus

/// Syllable-timed lyrics from LyricsPlus, the open backend behind the YouLy+ extension. It
/// aggregates Apple Music, QQ Music and others, and its v2 response is the
/// finest-grained of the providers here — Apple's own syllable splits.
///
/// The catch is hosting: it runs on volunteer mirrors, and at any given moment most of them
/// are rate-limited, out of Vercel credit or simply gone. The extension's answer, copied
/// here, is to ask all of them at once and take the first real answer. The winner is
/// remembered so the next track goes straight to a host that was up a minute ago.
public final class LyricsPlusProvider: LyricsProvider, Sendable {
    static let mirrors = [
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.atomix.one",
        "https://lyricsplus.binimum.org",
        "https://lyricsplus.prjktla.workers.dev",
        "https://lyricsplus-seven.vercel.app",
        "https://lyrics-plus-backend.vercel.app",
    ]

    private let http: LyricsHTTP
    private let lastGood = OSAllocatedUnfairLock<String?>(initialState: nil)

    public init(session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        await lyrics(title: request.title, artist: request.artist, durationMs: request.durationMs, album: request.album, isrc: request.isrc)?.answer
    }

    public func lyrics(title: String, artist: String, durationMs: Int, album: String? = nil, isrc: String? = nil) async -> [LyricLine]? {
        let hosts: [String]
        if let good = lastGood.withLock({ $0 }) {
            hosts = [good] + Self.mirrors.filter { $0 != good }
        } else {
            hosts = Self.mirrors
        }

        // Take the first mirror to answer with something usable rather than the first to
        // answer at all — a mirror that 404s this track shouldn't beat one that has it.
        return await withTaskGroup(of: (String, [LyricLine]?).self) { group in
            for host in hosts {
                group.addTask { (host, await self.fetch(host: host, title: title, artist: artist, durationMs: durationMs, album: album, isrc: isrc)) }
            }
            for await (host, lines) in group {
                if let lines, !lines.isEmpty {
                    lastGood.withLock { $0 = host }
                    group.cancelAll()
                    return lines
                }
            }
            return nil
        }
    }

    private func fetch(host: String, title: String, artist: String, durationMs: Int, album: String?, isrc: String?) async -> [LyricLine]? {
        var query = [("title", title), ("artist", artist)]
        let seconds = durationMs / 1000
        if seconds > 0 { query.append(("duration", String(seconds))) }
        if let album, !album.kIsBlank { query.append(("album", album)) }
        // Sent alongside the name rather than instead of it: unlike BiniLyrics this backend
        // aggregates several catalogues, and the ones with no ISRC index still need something
        // to match on.
        if let isrc, !isrc.kIsBlank { query.append(("isrc", isrc)) }
        guard let body = await http.get(LyricsURL.make(host + "/v2/lyrics/get", query)),
              let response = Response(json: body)
        else { return nil }
        return Self.parse(response).nonEmpty
    }

    struct Response {
        var type: String?
        var lines: [Line]?
        /// Declared voices: id → (type, alias).
        var agents: [(id: String, type: String?, alias: String?)] = []

        /// The declared voices, keyed the way the lines refer to them — by alias where one is
        /// given, which is what a line's `singer` actually holds.
        var agentTypes: [String: String] {
            var types = [String: String]()
            for agent in agents {
                guard let type = agent.type else { continue }
                types[agent.alias ?? agent.id] = type
            }
            return types
        }

        init(type: String? = nil, lines: [Line]? = nil, agents: [(id: String, type: String?, alias: String?)] = []) {
            self.type = type
            self.lines = lines
            self.agents = agents
        }

        init?(json body: String) {
            guard let root = LyricsJSON.parse(body)?.object else { return nil }
            type = root["type"]?.content
            if let array = root["lyrics"]?.array {
                var lines = [Line]()
                for entry in array {
                    guard let line = entry.object else { return nil }
                    lines.append(Line(
                        time: line["time"]?.long,
                        duration: line["duration"]?.long,
                        text: line["text"]?.content,
                        syllabus: line["syllabus"]?.array?.compactMap { syllable in
                            syllable.object.map {
                                Syllable(time: $0["time"]?.long, duration: $0["duration"]?.long, text: $0["text"]?.content)
                            }
                        },
                        element: line["element"]
                    ))
                }
                self.lines = lines
            }
            if let agents = root["metadata"]?["agents"]?.object {
                self.agents = agents.entries.map { entry in
                    (entry.key, entry.value["type"]?.content, entry.value["alias"]?.content)
                }
            }
        }
    }

    struct Line {
        var time: Int?
        var duration: Int?
        var text: String?
        var syllabus: [Syllable]?
        /// Raw: an object carrying `singer` on the current API and a bare array of tags on the
        /// older one. Read as raw JSON so a payload using the other shape doesn't fail.
        var element: LyricsJSON?
    }

    struct Syllable {
        var time: Int?
        var duration: Int?
        var text: String?
    }

    static func parse(_ response: Response) -> [LyricLine] {
        let sung = (response.lines ?? []).compactMap { line -> (LyricLine, LyricsJSON?)? in
            guard let start = line.time else { return nil }
            let words = mergeSyllables(line.syllabus ?? [])
            if let first = words.first {
                return (LyricLine(timeMs: min(start, first.startMs), text: words.map(\.text).joined(separator: " "), words: words), line.element)
            }
            // Some sources are only line-synced; still worth showing. The line's duration is
            // the only end it gets, and without it an interlude can't be told from a slowly
            // sung line.
            if let text = line.text, !text.kIsBlank {
                let end = line.duration.flatMap { $0 > 0 ? start + $0 : nil }
                return (LyricLine(timeMs: start, text: text.kTrimmed, sungUntilMs: end), line.element)
            }
            return nil
        }.kSortedBy(\.0.timeMs)

        let sides = lineAlignments(singers: sung.map { singer(of: $0.1) }, types: response.agentTypes)
        return sung.enumerated().map { index, entry in
            var line = entry.0
            // A payload that names no voices at all can still mark a line as the answering
            // side, which is how the older shape of this API said the same thing.
            line.alignment = sides[index] == .end || saysOpposite(entry.1) ? .end : .start
            return line
        }.withInstrumentalGaps()
    }

    private static func singer(of element: LyricsJSON?) -> String? {
        guard let singer = element?.object?["singer"], singer.isPrimitive else { return nil }
        return singer.content
    }

    /// The older shape: `element` as a list of tags, one of which is the side.
    private static func saysOpposite(_ element: LyricsJSON?) -> Bool {
        guard let tags = element?.array else { return false }
        return tags.contains { tag in
            guard case .string(let value) = tag else { return false }
            return value == "opposite" || value == "right"
        }
    }

    /// Glues syllables back into words. The API's own spacing is the word boundary: it
    /// emits `"e"` then `"nough "`, and the trailing space is the only thing saying those
    /// are one word. Splitting on the syllable instead would render "e nough". The API
    /// writes every space it means, so a Latin line with none in it is one split word.
    private static func mergeSyllables(_ syllables: [Syllable]) -> [LyricWord] {
        gluedWords(syllables.compactMap { syllable -> TimedRun? in
            guard let text = syllable.text, let time = syllable.time else { return nil }
            let (end, overflow) = time.addingReportingOverflow(syllable.duration ?? 0)
            return TimedRun(startMs: time, endMs: overflow ? time : end, raw: text)
        }, spacingIsExplicit: true)
    }
}
