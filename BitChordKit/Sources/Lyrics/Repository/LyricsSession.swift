import BitChordCore
import Foundation
import Observation

/// The lyrics for whatever is playing, and the per-track provider picker behind them
/// (Android: the lyrics half of `MainViewModel`).
///
/// Call `load(_:preferences:)` whenever the playing track (or its duration, or the lyrics
/// settings) changes; it is a cheap no-op when those lyrics are already loaded. The panel
/// reads `lines`, `source` and `isChecked`; the provider sheet reads `providerStates` and
/// `chosenSource`, and calls `selectProvider(_:)` and `forgetChoice()`.
@MainActor
@Observable
public final class LyricsSession {
    /// Synced lyrics for the current track; nil while unknown or absent.
    public private(set) var lines: [LyricLine]?
    /// Which source `lines` came from, for the panel's credit. Nil for lyrics read out of
    /// the file itself — what the file records is the lyrics, not which service they came
    /// from months ago.
    public private(set) var source: LyricsSource?
    public var spicyCredit: SpicyLyricsCredit? {
        source == .spicyLyrics ? results[.spicyLyrics]?.spicyCredit : nil
    }
    public var allowsExport: Bool { source != .spicyLyrics }

    /// Whether the lookup for the current track has finished. `lines` alone can't tell
    /// "still looking" from "looked, found nothing" — both are nil — and the player needs
    /// that distinction to say "Lyrics not available" only once it actually means it.
    public private(set) var isChecked = false
    /// Each provider's state for the current track, for the picker.
    public private(set) var providerStates: [LyricsSource: LyricsProviderState] = LyricsSession.untouched
    /// The provider the listener picked for this track, if any.
    public private(set) var selectedSource: LyricsSource?
    /// The provider remembered for this song: picked in the sheet, once its lyrics showed. Kept
    /// on the device with those lyrics, it is shown first the next time the song plays.
    public private(set) var chosenSource: LyricsSource?
    /// What the listener settled for this song, as kept on the device.
    private var songChoice = LyricsSongChoice()

    private let repository: LyricsRepository
    private let embedded: @Sendable (URL) async -> [LyricLine]?

    private struct LoadKey: Equatable {
        let videoId: String
        let sources: Set<LyricsSource>
        let order: [LyricsSource]
        let prioritizeSyllableSync: Bool
        /// No length yet, so nothing can be matched, and a remembered pick can't be asked again,
        /// until the length lands.
        var awaitingLength: Bool
    }

    /// What the loaded lyrics are for: the track *and* the settings that chose them, so
    /// switching a source on or off, reordering them or changing the syllable preference re-runs
    /// the lookup rather than leaving the last answer on a player that would now find a different
    /// one.
    private var loadedFor: LoadKey?
    private var generation = 0
    private var betterLyricsExpiry: Date?
    private var spicyGeneration = 0
    private var currentTrack: LyricsTrack?
    /// The track the lines are for.
    public var videoId: String? { currentTrack?.videoId }
    private var currentPreferences = LyricsPreferences()
    private var lookup: Task<Void, Never>?
    private var manualLookups: [LyricsSource: Task<Void, Never>] = [:]
    /// Completed hits are retained for the playing track so choosing one is instant.
    private var results: [LyricsSource: LyricsResult] = [:]

    /// Two lengths this close are the same copy to the lyrics: catalogues state whole seconds.
    static let sameLengthMs = 500

    private static let untouched = Dictionary(uniqueKeysWithValues: LyricsSource.allCases.map { ($0, LyricsProviderState.notFetched) })

    public init(
        repository: LyricsRepository = .shared,
        embedded: @escaping @Sendable (URL) async -> [LyricLine]? = { await EmbeddedLyrics.lyrics(forFileAt: $0) }
    ) {
        self.repository = repository
        self.embedded = embedded
    }

