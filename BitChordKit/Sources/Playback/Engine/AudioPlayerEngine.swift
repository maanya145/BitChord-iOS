import AVFoundation
import BitChordCore
import Observation

/// The playback engine: AVFoundation in place of the Android service's ExoPlayer pair.
///
/// Plays one ``PlayableItem`` at a time on one of two `AVQueuePlayer` decks, preloading the item
/// after it for a gapless advance, or loading it on the other deck for a crossfade or an Automix
/// transition (``TransitionSpec``). Every item carries an `MTAudioProcessingTap` that runs the
/// app's DSP chain (``PlaybackAudioProcessor``) and a silence detector. The engine publishes Now
/// Playing info, takes remote commands, manages the iOS audio session (interruptions, "headphones
/// unplugged" pauses), executes the sleep timer, skips silence, retries failed streams through
/// ``sourceRecovery``, and samples stream stats.
///
/// It does not own the queue: the app answers ``AudioPlayerEngineDelegate/audioPlayerEngine(_:itemAfter:)``
/// and moves its queue when told the item changed. All state is `@Observable`; ``position`` is kept
/// apart from everything else so only a scrubber that reads it redraws four times a second.
@MainActor
@Observable
public final class AudioPlayerEngine {
    /// Past this point, "previous" restarts the track instead of going back one (Android's
    /// `BACK_RESTARTS_AFTER_MS`).
    public static let backRestartsAfter: TimeInterval = 10
    public static let speedRange: ClosedRange<Float> = 0.5...2
    public static let crossfadeRange: ClosedRange<TimeInterval> = 0...12

    public struct Configuration {
        /// Makes each deck's audio processor (the AudioDSP chain). Nil plays unprocessed.
        public var audioProcessorFactory: PlaybackAudioProcessorFactory?
        /// Publish Now Playing, take remote commands and (iOS) manage the audio session. Off for
        /// previews and tests; the two overrides below still apply when it is off.
        public var integratesWithSystem: Bool
        public var nowPlayingPublisher: NowPlayingPublishing?
        public var remoteCommandCenter: RemoteCommandRegistering?
        /// Fetches lock-screen artwork.
        public var artworkSession: URLSession
        public var skipSilencePolicy: SkipSilencePolicy
        /// Decode each track ahead with `AVAssetReader` to find silent spans before the playhead
        /// reaches them. Off leaves skip silence to the tap's live detector alone.
        public var scansAheadForSilence: Bool
        /// How often ``position`` updates while playing.
        public var positionUpdateInterval: TimeInterval
        /// How often checkpoints, stats and Now Playing's elapsed time refresh while playing
        /// (Android's `PROGRESS_SAMPLE_MS`).
        public var sampleInterval: TimeInterval
        var clock: PlaybackClock = ContinuousPlaybackClock()

        public init(
            audioProcessorFactory: PlaybackAudioProcessorFactory? = nil,
            integratesWithSystem: Bool = true,
            nowPlayingPublisher: NowPlayingPublishing? = nil,
            remoteCommandCenter: RemoteCommandRegistering? = nil,
            artworkSession: URLSession = BitChordHTTP.session,
            skipSilencePolicy: SkipSilencePolicy = .standard,
            scansAheadForSilence: Bool = true,
            positionUpdateInterval: TimeInterval = 0.25,
            sampleInterval: TimeInterval = 5
        ) {
            self.audioProcessorFactory = audioProcessorFactory
            self.integratesWithSystem = integratesWithSystem
            self.nowPlayingPublisher = nowPlayingPublisher
            self.remoteCommandCenter = remoteCommandCenter
            self.artworkSession = artworkSession
            self.skipSilencePolicy = skipSilencePolicy
            self.scansAheadForSilence = scansAheadForSilence
            self.positionUpdateInterval = positionUpdateInterval
            self.sampleInterval = sampleInterval
        }
    }

    // MARK: - Observable state

