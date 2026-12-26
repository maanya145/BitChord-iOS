import BitChordCore
import Foundation
import os

/// Where the player gets its lyrics.
///
/// The sources (`LyricsSource`), tried in the user's priority order; a hidden one is never
/// asked, whatever the saved settings say:
///  - lrc.red, Apple Music TTML filed by ISRC and the catalogue BiniLyrics itself answers from.
///  - BiniLyrics and BetterLyrics — Apple Music TTML, per-syllable, from
///    independent hosts so one having a bad day doesn't cost the timing.
///  - LyricsPlus — the YouLy+ backend; finest timing of the lot, flakiest hosting.
///  - Unison — contributed rather than licensed; thin, occasionally the only place a track exists.
///  - LRCLIB, KuGou — line-synced, but between them almost always up.
///  - YouTube captions and the YouTube Music Lyrics tab — keyed on the playing video.
///  - Genius — plain text, last resort.
///
/// Every enabled source is asked *at the same time*, but their answers are taken in order:
/// the loop awaits them one at a time in that sequence, so a lower-priority source finishing
/// first never preempts one still pending ahead of it. Asked one after another instead, a
/// miss on each source would cost its own round trip before the next was even tried, and a
/// track with no lyrics anywhere would spend the best part of a minute finding that out.
///
/// A word-timed answer wins outright. Failing that, a line-timed one is taken from the
/// highest-priority source that had it — better a whole line lighting up in sync than the
/// right animation on lyrics that don't exist.
///
/// ### Matching on the recording
///
/// Everything above matches a *name*, and a name is ambiguous in a way that matters: a
/// single and its album cut share a title, an artist and very nearly a length, and
/// routinely differ in the words. An ISRC names one recording and settles it. lrc.red,
/// BiniLyrics and LyricsPlus accept one, and BiniLyrics is also the one that hands them out.
///
/// So the recording is settled *before* anybody is asked for words: one small search
/// against BiniLyrics, capped at `identifyTimeout` and remembered against the video id and the
/// length it was matched at — a track asked about twice pays for this once, and a copy of
/// another length is identified for that length. A downloaded or local file can skip it: its
/// own tags name the recording (`LyricsTrack.isrc`).
///
/// Only run when BiniLyrics is enabled. A source somebody has turned off is a source this
/// app does not contact — not even for something it would only use to help the others.
public final class LyricsRepository: Sendable {
    /// A repository on the app's HTTP stack (``BitChordHTTP``) with every built-in provider.
    public static let shared = LyricsRepository()

    /// Longest the lookup will wait to find out which recording this is. Short on purpose:
    /// knowing the recording makes every match better, but not knowing it only puts things
    /// back where they were a release ago, and a lyrics panel sitting empty because one host
    /// is having a slow morning is a worse failure than a fuzzy match.
    static let identifyTimeout: TimeInterval = 2.5

    private let providers: [LyricsSource: any LyricsProvider]
    private let identifier: (any LyricsRecordingIdentifier)?
    /// Where found lyrics, and the provider a listener picked for a song, are kept for a track
    /// with no connection; nil keeps nothing.
    let store: LyricsDiskStore?
    private let recordings = LyricsISRCMemory(capacity: 100)