    /// Loads lyrics for `track`.
    ///
    /// A file on the device is read first: a downloaded track had its lyrics fetched once
    /// already and written into its own file, so asking the same servers again is a round
    /// trip to arrive at a string that is on disk — and one that fails outright offline.
    ///
    /// Without a local file the lookup waits for the duration (the databases match on it), but
    /// a provider the listener picked for the song shows at once. Whether the duration is known
    /// is part of what a load is for, so the re-trigger that carries it is never dropped as a
    /// duplicate. Pass the length of the copy playing: the lines are matched again when it moves
    /// more than ``sameLengthMs`` from the one they were matched against.
    public func load(_ track: LyricsTrack, preferences: LyricsPreferences) {
        let sources = preferences.activeSources
        // Nothing is matched when no source is on, so a missing duration is no reason to wait.
        let key = LoadKey(videoId: track.videoId, sources: sources, order: preferences.sourceOrder.filter(sources.contains),
                          prioritizeSyllableSync: preferences.prioritizeSyllableSync,
                          awaitingLength: track.durationMs <= 0 && !sources.isEmpty)
        // Another copy of the track, a quality upgrade swapped in mid-song included, can be another
        // recording: past `sameLengthMs` from the length the lines were matched against, they are
        // matched again for the new length.
        let relength = loadedFor == key && !sources.isEmpty
            && abs(track.durationMs - (currentTrack?.durationMs ?? 0)) > Self.sameLengthMs
        if loadedFor == key && !relength {
            refreshConnection()
            return
        }
        betterLyricsExpiry = BetterLyricsConnection.shared.expiresAt
        // The length landing or moving under a remembered pick changes nothing on screen: the pick
        // stays, and its provider is asked again for that length.
        if var waited = loadedFor, waited.awaitingLength || relength, let chosen = chosenSource, let picked = results[chosen] {
            waited.awaitingLength = false
            if waited == key {
                loadedFor = key
                currentTrack = track
                let generation = generation
                lookup?.cancel()
                lookup = Task { [weak self] in await self?.refresh(picked, for: track, generation: generation) }
                return
            }
        }
        // A local file's words went up while its duration was still unknown, or lines are showing
        // for a copy of another length; the call that brings the new length carries on that
        // lookup, so they stay up until something replaces them rather than blinking out meanwhile.
        let carriesOn = relength
            || (loadedFor == nil && currentTrack?.videoId == track.videoId && source == nil && !sources.isEmpty)
        loadedFor = key
        generation += 1
        let generation = generation
        currentTrack = track
        currentPreferences = preferences
        selectedSource = nil
        chosenSource = nil
        manualLookups.values.forEach { $0.cancel() }
        manualLookups.removeAll()
        let carriedCredit = carriesOn && source == .spicyLyrics ? results[.spicyLyrics] : nil
        results.removeAll()
        results[.spicyLyrics] = carriedCredit
        providerStates = Self.untouched
        // Carried on, it is the same song, and its own offset keeps timing the lines left up.
        if !carriesOn {
            songChoice = LyricsSongChoice()
            lines = nil
            source = nil
        }
        lookup?.cancel()
        if sources.isEmpty {
            // Switched off, or every source unticked. Nothing to look up and nothing to say
            // about it — the player drops the lyric strip rather than reporting no lyrics.
            isChecked = true
            return
        }
        if !carriesOn { isChecked = false }
        let spicyGeneration = spicyGeneration
        let onEvent = eventHandler(generation: generation)
        lookup = Task { [weak self, repository, embedded] in
            // The listener's own pick for this song first: chosen on purpose, and on the device,
            // so it needs no connection. Only from a source still switched on.
            if let store = repository.store {
                let choice = await store.choice(for: track.videoId)
                guard let self, self.generation == generation else { return }
                // A provider tapped in the sheet while the file was read is the listener's newer
                // word and stands. The file's pick is still kept, so a later save doesn't drop it.
                self.songChoice.picked = self.songChoice.picked ?? choice.picked
                self.songChoice.offsets.merge(choice.offsets) { mine, _ in mine }
                if self.selectedSource == nil, let picked = choice.picked, sources.contains(picked.source) {
                    self.results[picked.source] = picked
                    self.providerStates[picked.source] = .found
                    self.selectedSource = picked.source
                    self.chosenSource = picked.source
                    self.show(picked)
                    await self.refresh(picked, for: track, generation: generation)
                    return
                }
            }
            // Then the file, and without the duration gate: nothing is being matched here, since
            // these lyrics were written into this exact file, for this exact recording.
            // Untimed words from the file are shown at once but only stand in until a source
            // answers with timing: most taggers store lyrics untimed (an MP3's USLT nearly
            // always is), and ending the lookup on them would cost such a file the synced
            // lyrics it got before its own words were read.
            var embeddedPlain: [LyricLine]?
            if let file = track.localFileURL, let found = await embedded(file) {
                guard let self, self.generation == generation else { return }
                self.lines = found
                self.source = nil
                self.isChecked = true
                if found.contains(where: { $0.timeMs > 0 }) { return }
                embeddedPlain = found
            }
            if track.durationMs <= 0 {
                // Duration arrives a beat after the track does; wait for it.
                if let self, self.generation == generation { self.loadedFor = nil }
                return
            }
            let found = await repository.lyrics(for: track, preferences: preferences, onEvent: onEvent)
            guard let self, self.generation == generation, !Task.isCancelled else { return }
            // The file's own words beat a stranger's untimed copy; only timing, or a provider
            // the listener picked by hand, displaces them.
            if found?.source == .spicyLyrics, self.spicyGeneration != spicyGeneration {
                self.isChecked = true
                return
            }
            let selected = self.selectedSource.flatMap { self.results[$0] }
                ?? found.flatMap { embeddedPlain == nil || $0.isTimed ? $0 : nil }
            self.lines = selected?.lines ?? embeddedPlain
            self.source = selected?.source
            self.isChecked = true
        }
    }