    /// The item the session is on. Changes the moment a crossfaded track becomes audible.
    public internal(set) var currentItem: PlayableItem?
    /// What plays next, as the delegate last answered.
    public internal(set) var upcomingItem: PlayableItem?
    /// The listener's intent — what the play/pause button shows. True while buffering towards play.
    public internal(set) var playWhenReady = false
    /// Audio is actually advancing.
    public internal(set) var isPlaying = false
    /// Waiting on a stream: opening the item (including the source's own resolution) or a stall.
    public internal(set) var isBuffering = false
    /// The last item finished with nothing after it; ``play()`` starts it over.
    public internal(set) var hasEnded = false
    /// Seconds into ``currentItem``.
    public internal(set) var position: TimeInterval = 0
    /// Seconds into ``currentItem`` now, not as of the last position update: reads
    /// `AVPlayer.currentTime()` on each call, returns the pending seek target until the seek lands,
    /// and 0 before anything opens. Not observed. Only for per-frame sampling, never from a view body.
    public var livePosition: TimeInterval { active.position }
    /// The rate the audio is playing at now: the speed setting with any beat-matching stretch or
    /// silence skipping on top. 0 while paused; keeps its value while the player waits on a stall,
    /// so whether the audio is moving comes from ``livePosition`` advancing, not from this. Not
    /// observed, like ``livePosition``.
    public var liveRate: Float { active.player.rate }
    /// Length of ``currentItem``: the decoder's once known, else the catalogue's; 0 when unknown.
    public internal(set) var duration: TimeInterval = 0
    /// Length of ``currentItem`` reported by the decoder (or known segmented playlist length), nil
    /// while the item has only the catalogue estimate.
    public var decodedDuration: TimeInterval? { active.current?.decodedDuration }

    /// Source timeline boundary for processors that need to drain before a trimmed outro.
    public var currentSourceEnd: TimeInterval? { active.current?.effectiveEnd }