    /// - Parameters:
    ///   - session: the session built-in providers use, except the verified BetterLyrics stream.
    ///   - innerTube: the client the two YouTube sources use; an anonymous
    ///     `LyricsWebRemixClient` on `session` by default.
    ///   - overrides: providers to use instead of the built-in ones, by source.
    ///   - identifier: what settles the recording before the race; the built-in BiniLyrics
    ///     provider by default.
    public init(
        session: URLSession = BitChordHTTP.session,
        innerTube: (any LyricsInnerTubeClient)? = nil,
        overrides: [LyricsSource: any LyricsProvider] = [:],
        identifier: (any LyricsRecordingIdentifier)? = nil,
        store: LyricsDiskStore? = nil
    ) {
        self.store = store
        let innerTube = innerTube ?? LyricsWebRemixClient(session: session)
        let documents = LyricsDocuments(session: session)
        let bini = BiniLyricsProvider(session: session, documents: documents)
        var providers: [LyricsSource: any LyricsProvider] = [
            .lrcRed: LrcRedProvider(session: session, documents: documents),
            .biniLyrics: bini,
            .betterLyrics: BetterLyricsProvider(endpoint: .apple, session: session),
            .betterLyricsPortato: BetterLyricsProvider(endpoint: .portato, session: session),
            .spicyLyrics: SpicyLyricsProvider(),
            .lyricsPlus: LyricsPlusProvider(session: session),
            .simpMusic: SimpMusicProvider(session: session),
            .unison: UnisonProvider(session: session),
            .youtubeTranscript: YouTubeTranscriptLyricsProvider(client: innerTube),
            .youtubeMusic: YouTubeMusicLyricsProvider(client: innerTube),
            .megalobiz: MegalobizProvider(session: session),
            .kuGou: KuGouProvider(session: session),
            .lrcLib: LrcLibProvider(session: session),
            .genius: GeniusProvider(session: session),
        ]
        for (source, provider) in overrides { providers[source] = provider }
        self.providers = providers
        self.identifier = identifier ?? (overrides[.biniLyrics] == nil ? bini : overrides[.biniLyrics] as? any LyricsRecordingIdentifier)
    }