    /// Verification can expire while the player is between copies with no new length to match.
    public func refreshConnection() {
        refreshConnection(to: BetterLyricsConnection.shared.expiresAt)
    }

    func refreshConnection(to expiry: Date?) {
        guard let track = currentTrack, betterLyricsExpiry != expiry else { return }
        betterLyricsExpiry = expiry
        spicyGeneration += 1
        manualLookups.removeValue(forKey: .spicyLyrics)?.cancel()
        results[.spicyLyrics] = nil
        providerStates[.spicyLyrics] = .notFetched
        if selectedSource == .spicyLyrics { selectedSource = chosenSource }

        // A verified result that disappeared needs a replacement. Leave other lyrics
        // and completed picker rows alone, including when verification was manual.
        guard source == .spicyLyrics || (lines == nil && selectedSource == nil
            && currentPreferences.activeSources.contains(.spicyLyrics)) else { return }
        let hits = results
        let states = providerStates.filter { $0.value != .fetching }
        loadedFor = nil
        load(track, preferences: currentPreferences)
        results.merge(hits) { current, _ in current }
        providerStates.merge(states) { _, previous in previous }
    }

    /// Forgets the current track (e.g. playback stopped).
    public func reset() {
        generation += 1
        lookup?.cancel()
        manualLookups.values.forEach { $0.cancel() }
        manualLookups.removeAll()
        results.removeAll()
        loadedFor = nil
        currentTrack = nil
        selectedSource = nil
        chosenSource = nil
        songChoice = LyricsSongChoice()
        providerStates = Self.untouched
        lines = nil
        source = nil
        isChecked = false
    }

    /// Picks a provider from the player's sheet. Completed hits are applied from memory;
    /// misses and untouched providers go online. Once its lyrics show, the pick
    /// is remembered for the song.
    public func selectProvider(_ source: LyricsSource) {
        guard let track = currentTrack else { return }
        if source == .spicyLyrics { refreshConnection() }
        switch providerStates[source] ?? .notFetched {
        case .found:
            selectedSource = source
            if let result = results[source] { choose(result) }
        case .fetching:
            // Applied as soon as the already-running automatic attempt completes.
            selectedSource = source
        case .notFetched, .notFound:
            selectedSource = source
            // Verification restarts the automatic lookup, which may still be identifying the recording.
            if source == .spicyLyrics, !isChecked, track.localFileURL == nil, track.durationMs > 0,
               currentPreferences.activeSources.contains(source), providerStates[source] == .notFetched {
                return
            }
            fetch(source, for: track, generation: generation)
        }
    }

    private func fetch(_ source: LyricsSource, for track: LyricsTrack, generation: Int) {
        if let running = manualLookups[source], !running.isCancelled { return }
        let onEvent = eventHandler(generation: generation)
        manualLookups[source] = Task { [weak self, repository] in
            _ = await repository.lyrics(from: source, for: track, onEvent: onEvent)
            if let self, self.generation == generation, !Task.isCancelled { self.manualLookups[source] = nil }
        }
    }