    /// Identity of the actual open asset, including cache rendition and recovery replacements.
    public var currentAssetURL: URL? {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return nil }
        return entry.asset.url
    }
    public internal(set) var lastError: PlaybackError?
    public internal(set) var stats: PlaybackStats?
    /// How ``currentItem``'s audio reaches the output: through the DSP tap, bit-transparent
    /// (lossless with nothing to process), or passed through for spatial rendering (Atmos). Nil
    /// until the item has opened. What the audio pipeline dialog reports.
    public internal(set) var signalPath: PlaybackSignalPath?
    public internal(set) var sleepTimer: SleepTimerState?
    /// A crossfade or Automix transition (or the sleep timer's fade-out) is in flight.
    public internal(set) var isTransitioning = false
    /// The transition in flight does something a plain crossfade couldn't (see
    /// ``TransitionSpec/isRealMix``); what the Android scrubber lit up for.
    public internal(set) var isSmartMixInProgress = false
    /// Where the planned Automix transition sits on the current track, when the planner lets it show.
    public internal(set) var transitionWindow: TransitionWindow?

    var storedRate: Float = 1
    var storedCrossfade: TimeInterval = 0
    var storedSkipSilence = false
    var storedSubtitle: String?
    var storedTransitionsSuspended = false
    /// The resolved animated covers for the current item; the app sets them, item changes clear them.
    var storedAnimatedArtworks: [NowPlayingAnimatedArtwork] = []

    // MARK: - Settings

    /// Playback speed, 0.5×–2×, pitch preserved. Not applied to a deck mid-transition — an Automix
    /// beatmatch stacks its stretch on top of it, and writing the raw value over that would drop the
    /// incoming track back to its own tempo halfway through a blend — but applied as it finishes.
    public var rate: Float {
        get { storedRate }
        set { applyRate(newValue) }
    }

    /// Crossfade length in seconds, 0 (off) to 12.
    public var crossfadeDuration: TimeInterval {
        get { storedCrossfade }
        set {
            storedCrossfade = min(max(newValue, Self.crossfadeRange.lowerBound), Self.crossfadeRange.upperBound)
            crossfade.onSettingsChanged()
            syncBackgroundLoops()
        }
    }

    /// Let ``transitionPlanner`` time each transition. Independent of ``crossfadeDuration``, which it
    /// only uses as the fallback length.
    public var automixEnabled = false {
        didSet {
            crossfade.onSettingsChanged()
            guard automixEnabled != oldValue else { return }
            if !automixEnabled {
                transitionWindow = nil
            }
            updateAdvancePolicy()
            syncBackgroundLoops()
        }
    }

    /// Skip silent intros, outros and gaps of a second or more.
    public var skipSilence: Bool {
        get { storedSkipSilence }
        set {
            guard newValue != storedSkipSilence else { return }
            storedSkipSilence = newValue
            skipSilenceChanged()
        }
    }

    /// A ``replaceCurrent(with:dropIfStillOpening:)`` is still working on its copy. Once it isn't,
    /// the copy either became the current item or was dropped.
    public var isSwapping: Bool { swapTask != nil }
    @ObservationIgnored private(set) var bypassProcessing = false

    /// Reserve a pass-through tap for an opted-in stereo effect that can start mid-track.
    /// The signal path still reports a tap, and bypass and spatial passthrough take priority.
    @ObservationIgnored public var standbyStereoTap = false {
        didSet {
            if oldValue != standbyStereoTap { audioProcessingDidChange() }
        }
    }

    /// No transitions while true: a Listen Together party (every member would start the next song
    /// at a different moment), or a version swap that owns the standby deck. Also true, whatever it
    /// was set to, while ``replaceCurrent(with:dropIfStillOpening:)`` holds the standby deck.
    public var transitionsSuspended: Bool {
        get { storedTransitionsSuspended || swapTask != nil }
        set {
            storedTransitionsSuspended = newValue
            updateAdvancePolicy()
        }
    }

    /// Replaces the artist line on the lock screen, e.g. with the current synced lyric ("♪ …"), as
    /// the Android notification did. Nil shows the artist.
    public var nowPlayingSubtitle: String? {
        get { storedSubtitle }
        set {
            guard newValue != storedSubtitle else { return }
            storedSubtitle = newValue
            publishNowPlaying()
        }
    }

    /// The item's animated covers for the lock screen (``NowPlayingAnimatedArtwork``): the app
    /// resolves its clips (Canvas on Wi-Fi terms; a square and a 3:4 tall one when the provider
    /// has both) and hands them in; the builder places each under the system's animated-artwork
    /// key its shape selects on iOS 26+, and changes of item clear them. Nothing
    /// here on Android — the engine over there publishes no animated artwork, so this is a
    /// deliberate iOS improvement.
    public var nowPlayingAnimatedArtworks: [NowPlayingAnimatedArtwork] {
        get { storedAnimatedArtworks }
        set {
            guard newValue != storedAnimatedArtworks else { return }
            storedAnimatedArtworks = newValue
            publishNowPlaying()
        }
    }

    @ObservationIgnored public weak var delegate: AudioPlayerEngineDelegate?
    @ObservationIgnored public weak var transitionPlanner: TransitionPlanning?
    /// Called when an item fails, to get a fresh source for it (see ``RecoveryReason``).
    @ObservationIgnored public var sourceRecovery: PlaybackSourceRecovery?
    /// Told of every audio-session event after the engine has acted on it, so a host that follows
    /// something else (Listen Together) can tell a pause the user asked for from one the system did.
    @ObservationIgnored public var onAudioSessionEvent: ((AudioSessionEvent) -> Void)?
    /// Ask the host for the current preference and party state at connection time.
    @ObservationIgnored public var shouldResumeOnBluetooth: (@MainActor () -> Bool)?

    // MARK: - Internals

    @ObservationIgnored let configuration: Configuration
    @ObservationIgnored let clock: PlaybackClock
    /// Session-only mute, independent of system volume and the crossfade/sleep gains.
    public var isMuted = false {
        didSet {
            deckA.player.isMuted = isMuted
            deckB.player.isMuted = isMuted
        }
    }

    @ObservationIgnored var deckA: PlaybackDeck
    @ObservationIgnored var deckB: PlaybackDeck
    @ObservationIgnored var active: PlaybackDeck
    @ObservationIgnored var standby: PlaybackDeck
    @ObservationIgnored var crossfade: CrossfadeController!
    @ObservationIgnored var recovery = RecoveryLedger()
    @ObservationIgnored let processors: [PlaybackDeckID: PlaybackAudioProcessor]
    @ObservationIgnored var nowPlaying: NowPlayingPublishing?
    @ObservationIgnored var remoteCommands: RemoteCommandRegistering?
    @ObservationIgnored private var remoteCommandsActive = false
    @ObservationIgnored let artwork: NowPlayingArtworkLoader
    @ObservationIgnored var feedbackStatus: LikeStatus = .indifferent
    #if os(iOS)
    @ObservationIgnored var audioSession: AudioSessionControlling?
    #endif
    @ObservationIgnored var resumeAfterInterruption = false
    /// Only queue restoration and losing an active output allow a Bluetooth resume.
    @ObservationIgnored var canResumeOnBluetooth = false

    @ObservationIgnored public internal(set) var isLoadingItem = false
    /// The item opened last and when it was asked for, until its first audio is logged: the one
    /// figure a slow start or a swap's silence is measured by.
    @ObservationIgnored var awaitingFirstAudio: (itemID: String, since: ContinuousClock.Instant)?
    /// The player said it was playing at `from` and its clock hasn't been seen to move since.
    @ObservationIgnored var clockWatch: (entry: DeckEntry, from: TimeInterval, since: ContinuousClock.Instant, after: String)?
    @ObservationIgnored var loadGeneration = 0
    @ObservationIgnored var loadTask: Task<Void, Never>?
    /// A failure on an incoming gaplessly-advanced item captured while `itemEnded(_:)`'s async
    /// cache check is still deciding whether the previous item ended genuinely.
    @ObservationIgnored var pendingAdvancedFailure: (itemID: String, generation: Int, error: Error)?
    /// The ``loadTask`` waiting to reopen after a media-services reset an item reported, which the
    /// other items reporting the same reset don't start again.
    @ObservationIgnored var resetWait: Task<Void, Never>?
    /// A ``replaceCurrent(with:)`` in flight, and which one (a newer swap supersedes it).
    @ObservationIgnored var swapTask: Task<Void, Never>?
    @ObservationIgnored var swapGeneration = 0
    /// How the last swap's crossover began: how far the better copy was from the playing one, in
    /// the track's seconds (positive is ahead, a span skipped; negative behind, a span heard twice),
    /// and whether it was started in step by the host clock. Nil until the latest swap has crossed over
    /// (not when it was cut over instead).
    /// For the log and the tests.
    @ObservationIgnored var lastSwap: (skew: TimeInterval, inStep: Bool)?
    @ObservationIgnored var preloadTask: Task<Void, Never>?
    /// The item ``preloadTask`` is opening, so a refresh that asks for the same one leaves it be.
    @ObservationIgnored var preloadingItemID: String?
    @ObservationIgnored var preloadGeneration = 0
    @ObservationIgnored var armTask: Task<Void, Never>?
    @ObservationIgnored var statsTask: Task<Void, Never>?
    @ObservationIgnored var sleepTask: Task<Void, Never>?
    @ObservationIgnored var tickerTask: Task<Void, Never>?
    @ObservationIgnored var samplerTask: Task<Void, Never>?
    @ObservationIgnored var openedAudio: [String: OpenedAudio] = [:]
    /// Opens still running, by item id, so a second caller waits on the first instead of resolving again.
    @ObservationIgnored var openingAudio: [String: AudioOpenFlight] = [:]
    @ObservationIgnored var restreamedMissingFiles: Set<String> = []
    /// Where the current item was last reopened for bytes it ran out of, and how many of them were
    /// on disk then (see ``itemEnded(_:genuine:)``).
    @ObservationIgnored var shortEnd: (itemID: String, at: TimeInterval, bytes: Int64)?
    @ObservationIgnored var silenceMaps: [String: SilenceMap] = [:]
    @ObservationIgnored var silenceScans: [String: Task<Void, Never>] = [:]
    /// Where a failed item is opened again: where it failed, or where the listener has sought since.
    @ObservationIgnored var retryPosition: TimeInterval = 0
    /// The deck and entry the live skip-silence fallback is fast-forwarding, if it is.
    @ObservationIgnored var liveSkip: (deck: PlaybackDeck, entry: DeckEntry)?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.clock = configuration.clock
        var processors: [PlaybackDeckID: PlaybackAudioProcessor] = [:]
        for id in PlaybackDeckID.allCases {
            if let processor = configuration.audioProcessorFactory?(id) { processors[id] = processor }
        }
        self.processors = processors
        deckA = PlaybackDeck(id: .a, processor: processors[.a])
        deckB = PlaybackDeck(id: .b, processor: processors[.b])
        active = deckA
        standby = deckB
        artwork = NowPlayingArtworkLoader(session: configuration.artworkSession)
        nowPlaying = configuration.nowPlayingPublisher
            ?? (configuration.integratesWithSystem ? SystemNowPlayingCenter() : nil)
        remoteCommands = configuration.remoteCommandCenter
            ?? (configuration.integratesWithSystem ? SystemRemoteCommandCenter() : nil)
        crossfade = CrossfadeController(host: self)
        crossfade.startLatency = CrossfadeController.initialStartLatency
        wire(deckA)
        wire(deckB)
        ensureRemoteCommandsActive()
        #if os(iOS)
        if configuration.integratesWithSystem {
            audioSession = AudioSessionController { [weak self] event in self?.handleAudioSessionEvent(event) }
        }
        #endif
        syncBackgroundLoops()
    }

    /// Stops playback and releases the players, the system registrations and every background task.
    /// The engine is unusable afterwards.
    public func shutdown() {
        checkpoint()
        crossfade.release()
        cancelSwap()
        [loadTask, preloadTask, armTask, statsTask, sleepTask, tickerTask, samplerTask].forEach { $0?.cancel() }
        tickerTask = nil
        samplerTask = nil
        pendingAdvancedFailure = nil
        silenceScans.values.forEach { $0.cancel() }
        silenceScans.removeAll()
        deckA.invalidate()
        deckB.invalidate()
        remoteCommands?.deactivate()
        remoteCommandsActive = false
        nowPlaying?.publish(nil)
        nowPlaying?.publishPlaybackState(isPlaying: false, hasItem: false)
        artwork.cancel()
    }

    func wire(_ deck: PlaybackDeck) {
        deck.player.isMuted = isMuted
        deck.onEvent = { [weak self] deck, event in self?.handle(event, from: deck) }
        deck.observePeriodically(every: configuration.positionUpdateInterval) { [weak self] deck in
            self?.positionTick(deck)
        }
    }

    private var shouldRunTicker: Bool {
        playWhenReady || isPlaying || crossfade.isTransitioning
            || automixEnabled && currentItem != nil && crossfade.marksWhilePaused
    }

    /// The Automix blend being heard, or nil outside one. Not observable: read it per frame, while
    /// ``isSmartMixInProgress``.
    public var blend: BlendReadout? { crossfade.blend }

    /// Whether the next item is loaded and waiting behind the one playing.
    public var isUpcomingLoaded: Bool {
        guard let upcomingItem else { return false }
        return active.queued?.item.id == upcomingItem.id
    }

    /// Starts or cancels background polling tasks to match active playback / transition work so
    /// paused and idle states do not wake every 0.25 s or 5 s.
    func syncBackgroundLoops() {
        if shouldRunTicker {
            if tickerTask == nil { startTicker() }
        } else {
            tickerTask?.cancel()
            tickerTask = nil
        }
        if isPlaying {
            if samplerTask == nil { startSampler() }
        } else {
            samplerTask?.cancel()
            samplerTask = nil
        }
    }

    /// The crossfade controller's clock: its phase decides how soon it wants to be asked again.
    private func startTicker() {
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                let step: TimeInterval
                do {
                    guard let engine = self else { return }
                    guard engine.shouldRunTicker else {
                        engine.tickerTask = nil
                        return
                    }
                    step = engine.crossfade.tick()
                }
                try? await Task.sleep(for: .seconds(step))
            }
        }
    }

    /// The five-second sampler: checkpoints, stats, and a Now Playing refresh so the lock screen's
    /// extrapolated clock can't drift.
    private func startSampler() {
        let interval = configuration.sampleInterval
        samplerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let engine = self else { return }
                guard engine.isPlaying else { continue }
                engine.checkpoint()
                engine.sampleStats()
                engine.publishNowPlaying()
            }
        }
    }

    // MARK: - Transport

    private func ensureRemoteCommandsActive() {
        guard !remoteCommandsActive, let remoteCommands else { return }
        remoteCommandsActive = true
        remoteCommands.activate { [weak self] command in
            self?.dispatchRemoteCommand(command) ?? .noActionableNowPlayingItem
        }
    }

    /// Restore the saved position without starting playback, even with headphones already connected.
    public func restore(_ item: PlayableItem, startingAt start: TimeInterval) {
        load(item, startingAt: start, playWhenReady: false)
        canResumeOnBluetooth = true
    }

    /// Makes `item` current at `start` seconds. A nil play intent keeps the current transport
    /// state. If the item is already preloaded, it starts from that copy.
    public func load(_ item: PlayableItem, startingAt start: TimeInterval = 0, playWhenReady play: Bool? = nil) {
        if play == true || playWhenReady {
            ensureRemoteCommandsActive()
        }
        // First: a blend it ends can start a swap back to the listener's speed.
        crossfade.onSkipRequested()
        cancelSwap()
        if let play { setPlayWhenReady(play) }
        hasEnded = false
        pendingAdvancedFailure = nil
        if start <= 0, active.current?.item.id == currentItem?.id, let queued = active.queued, queued.item.id == item.id,
           let entry = active.advanceToQueued() {
            if playWhenReady {
                // Opened ahead isn't buffered: a playlist's item can still have nothing to play.
                awaitingFirstAudio = (item.id, .now)
                active.play()
                // What the player made of the preloaded copy a second in: an empty buffer, an item
                // not ready, or one that won't render look the same from here otherwise.
                let deck = active
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard deck.current === entry else { return }
                    PlaybackLog.debug(deck.bufferReport(entry) + " (a second after a preloaded start)", about: entry.item.trackID)
                }
            } else {
                awaitingFirstAudio = nil
                active.pause()
            }
            itemBecameCurrent(entry.item, reason: .requested)
            entryBecameCurrent(entry)
            return
        }
        openItem(item, at: start, reason: .requested)
    }

    public func play() {
        guard let item = currentItem else { return }
        ensureRemoteCommandsActive()
        setPlayWhenReady(true)
        hasEnded = false
        // Parked after its retries ran out (offline, say): the last attempt emptied the deck, so
        // there is nothing to resume. Play opens it again where it stopped, with a fresh budget.
        if active.current == nil, !isLoadingItem {
            cancelSwap()
            openItem(item, at: position, reason: nil)
            return
        }
        active.play()
        crossfade.syncTransport()
        updatePlayingState()
        publishNowPlaying()
    }

    public func pause() {
        resumeAfterInterruption = false
        pausePlayback()
    }

    public func togglePlayPause() {
        playWhenReady ? pause() : play()
    }

    /// Moves the playhead. Drops any crossfade in flight.
    public func seek(to time: TimeInterval) {
        guard currentItem != nil else { return }
        crossfade.onSeek(to: time)
        syncBackgroundLoops()
        endLiveSkip()
        shortEnd = nil
        let upper = duration > 0 ? duration : max(time, 0)
        let target = min(max(time, 0), upper)
        position = target
        retryPosition = target
        hasEnded = false
        // Sought mid-song as it was opened, this entry's clock would be off from the sound for the
        // rest of the track. Opened afresh it walks its frames first: a silent wait, once per item.
        if target > 0, let item = currentItem, let entry = active.current, entry.item.id == item.id, !entry.isPreciselyTimed {
            PlaybackLog.info("\(item.id): reopening it precisely timed for a seek to \(String(format: "%.3f", target))s", about: item.trackID)
            cancelSwap()
            openItem(item, at: target, reason: nil)
            publishNowPlaying()
            checkpoint()
            return
        }
        let seeking = ContinuousClock.now
        let soughtEntry = active.current
        let itemID = currentItem?.id
        active.seek(to: target) { [weak self] finished in
            guard let self, let soughtEntry,
                  self.active.current === soughtEntry,
                  self.currentItem?.id == itemID,
                  self.active.player.currentItem === soughtEntry.playerItem else { return }
            self.position = self.active.position
            self.publishNowPlaying()
            // Not one a newer seek replaced.
            guard finished else { return }
            self.logClock("a seek to \(String(format: "%.3f", target))s, \(TrackLog.ms(since: seeking))ms after it was asked for", on: self.active)
        }
        publishNowPlaying()
        checkpoint()
    }

    /// Seeks by `delta` seconds from the current position.
    public func skip(by delta: TimeInterval) {
        seek(to: position + delta)
    }

    /// Goes to ``upcomingItem`` now, cutting any blend. Returns false when nothing follows.
    @discardableResult
    public func skipToNext() -> Bool {
        guard let next = upcomingItem else { return false }
        load(next)
        return true
    }

    /// Whether "previous" should restart the current track rather than go back one.
    public var restartsOnPrevious: Bool { position > Self.backRestartsAfter }

    /// Stops and forgets the current item, and the sleep timer with it.
    public func stop() {
        crossfade.onSkipRequested()
        crossfade.release()
        cancelSwap()
        loadGeneration += 1
        pendingAdvancedFailure = nil
        [loadTask, preloadTask, armTask, statsTask, samplerTask].forEach { $0?.cancel() }
        samplerTask = nil
        silenceScans.values.forEach { $0.cancel() }
        silenceScans.removeAll()
        active.pause()
        active.clear()
        standby.retire(rate: rate)
        currentItem = nil
        upcomingItem = nil
        isPlaying = false
        isBuffering = false
        isLoadingItem = false
        setPlayWhenReady(false)
        position = 0
        duration = 0
        stats = nil
        signalPath = nil
        storedAnimatedArtworks.removeAll()
        lastError = nil
        if sleepTimer != nil { cancelSleepTimer() }
        remoteCommands?.deactivate()
        remoteCommandsActive = false
        publishNowPlaying()
        #if os(iOS)
        audioSession?.deactivate(force: true)
        #endif
    }

    /// Ask the delegate again what follows the current item — call after any queue edit (reorder,
    /// play next, shuffle, repeat mode, AutoPlay appending).
    public func upcomingItemDidChange() {
        refreshUpcoming()
    }

    /// Call when a DSP setting changes (EQ, widening, normalization, Automix): each loaded item is
    /// asked again whether it needs its tap, so a lossless track gains one the moment the EQ goes
    /// on and loses it again when the EQ goes off.
    public func audioProcessingDidChange(bypass: Bool? = nil) {
        if let bypass { bypassProcessing = bypass }
        for (entry, deck) in [(active.current, active), (active.queued, active), (standby.current, standby)] {
            guard let entry else { continue }
            applySignalPath(to: entry, on: deck)
        }
        if let entry = active.current, entry.item.id == currentItem?.id {
            signalPath = entry.signalPath
            // Gain can change even when the track keeps the same processing tap.
            publishPipelineFacts(for: entry)
        }
    }

    /// Lights the lock screen's like/dislike for the current item.
    public func setFeedback(_ status: LikeStatus) {
        feedbackStatus = status
        remoteCommands?.updateFeedback(isLiked: status == .like, isDisliked: status == .dislike)
    }

    // MARK: - Sleep timer

    /// Affects only timed requests. The crossfade controller handles end-of-track separately.
    public var sleepTimerFadeOut = true {
        didSet {
            guard oldValue != sleepTimerFadeOut, let deadline = sleepTimer?.deadline else { return }
            clearSleepSchedule()
            scheduleSleep(at: deadline)
        }
    }

    public func startSleepTimer(_ request: SleepTimerRequest) {
        clearSleepSchedule()
        if sleepTimer?.afterTrack == true { crossfade.onSleepTimerCleared() }
        switch request {
        case .minutes(let minutes):
            sleepTimer = SleepTimerState(presetMinutes: minutes, deadline: clock.now + TimeInterval(minutes) * 60)
        case .duration(let seconds):
            sleepTimer = SleepTimerState(deadline: clock.now + max(seconds, 0))
        case .endOfTrack:
            sleepTimer = SleepTimerState(afterTrack: true)
        }
        if let deadline = sleepTimer?.deadline { scheduleSleep(at: deadline) }
        updateAdvancePolicy()
    }

    public func cancelSleepTimer() {
        let hadTimer = sleepTimer != nil
        clearSleepSchedule()
        sleepTimer = nil
        updateAdvancePolicy()
        crossfade.onSleepTimerCleared()
        if hadTimer { delegate?.audioPlayerEngineDidCancelSleepTimer(self) }
    }

    /// How long until the sleep timer pauses playback; nil when none is set or it waits for the
    /// end of the track. Read it on a timeline (it is not observable, it changes continuously).
    public var sleepTimerRemaining: TimeInterval? {
        sleepTimer?.remaining(at: clock.now)
    }

    private func clearSleepSchedule() {
        sleepTask?.cancel()
        sleepTask = nil
        setSleepTimerGain(1)
    }

    private func setSleepTimerGain(_ gain: Float) {
        deckA.sleepTimerGain = gain
        deckB.sleepTimerGain = gain
    }

    private func scheduleSleep(at deadline: TimeInterval) {
        let clock = self.clock
        let fadeDuration = sleepTimerFadeOut ? min(10, max(0, deadline - clock.now)) : 0
        sleepTask = Task { [weak self] in
            do {
                // Sleep through the countdown. Derive each gain from the original deadline so
                // delayed wake-ups and track changes cannot extend the timer.
                let wait = deadline - clock.now - fadeDuration
                if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                while !Task.isCancelled, let self, self.sleepTimer?.deadline == deadline {
                    let remaining = max(0, deadline - clock.now)
                    if fadeDuration > 0 {
                        self.setSleepTimerGain(Float(min(1, remaining / fadeDuration)))
                    }
                    if remaining == 0 {
                        PlaybackLog.info("sleep timer ran out; pausing", about: self.currentItem?.trackID)
                        self.pause()
                        self.cancelSleepTimer()
                        return
                    }
                    try await Task.sleep(for: .seconds(min(0.05, remaining)))
                }
            } catch is CancellationError {
                return
            } catch {
                PlaybackLog.warning("Sleep timer interrupted", error: error)
                if !Task.isCancelled, self?.sleepTimer?.deadline == deadline { self?.cancelSleepTimer() }
            }
        }
    }

    // MARK: - Settings application

    func applyRate(_ value: Float) {
        let clamped = min(max(value, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        endLiveSkip()
        storedRate = clamped
        if !crossfade.isTransitioning {
            active.rate = clamped
            standby.rate = clamped
        }
        publishNowPlaying()
    }

    /// "Sleep after this track" must stop the queue player moving on by itself, so the next track
    /// is never heard; so must a blend, which brings the next track in on the other deck (see
    /// ``CrossfadeController/blendsNext``).
    func updateAdvancePolicy() {
        let advances = sleepTimer?.afterTrack != true && !crossfade.blendsNext
        active.advancesAutomatically = advances
        standby.advancesAutomatically = advances
    }

    func setPlayWhenReady(_ value: Bool) {
        canResumeOnBluetooth = false
        playWhenReady = value
        #if os(iOS)
        if value { audioSession?.activate() }
        #endif
        syncBackgroundLoops()
    }

    func pausePlayback() {
        endLiveSkip()
        setPlayWhenReady(false)
        active.pause()
        crossfade.syncTransport()
        updatePlayingState()
        publishNowPlaying()
        checkpoint()
    }

    func updatePlayingState() {
        let status = active.current?.playerItem.status
        let itemReady = status == .readyToPlay
        let playing = active.isPlaying && active.current?.item.id == currentItem?.id && itemReady
        // Not only on a change: a skip onto a preloaded item can go from playing to playing. And
        // only on a ready item: just after the skip the player still says it is playing, about an
        // item with nothing to play yet.
        if playing, let item = currentItem, let opened = awaitingFirstAudio, opened.itemID == item.id {
            PlaybackLog.info("first audio for \(item.id) \(TrackLog.ms(since: opened.since))ms after it was asked for", about: item.trackID)
            awaitingFirstAudio = nil
            logClock("first audio", on: active)
        }
        if playing != isPlaying {
            isPlaying = playing
            if playing, let item = currentItem {
                recovery.itemBecameAudible(item.id)
                // A retry that worked, or the track after one that was skipped, is playing: the
                // error has been dealt with and comes off the screen.
                lastError = nil
            }
            publishNowPlaying()
            checkpoint()
        }
        let waitingOnItem = active.isWaiting || status == .unknown
        isBuffering = currentItem != nil && (isLoadingItem || (playWhenReady && !hasEnded && waitingOnItem))
        syncBackgroundLoops()
    }

    func checkpoint() {
        guard let item = currentItem else { return }
        delegate?.audioPlayerEngine(self, checkpoint: PlaybackCheckpoint(itemID: item.id, position: position, isPlaying: isPlaying))
    }

    func sampleStats() {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return }
        publishPipelineFacts(for: entry)
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            let sampled = await PlaybackStatsSampler.sample(
                itemID: entry.item.id,
                playerItem: entry.playerItem,
                declared: entry.declaredFormat
            )
            guard !Task.isCancelled, let self, self.active.current === entry else { return }
            self.stats = sampled
        }
    }

    // MARK: - Test and diagnostics access

    func deck(_ id: PlaybackDeckID) -> PlaybackDeck { id == .a ? deckA : deckB }
    var activeDeckID: PlaybackDeckID { active.id }
    /// How long since the last transition finished (for a caller about to cut into the session
    /// deck, such as a mid-track quality swap, which should wait a few seconds after a blend).
    public var timeSinceLastTransition: TimeInterval? { crossfade.timeSinceTransition() }
}