    /// Lyrics for `track` under the user's settings: nothing is contacted when synced lyrics
    /// are off or every source is unticked.
    public func lyrics(
        for track: LyricsTrack,
        preferences: LyricsPreferences,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)? = nil
    ) async -> LyricsResult? {
        let found = await lyrics(
            for: track,
            sources: preferences.activeSources,
            order: preferences.sourceOrder,
            prioritizeSyllableSync: preferences.prioritizeSyllableSync,
            onEvent: onEvent
        )
        if let found {
            store?.save(found, for: track.videoId)
            return found
        }
        // Nothing came back (no connection, usually): what was found last time, if lyrics are on.
        // Only from a source that is still switched on, and reported the way a live answer is, so
        // the provider picker shows the row the panel credits. An earlier build may have saved
        // an instrumental's notice as its lyrics.
        guard !Task.isCancelled, let saved = store?.load(track.videoId), preferences.activeSources.contains(saved.source),
              !saved.lines.isInstrumentalNotice else { return nil }
        await onEvent?(.finished(saved.source, saved))
        return saved
    }

    /// Lyrics for `track`.
    ///
    /// `sources` is the user's pick; anything not in it, and any hidden source, is not
    /// contacted at all, and an empty set means no lyrics. `order` is tried first-to-last; a
    /// source missing from it falls in after everything named, in `LyricsSource`'s own order.
    ///
    /// `prioritizeSyllableSync` decides what happens once *something* has come back: off,
    /// the highest-priority source's own answer is taken as-is, word-synced or not. On, a
    /// merely line-synced answer is kept only as a fallback, and the search keeps going
    /// through the rest of `order` for a word-synced one.
    ///
    /// `onEvent` is awaited from each provider's own task — `.started` before it asks,
    /// `.finished` with its answer (nil for a genuine miss) before that answer is used, and
    /// `.cancelled` when it lost the race mid-flight. Every event is delivered before this
    /// returns, as Android's `coroutineScope` guaranteed.
    public func lyrics(
        for track: LyricsTrack,
        sources: Set<LyricsSource>,
        order: [LyricsSource] = LyricsSource.offered,
        prioritizeSyllableSync: Bool = false,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)? = nil
    ) async -> LyricsResult? {
        let sequence = (order + LyricsSource.offered.filter { !order.contains($0) }).filter { sources.contains($0) && !$0.hidden }
        if sequence.isEmpty { return nil }

        // Every source but SimpMusic is asked for a name, and YouTube's is not the name
        // anyone catalogued. Cleaned once, here, rather than by whichever source thought to.
        var request = LyricsProviderRequest(
            videoId: track.videoId,
            title: track.title.forLyricsSearch,
            artist: track.artist.artistForLyricsSearch,
            durationMs: track.durationMs,
            album: track.album
        )

        // Settled before anyone is asked for words. What the caller knows beats what we
        // worked out last time, and both beat asking again.
        let recording = LyricsISRCMemory.key(videoId: track.videoId, durationMs: track.durationMs)
        let known = track.isrc.flatMap { $0.kIsBlank ? nil : $0 } ?? recordings[recording]
        if let known {
            request.isrc = known
        } else if sequence.contains(.biniLyrics), let identifier {
            let identifyRequest = request
            let identified = try? await withLyricsDeadline(Self.identifyTimeout) {
                try await identifier.identify(identifyRequest)
            }
            if let identified = identified ?? nil, !identified.kIsBlank {
                recordings[recording] = identified
                request.isrc = identified
            }
        }

        let bag = LyricsTaskBag()
        let started = request
        let launch: @Sendable (LyricsSource) -> Task<LyricsResult?, Never> = { [self] source in
            Task { await self.attempt(source, request: started, onEvent: onEvent) }
        }
        // Genius is a plain text web scraper. To preserve bandwidth and avoid rate limits, it
        // starts lazily and is only contacted if every higher-priority source missed.
        for source in sequence where source != .genius {
            bag.insert(source, launch(source))
        }

        return await withTaskCancellationHandler {
            var lineSynced: LyricsResult?
            var machineTimed: LyricsResult?
            var winner: LyricsResult?
            for source in sequence {
                if Task.isCancelled { break }
                // Already holding a line-synced, plain or model-timed answer: Genius has nothing to add.
                if (lineSynced != nil || machineTimed != nil) && source == .genius { continue }
                let task = bag.task(for: source) ?? bag.insert(source, launch(source))
                guard let found = await task.value else { continue }
                if found.machineTimed {
                    if machineTimed == nil { machineTimed = found }
                    continue
                }
                if found.isWordSynced {
                    winner = found
                    break
                }
                if !prioritizeSyllableSync && found.isTimed {
                    winner = found
                    break
                }
                // A plain answer held as the fallback gives way to a timed one behind it.
                if lineSynced == nil || (found.isTimed && lineSynced?.isTimed == false) { lineSynced = found }
            }
            // Whoever lost the race is no longer worth waiting on — but is waited for, so
            // their cancellation is reported before this returns.
            await bag.cancelAndDrain()
            // Timing a person made, then a model's, then words with no timing at all.
            return winner ?? lineSynced.flatMap { $0.isTimed ? $0 : nil } ?? machineTimed ?? lineSynced
        } onCancel: {
            bag.cancelAll()
        }
    }

    /// One provider's attempt, reported as it goes.
    private func attempt(
        _ source: LyricsSource,
        request: LyricsProviderRequest,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)?
    ) async -> LyricsResult? {
        await onEvent?(.started(source))
        guard let provider = providers[source] else {
            await onEvent?(.finished(source, nil))
            return nil
        }
        do {
            let answer = try await provider.lyrics(for: request)
            // A cancelled request surfaces as a miss from the HTTP layer; tell the two apart.
            if Task.isCancelled {
                await onEvent?(.cancelled(source))
                return nil
            }
            if let isrc = answer?.isrc { recordings[LyricsISRCMemory.key(videoId: request.videoId, durationMs: request.durationMs)] = isrc }
            var found = answer.flatMap { $0.lines.isInstrumentalNotice ? nil : Self.result(source, $0.lines, machineTimed: $0.machineTimed) }
            found?.spicyCredit = answer?.spicyCredit
            lyricsLog.debug("\(source.rawValue, privacy: .public): \(found.map { "\($0.lines.count) lines, word-synced \($0.isWordSynced)" } ?? "miss", privacy: .public)")
            await onEvent?(.finished(source, found))
            return found
        } catch {
            if Task.isCancelled || error is CancellationError {
                await onEvent?(.cancelled(source))
            } else {
                lyricsLog.debug("\(source.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                await onEvent?(.finished(source, nil))
            }
            return nil
        }
    }

    /// Whichever source won, its lines get the same last pass: the answering vocal split
    /// off the lead so it can be drawn under it, and a last word stamped with no length given
    /// one. Done here rather than in each parser because most write the answering vocal as a
    /// bracket and only TTML knows it structurally (`withBackgroundVocals` leaves that one's
    /// own split alone), and any source's timings may be machine-made.
    static func result(_ source: LyricsSource, _ lines: [LyricLine], machineTimed: Bool = false) -> LyricsResult {
        LyricsResult(source: source, lines: lines.withBackgroundVocals().holdingClippedLastWords(), machineTimed: machineTimed)
    }

    /// The recording remembered for `track` at its length, if any lookup has worked it out.
    public func rememberedISRC(for track: LyricsTrack) -> String? {
        recordings[LyricsISRCMemory.key(videoId: track.videoId, durationMs: track.durationMs)]
    }
}