    /// Provider events for one generation, applied on the main actor in the order each
    /// provider's own task reports them.
    private func eventHandler(generation: Int) -> @Sendable (LyricsProviderEvent) async -> Void {
        let spicyGeneration = spicyGeneration
        return { [weak self] event in
            await self?.handle(event, generation: generation, spicyGeneration: spicyGeneration)
        }
    }

    private func handle(_ event: LyricsProviderEvent, generation: Int, spicyGeneration: Int) {
        if event.source == .spicyLyrics, spicyGeneration != self.spicyGeneration { return }
        guard generation == self.generation else { return }
        switch event {
        case .started(let source):
            providerStates[source] = .fetching
        case .finished(let source, let result):
            guard let result else {
                providerStates[source] = .notFound
                return
            }
            results[source] = result
            providerStates[source] = .found
            if selectedSource == source { choose(result) }
        case .cancelled(let source):
            if providerStates[source] == .fetching { providerStates[source] = .notFetched }
            // A tap may have selected a provider while the priority race was still using it.
            // If the race then cancels the loser, honour the tap with a dedicated request
            // instead of leaving the row stuck at "Fetching".
            if selectedSource == source, let track = currentTrack {
                manualLookups[source] = nil
                fetch(source, for: track, generation: generation)
            }
        }
    }

    private var hasSessionOverride: Bool { selectedSource == .spicyLyrics && source == .spicyLyrics }

    public var canReturnToAutomatic: Bool { hasSessionOverride || chosenSource != nil }

    /// Undo a session override first. A saved choice can be cleared when it is active.
    public func forgetChoice() {
        guard let track = currentTrack, canReturnToAutomatic else { return }
        if !hasSessionOverride {
            songChoice.picked = nil
            repository.store?.saveChoice(songChoice, for: track.videoId)
        }
        loadedFor = nil
        load(track, preferences: currentPreferences)
    }

    /// Asks a remembered pick's provider again, alone, the way the sheet asks it: lines it has
    /// revised since replace the remembered ones, and a miss or no connection leaves those showing.
    /// The databases match on the length, so without one the pick stands as it was kept.
    private func refresh(_ picked: LyricsResult, for track: LyricsTrack, generation: Int) async {
        guard track.durationMs > 0 else { return }
        let fresh = await repository.lyrics(from: picked.source, for: track)
        guard generation == self.generation, !Task.isCancelled, selectedSource == picked.source,
              let fresh, fresh.lines != picked.lines else { return }
        results[picked.source] = fresh
        choose(fresh)
    }

    /// Shows a pick and remembers it for the song.
    private func choose(_ result: LyricsResult) {
        show(result)
        guard let track = currentTrack else { return }
        // Verified lyrics are for this session only. Leave any saved choice intact.
        guard allowsExport else { return }
        chosenSource = result.source
        songChoice.picked = result
        repository.store?.saveChoice(songChoice, for: track.videoId)
    }

    // MARK: Timing

    /// This song's own lyrics offset, when it was set on the lyrics showing now; nil leaves them
    /// to the offset every song shares.
    public var songOffsetMs: Int? {
        guard lines != nil else { return nil }
        return songChoice.offsets[source]
    }

    /// Whether there are lyrics showing to give an offset of their own.
    public var canHoldSongOffset: Bool { currentTrack != nil && lines != nil }

    /// The offset the lyrics showing now are timed with: the song's own, else `global`, the one
    /// every song shares. Everything that times this song's lyrics reads it here.
    public func offsetMs(global: Int) -> Int { songOffsetMs ?? global }

    /// Gives the lyrics showing now an offset of their own, clamped to `LyricsOffset.range`; nil
    /// hands the song back to the offset every song shares.
    public func setSongOffset(_ ms: Int?) {
        guard let track = currentTrack, lines != nil else { return }
        songChoice.offsets[source] = ms.map { LyricsOffset.clamp($0) }
        repository.store?.saveChoice(songChoice, for: track.videoId)
    }

    private func show(_ result: LyricsResult) {
        lines = result.lines
        source = result.source
        isChecked = true
    }
}

private extension LyricsRepository {
    /// One provider alone, as the provider sheet asks it.
    func lyrics(
        from source: LyricsSource,
        for track: LyricsTrack,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)? = nil
    ) async -> LyricsResult? {
        await lyrics(for: track, sources: [source], order: [source], prioritizeSyllableSync: false, onEvent: onEvent)
    }
}