extension Array where Element == LyricLine {
    /// KuGou and QQ answer a song with no words with one line, "纯音乐，请欣赏" ("pure music,
    /// please enjoy") or a longer wording of it, and other sources relay those catalogues.
    /// An answer made of nothing but that notice is no lyrics, so the next source gets a turn.
    var isInstrumentalNotice: Bool {
        let sung = map(\.text.kTrimmed).filter { !$0.isEmpty }
        return !sung.isEmpty && sung.allSatisfy { instrumentalNotice.containsMatch(in: $0) }
    }
}

private let instrumentalNotice = LyricsRegex("纯音乐.*欣赏")

/// The recording behind a video id at a length, once something has worked it out.
///
/// Bounded, least-recently-used, and in memory only. This is a shortcut, not a store:
/// losing it costs one fuzzy match, and keeping it on disk would mean keeping a wrong answer
/// on disk too.
final class LyricsISRCMemory: Sendable {
    private struct State {
        var order: [String] = []
        var values: [String: String] = [:]
    }

    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = capacity }

    /// A video's copies can differ in length and in recording, so each length is its own entry.
    static func key(videoId: String, durationMs: Int) -> String { videoId.isEmpty ? "" : "\(videoId) \(durationMs)" }

    subscript(key: String) -> String? {
        get {
            state.withLock { state in
                guard let value = state.values[key] else { return nil }
                state.order.removeAll { $0 == key }
                state.order.append(key)
                return value
            }
        }
        set {
            guard let newValue, !newValue.kIsBlank, !key.isEmpty else { return }
            let capacity = capacity
            state.withLock { state in
                state.values[key] = newValue
                state.order.removeAll { $0 == key }
                state.order.append(key)
                while state.order.count > capacity {
                    state.values[state.order.removeFirst()] = nil
                }
            }
        }
    }
}

/// The race's provider tasks, cancellable from a cancellation handler.
private final class LyricsTaskBag: Sendable {
    private let tasks = OSAllocatedUnfairLock(initialState: [(LyricsSource, Task<LyricsResult?, Never>)]())

    @discardableResult
    func insert(_ source: LyricsSource, _ task: Task<LyricsResult?, Never>) -> Task<LyricsResult?, Never> {
        tasks.withLock { $0.append((source, task)) }
        return task
    }

    func task(for source: LyricsSource) -> Task<LyricsResult?, Never>? {
        tasks.withLock { list in list.first { $0.0 == source }?.1 }
    }

    func cancelAll() {
        tasks.withLock { list in list.forEach { $0.1.cancel() } }
    }

    func cancelAndDrain() async {
        let all = tasks.withLock { list in list.map(\.1) }
        all.forEach { $0.cancel() }
        for task in all { _ = await task.value }
    }
}
