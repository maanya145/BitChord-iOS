import AudioCache
import AudioDSP
import Automix
import AVFoundation
import BitChordCore
import Canvas
import CarPlay
import Downloads
import Foundation
import InnerTube
import Integrations
import ListenTogether
import Lyrics
import MediaPlayer
import NetworkLibrary
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay
import SwiftUI
import Sources
import StreamResolution
import Theming
import WebKit

// Ports BitChordApplication.kt (process-wide setup) and the service graph MainActivity.kt and
// PlaybackService.kt reached through singletons: one container, created at launch and handed to
// every view through the environment.

/// How the app was launched, for the parts of startup a test run changes.
struct AppLaunchOptions: Hashable {
    /// Restore last session's queue (paused) at launch.
    var restoresQueue = true
    /// Publish Now Playing, take remote commands and own the audio session.
    var integratesWithSystem = true
    /// A UI test run: start from an empty queue so what the test plays is what it sees.
    var isUITest = false

    static let standard = AppLaunchOptions()

    /// Read from the process: `-uitesting` is passed by the XCUITests.
    static var current: AppLaunchOptions {
        var options = AppLaunchOptions()
        if ProcessInfo.processInfo.arguments.contains("-uitesting") {
            options.isUITest = true
            options.restoresQueue = false
        }
        return options
    }
}

/// Everything the app is made of, built once.
///
/// Construction is cheap: the network-facing pieces are lazy, and nothing here talks to the network
/// until a screen or the player asks. What BitChordApplication.kt did eagerly on a background
/// thread (opening the source registry, the stream resolver's disk caches) happens on first use.
@MainActor
@Observable
final class AppModel {
    /// The instance the running app uses, for entry points SwiftUI doesn't reach (App Intents,
    /// CarPlay, the widget's audio intents). Nil in unit tests that build their own.
    private(set) static var current: AppModel?

    // MARK: Core state

    let settings: AppSettings
    // Home and its layout editor use the same fetched shelves.
    private(set) var homeFeed = HomeFeedModel()
    let likeState: LikeState
    let searchHistory: SearchHistory
    let router: AppRouter
    let player: PlayerController
    let accounts: YouTubeAccountManager
    let sourceRegistry: SourceRegistry
    /// Whether the app is on screen (ui/ForegroundState.kt): the canvas video and the lyrics
    /// panel stop while it isn't. Inactive still counts as on screen: Control Center or a
    /// notification over the app leaves it visible, and the cover keeps moving as Apple's do.
    private(set) var isInForeground = true
    /// Bumped after the in-app language changes (LanguageBundle.override), so the whole tree is
    /// rebuilt with the new strings and layout direction without a relaunch.
    var languageRevision = 0
    /// Bumped when a linked Local Music folder or Apple Music library sync updates tracks.
    var localMusicSyncRevision = 0

    // MARK: Services

    /// The connection, as the quality ceilings, the Wi-Fi-only gate and the canvas switch see it
    /// (`NetworkStatusProviding`, so a test can stand in `NetworkMonitor`).
    @ObservationIgnored let network: any NetworkStatusProviding
    @ObservationIgnored let innerTube: InnerTubeClient
    @ObservationIgnored let repository: YTMusicRepository
    @ObservationIgnored let streamResolver: StreamResolver
    /// YouTube's own streams (the StreamResolution walk) as a StreamResolving.
    @ObservationIgnored let youTubeStreams: YouTubeStreamResolving
    /// The app's StreamResolving: add-ons, JioSaavn, modules and YouTube raced (Sources).
    @ObservationIgnored let sourceResolver: SourceResolver
    @ObservationIgnored let audioCache: AudioStreamCache?
    @ObservationIgnored let offlineBackup: OfflineBackup
    @ObservationIgnored let qualityCeiling: PlaybackQualityCeiling
    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let streamFacts: StreamFactsBook
    @ObservationIgnored let dspProcessors: [AudioDSPProcessor]
    @ObservationIgnored let palettes: ArtworkPaletteCache
    @ObservationIgnored let launch: AppLaunchOptions

    /// Coordinates automatic offline downloads for liked songs and selected auto-synced playlists.
    @ObservationIgnored let offlineSync = OfflineSyncController()
    /// Lyrics from every built-in provider, with InnerTube's signed-in client behind the two YouTube ones.
    @ObservationIgnored private(set) lazy var lyrics = LyricsRepository(
        session: BitChordHTTP.session,
        innerTube: InnerTubeLyricsClient(client: innerTube),
        store: launch.integratesWithSystem && !launch.isUITest ? .standard : nil
    )

    /// The playing track's lyrics, looked up as the track changes and shared by everything that
    /// shows them (Android: MainViewModel's lyrics state). Follows the player from ``start()``.
    @ObservationIgnored private(set) lazy var currentLyrics = CurrentTrackLyrics(repository: lyrics)

    /// The playing track's animated cover for the lock screen: the engine needs its
    /// `MPMediaItemAnimatedArtwork` resolved as the track and the ``CanvasPolicy`` inputs change,
    /// whether or not Now Playing is open. Follows the player from ``start()`` like
    /// ``currentLyrics`` does.
    @ObservationIgnored private(set) lazy var currentCanvas = CurrentTrackCanvas(app: self)

    /// What the mix view shows; idle until that is opened.
    @ObservationIgnored private(set) lazy var mixView = MixViewModel(player: player)

    /// Lyrics for a download's tags.
    @ObservationIgnored private lazy var downloadLyrics: DownloadLyricsProvider = { [lyrics, settings] song in
        var preferences = await MainActor.run { LyricsPreferences(settings: settings) }
        // Pick another enabled provider for file tags, even if Spicy Lyrics wins playback.
        preferences.enabledSources.remove(.spicyLyrics)
        let track = LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName, durationMs: song.durationMillis)
        guard let result = await lyrics.lyrics(for: track, preferences: preferences, onEvent: { _ in }) else { return nil }
        return AppModel.lyricTags(for: result)
    }

    /// Keep duet alignment in BitChord's private field and plain lyrics readable by other players.
    private nonisolated static func lyricTags(for result: LyricsResult) -> DownloadLyrics {
        let enhanced = LRCFormat.enhancedLRC(from: result.lines)
        return DownloadLyrics(plain: LRCFormat.lrc(from: result.lines), enhanced: enhanced.isEmpty ? nil : enhanced)
    }

    /// Saving a cache hit needs no connection, including when preparing embedded metadata.
    private nonisolated static func cachedDownloadTags(
        for song: Song, preferences: LyricsPreferences
    ) -> (DownloadLyrics?, DownloadArtwork?) {
        var lyrics: DownloadLyrics?
        if preferences.syncedLyricsEnabled, let result = LyricsDiskStore.standard.load(song.videoId),
           result.source != .spicyLyrics, preferences.activeSources.contains(result.source) {
            lyrics = lyricTags(for: result)
        }
        let images = ArtworkImageCache.shared
        for size in [ArtworkSize.player, ArtworkSize.header, ArtworkSize.lockScreen, ArtworkSize.card, ArtworkSize.row] {
            guard let url = song.artworkURL(at: size),
                  let image = images.memoryImage(for: url, pixels: size) ?? images.diskImage(for: url, pixels: size),
                  let data = image.jpegData(compressionQuality: 0.9) else { continue }
            return (lyrics, DownloadArtwork(data: data, mime: "image/jpeg"))
        }
        return (lyrics, nil)
    }

    /// Reuse the player's lossless container conversion, reading the completed local transfer in chunks.
    private nonisolated static func remuxDownloadedOpus(from input: URL, to output: URL) async throws -> Bool {
        let source = WebMToFMP4AudioSource(upstream: FileAudioSource(url: input, mimeType: "audio/webm"))
        do {
            let info = try await source.contentInfo()
            guard info.mimeType == "audio/mp4", info.contentLength > 0 else { return false }
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            var offset: Int64 = 0
            while offset < info.contentLength {
                try Task.checkCancellation()
                let end = min(offset + 512 * 1024, info.contentLength)
                let bytes = try await source.read(offset..<end)
                guard bytes.count == end - offset else { return false }
                try handle.write(contentsOf: bytes)
                offset = end
            }
            try handle.synchronize()
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AudioCacheError {
            DebugLog.w("Downloads", "Could not repackage Opus audio", error: error)
            return false
        } catch {
            DebugLog.w("Downloads", "Could not read or write the local audio file", error: error)
            throw error
        }
    }

    /// Downloads: a background URLSession plus the library in Application Support. Created on
    /// first use, and at the latest shortly after launch (``start()``), before iOS can ask about
    /// finished background transfers.
    @ObservationIgnored private var downloadsInitialized = false
    @ObservationIgnored private(set) lazy var downloads: DownloadManager = {
        downloadsInitialized = true
        let resolver = streamResolver
        let manager = DownloadManager.live(
            settings: settings,
            resolver: sourceResolver,
            network: network,
            library: downloadLibrary,
            lyricsProvider: downloadLyrics,
            refusalHandler: { url, status in await resolver.onPlaybackRefused(url: url, statusCode: status) }
        )
        manager.resolvePlaceholder = { [repository] song in
            guard song.isUnresolvedSpotify else { return song }
            let target = TrackMatcher.targetOf(song)
            let search: SpotifyImport.Search = { query in
                try await YouTubeNetworkBlock.shared.waitForCooldown()
                return try await repository.searchSignedOut(query: query, filter: .songs).compactMap(\.song)
            }
            guard var match = try await SpotifyImport.match(target, search: search), !match.isUnresolvedSpotify else {
                throw DownloadError(L10n.spotifyEmptyTracks)
            }
            match.thumbnailUrl = match.thumbnailUrl ?? song.thumbnailUrl
            match.playbackSource = song.playbackSource
            match.playbackSourceType = song.playbackSourceType
            match.playbackSourceId = song.playbackSourceId
            return match
        }
        manager.remuxOpus = { input, output in
            try await Self.remuxDownloadedOpus(from: input, to: output)
        }
        manager.cachedAudio = { [offlineBackup, settings] song in
            do {
                return try await offlineBackup.downloadSource(for: song, requireYouTubeAAC: settings.exportCompatibleDownloads)
            } catch {
                if !Task.isCancelled { DebugLog.w("Downloads", "Cached audio lookup failed", error: error) }
                throw error
            }
        }
        manager.cachedTags = { [settings] song in
            let preferences = LyricsPreferences(settings: settings)
            return await Task.detached(priority: .utility) {
                AppModel.cachedDownloadTags(for: song, preferences: preferences)
            }.value
        }
        // An add-on's DASH stream arrives as a converted playlist on this device (`bitchord-hls://`).
        manager.localPlaylist = { SourceManifestFiles.standard.playlistText(for: $0) }
        manager.isForeground = { [weak self] in self?.isInForeground ?? false }
        manager.beginBackgroundTask = { name, expirationHandler in
            let tokenBox = LockedValue<UIBackgroundTaskIdentifier>(.invalid)
            let raw = UIApplication.shared.beginBackgroundTask(withName: name) {
                Task { @MainActor in
                    expirationHandler()
                    let current = tokenBox.value
                    if current != .invalid {
                        tokenBox.value = .invalid
                        UIApplication.shared.endBackgroundTask(current)
                    }
                }
            }
            tokenBox.value = raw
            return raw == .invalid ? nil : UInt64(raw.rawValue)
        }
        manager.endBackgroundTask = { rawValue in
            let identifier = UIBackgroundTaskIdentifier(rawValue: Int(rawValue))
            if identifier != .invalid {
                UIApplication.shared.endBackgroundTask(identifier)
            }
        }
        return manager
    }()

    /// What is saved on this device (downloads and Files imports). Opened on first use: the
    /// first track that needs to know whether it is saved.
    @ObservationIgnored private(set) lazy var downloadLibrary = DownloadLibrary.live()

    /// Artist pictures, pages and genres, kept on this device. Loaded at launch (`start()`).
    @ObservationIgnored private(set) lazy var replayFacts = ReplayArtistFacts.standard(
        genresEnabled: ReplayText.genresAvailable(settings: settings)
    )
    @ObservationIgnored private(set) lazy var replayStats = ReplayListeningStats.standard(facts: replayFacts)
    @ObservationIgnored private(set) lazy var replayRecorder = ReplayListeningRecorder(sink: replayStats)
    /// The lookups behind Replay: the album a track belongs to, and each artist's picture, page
    /// and genres.
    @ObservationIgnored private(set) lazy var replayEnrichment: ReplayEnrichment = {
        let repository = self.repository
        return ReplayEnrichment(
            stats: replayStats,
            facts: replayFacts,
            trackLinks: { try await repository.trackLinks(videoId: $0) },
            searchArtist: { name in
                let rows = (try? await repository.search(query: name, filter: .artists)) ?? []
                for case .browse(let item) in rows {
                    return ReplayArtistCard(title: item.title, imageUrl: item.thumbnailUrl, browseId: item.browseId)
                }
                return nil
            },
            genres: { await MusicBrainzArtistGenres.fetch(artist: $0, session: BitChordHTTP.session) }
        )
    }()

    @ObservationIgnored private(set) lazy var spotifyTokens = CanvasSpotifyTokenStore(
        session: BitChordHTTP.session,
        isEnabled: { [settings] in await !settings.disableSpotifyCanvas },
        cookie: { [settings] in await settings.spotifySpdcToken },
        harvester: SpotifyTokenHarvester()
    )

    @ObservationIgnored private(set) lazy var localPlaylists: LocalPlaylistStore = {
        let store = LocalPlaylistStore()
        store.onDeviceLikesChanged = { [weak player] ids in
            player?.deviceLikesChanged(ids)
        }
        return store
    }()

    /// Animated cover art (Apple Music, Tidal, community, Spotify).
    @ObservationIgnored private(set) lazy var canvas = CanvasRepository(
        session: BitChordHTTP.session,
        tokens: spotifyTokens
    )

    /// Listen Together: party membership and the socket. The sync coordinator starts once a party
    /// is joined (see ``partySync``).
    @ObservationIgnored private(set) lazy var partyStore = PartyServerStore.standard(defaultServer: Self.defaultPartyServer)
    @ObservationIgnored private(set) lazy var party = PartyClient(
        store: partyStore,
        urlSession: BitChordHTTP.session,
        identityProvider: PartyIdentityFromAccount(accounts: accounts, store: partyStore)
    )
    @ObservationIgnored private(set) lazy var partyBridge = PartyPlaybackBridge(player: player)
    @ObservationIgnored private(set) lazy var partySync = PartySyncCoordinator(
        client: party,
        bridge: partyBridge,
        stash: PartyQueueStashAdapter(queue: queue)
    )
    /// Listen Together for the Social screens: create/join/leave, members, host controls. Starting
    /// and stopping ``partySync``, the queue's party context and the personal-queue stash follow
    /// from its state by themselves.
    @ObservationIgnored private(set) lazy var listenTogether = ListenTogetherSession(client: party, sync: partySync, player: player)

    /// No download or inference at launch. The Karaoke control owns prepare and release.
    @ObservationIgnored private(set) lazy var karaokeModel: KaraokeModel = {
        let info = Bundle.main.infoDictionary
        var components = URLComponents()
        components.scheme = "https"
        components.host = info?["KARAOKE_MODEL_HOST"] as? String
        components.path = info?["KARAOKE_MODEL_PATH"] as? String ?? ""
        return KaraokeModel(source: components.url)
    }()

    // MARK: Automix, versions, upgrades

    /// The playback cache's renditions as files Automix can decode (nil without a cache).
    @ObservationIgnored let automixRenditions: AudioCacheRenditions?
    /// Automix's planner behind the engine's transitions (the engine holds it weakly).
    @ObservationIgnored let automix: AutomixTransitionPlanner
    /// Song ↔ music video alignment behind ``PlayerController/switchVersion()``.
    @ObservationIgnored let versionAlignment: VersionAlignmentService
    /// The second look for a better copy of a track that started below the request.
    @ObservationIgnored let qualityUpgrades: QualityUpgradeController
    /// Read off the main actor by the analyzer: whether it may measure, and how hard.
    @ObservationIgnored private let automixStopped: AtomicFlag
    @ObservationIgnored private let automixBudget: LockedValue<AutomixAnalysisBudget>

    /// Play-history pings, so plays show in the account's YouTube Music history.
    @ObservationIgnored private(set) lazy var historyTracker: PlaybackHistoryTracker = {
        let resolver = streamResolver
        let network = self.network
        return PlaybackHistoryTracker(
            session: BitChordHTTP.session,
            auth: InnerTubeStreamAuth(client: innerTube),
            signatureTimestamp: { await resolver.signatureTimestamp() },
            isNetworkAvailable: { network.status.isOnline },
            language: { InnerTubeLocale.currentLanguage() }
        )
    }()

    /// Where Listen Together's party server lives unless the listener typed another (Android's
    /// `LISTEN_TOGETHER_SERVER` build default).
    static let defaultPartyServer = "https://api.bitchord.kushagrasingh.in"

    @ObservationIgnored private var started = false
    @ObservationIgnored private(set) var accountStartup: Task<Void, Never>?
    @ObservationIgnored private var observers: [PlaybackEventObserver] = []
    @ObservationIgnored private var widgetObserver: WidgetSnapshotObserver?
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    @ObservationIgnored private var outputRouteTask: Task<Void, Never>?
    @ObservationIgnored private let artworkWarmer = PlayerArtworkWarmer()
    @ObservationIgnored private var hasActiveWidgetSession = false
    @ObservationIgnored private var sceneDisconnectObserver: NSObjectProtocol?
    @ObservationIgnored private var appTerminateObserver: NSObjectProtocol?

    init(
        settings: AppSettings,
        likeState: LikeState,
        searchHistory: SearchHistory,
        network: any NetworkStatusProviding,
        innerTube: InnerTubeClient,
        audioCache: AudioStreamCache?,
        launch: AppLaunchOptions,
        lastPlayed: LastPlayedStore = .standard()
    ) {
        self.settings = settings
        self.likeState = likeState
        self.searchHistory = searchHistory
        self.network = network
        self.innerTube = innerTube
        self.audioCache = audioCache
        self.launch = launch
        palettes = .shared
        router = AppRouter()

        let repository = YTMusicRepository(client: innerTube, likeState: likeState, searchLanguage: {
            LanguageBundle.override ?? Locale.preferredLanguages.first
        })
        self.repository = repository
        accounts = YouTubeAccountManager(
            client: innerTube,
            repository: repository,
            store: YouTubeAuthStore(credentials: ResilientCredentialStore()),
            clearBrowserCookies: { await YouTubeBrowserCookies.clearGoogleCookies(in: WKWebsiteDataStore.default().httpCookieStore) }
        )

        let ceiling = PlaybackQualityCeiling(settings: settings, network: network)
        qualityCeiling = ceiling
        streamResolver = StreamResolver.standard(
            session: BitChordHTTP.session,
            configuration: Self.streamConfiguration(ceiling: ceiling),
            poTokens: WebViewPoTokenProvider(),
            auth: InnerTubeStreamAuth(client: innerTube)
        )
        youTubeStreams = YouTubeStreamResolving(resolver: streamResolver)
        sourceRegistry = SourceRegistry(environment: .live(
            settings: settings,
            youTubeSearch: InnerTubeSongSearch(repository: repository),
            youTubeStreams: youTubeStreams
        ))
        sourceResolver = SourceResolver(registry: sourceRegistry)

        // Tests share no figures through the real defaults.
        let facts = StreamFactsBook(defaults: launch.integratesWithSystem ? .standard : nil)
        streamFacts = facts
        let processors = PlaybackDeckID.allCases.map { _ in AudioDSPProcessor(facts: facts) }
        dspProcessors = processors
        engine = AudioPlayerEngine(configuration: AudioPlayerEngine.Configuration(
            audioProcessorFactory: { deck in processors[deck == .a ? 0 : 1] },
            integratesWithSystem: launch.integratesWithSystem,
            remoteCommandCenter: launch.integratesWithSystem ? SystemRemoteCommandCenter(showsSkipIntervals: false, showsFeedbackCommands: true) : nil,
            artworkSession: BitChordHTTP.session
        ))
        queue = PlaybackQueueController(
            settings: settings,
            lastPlayed: lastPlayed,
            partyStash: .standard(),
            radioSource: InnerTubeRadioSource(repository: repository),
            sleepTimer: SleepTimer()
        )
        let resolver = streamResolver
        let sources = PlaybackSourceFactory(
            resolver: sourceResolver,
            youTube: youTubeStreams,
            cache: audioCache,
            facts: facts,
            request: { ceiling.currentRequest },
            atmosAllowed: { DeviceCodecs.shared.playsDolbyAtmos && Self.atmosSetting.value },
            youtubePremiumAllowed: { Self.premiumAudioSetting.value },
            youtubeAudioCodec: { Self.youtubeCodecSetting.value },
            onRefused: { url, status in Task { await resolver.onPlaybackRefused(url: url, statusCode: status) } }
        )
        sources.isOffline = { [network] in !network.status.isOnline }
        // An add-on's lossless and Atmos arrive as playlists: laid out as one file each, so the
        // cache fetches them once and keeps them.
        sources.segmented = SegmentedSources(session: BitChordHTTP.session) { SourceManifestFiles.standard.playlistText(for: $0) }
        sources.isUnmetered = { [network] in network.status.isOnline && network.status.isMetered != true }
        player = PlayerController(engine: engine, queue: queue, settings: settings, sources: sources, likeState: likeState, processors: processors)
        sources.isPlaying = { [weak player = self.player] videoId in player?.currentSong?.videoId == videoId }
        sources.isBuffering = { [weak player = self.player] in player?.engine.isBuffering ?? false }
        sources.isQueued = { [weak player = self.player] videoId in player?.queue.state.songs.contains { $0.videoId == videoId } ?? false }
        // A couple of seconds of sound: the track playing has its start before anything ahead is looked up.
        sources.isSounding = { [weak player = self.player] in player.map { $0.isPlaying && $0.position >= 2 } ?? true }
        // Off: JioSaavn, quick enough to ask for the next track before it plays.
        let quickSources = sourceResolver
        sources.quickCopy = { song, request in try await quickSources.prefetchSubstitute(TrackMatcher.targetOf(song), request: request) }
        offlineBackup = OfflineBackup(cache: audioCache, file: launch.integratesWithSystem && !launch.isUITest ? OfflineBackup.defaultFile : nil)

        // Automix: the analyzer reads the cache's renditions; the planner answers the engine.
        let youTube = youTubeStreams
        let headSource: @Sendable (String) -> (any AudioRangeDataSource)? = { videoId in
            WebMToFMP4AudioSource(
                upstream: HTTPAudioSource(onRefused: { url, status in Task { await resolver.onPlaybackRefused(url: url, statusCode: status) } }) {
                    try await youTube.resolveStream(for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
                },
                key: AudioCacheKey.youtube(videoId: videoId)
            )
        }
        let playingKeys = sources.playingKeys
        let renditions = audioCache.map { cache in
            AudioCacheRenditions(cache: cache, headSource: headSource, playingKey: { playingKeys.key(for: $0) })
        }
        automixRenditions = renditions
        let stopped = AtomicFlag(false)
        let budget = LockedValue(AutomixAnalysisBudget.balanced)
        automixStopped = stopped
        automixBudget = budget
        let search = InnerTubeSongSearch(repository: repository)
        let registry = sourceRegistry
        automix = AutomixTransitionPlanner(isStopped: { stopped.value }) {
            TrackAnalyzer(
                renditions: renditions,
                store: AutomixAnalysisStore(),
                catalogMatcher: AutomixYouTubeMatcher(search: { try await search.searchSongs($0) },
                                                      isAddon: { registry.config($0)?.kind == .addon }),
                isStopped: { stopped.value },
                budget: { budget.value }
            )
        }

        versionAlignment = VersionAlignmentService(
            aligner: VersionAlignmentService.makeAligner(renditions: renditions, session: BitChordHTTP.session),
            cache: audioCache,
            renditions: renditions,
            headSource: headSource,
            remoteStream: { videoId in
                try? await youTube.resolveStream(for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
            }
        )

        let upgradeSearch = SourceUpgradeSearch(resolver: sourceResolver, registry: sourceRegistry, request: { ceiling.currentRequest })
        qualityUpgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(search: upgradeSearch, requestForNow: { ceiling.currentRequest }, atmosWanted: sources.atmosAllowed),
            search: upgradeSearch,
            settings: settings
        )

        sources.savedFile = { [weak self] song in self?.savedFile(for: song) }
        sources.forgetMissing = { [weak self] song in self?.downloadLibrary.forgetMissing(song.videoId) }
        // One pass that also drops records whose file is gone, so those tracks stay in the backup.
        offlineBackup.savedSongs = { [weak self] in self?.downloadLibrary.songs(includeImported: false) ?? [] }
        offlineBackup.atmosAllowed = sources.atmosAllowed
        sources.networkSource = { [weak self] song in self?.networkSource(for: song) }
        sources.canSubstitute = { [sourceResolver] request in sourceResolver.canSubstituteForYouTube(request) }
        player.localPlaylistStore = { [weak self] in self?.localPlaylists }
        player.rate = { [weak self] videoId, status in
            guard let self, await self.innerTube.isSignedIn else { return }
            try await self.repository.rate(videoId: videoId, status: status)
        }
        player.versionFinder = { [weak self] song in await self?.otherVersion(of: song) }
        player.musicOnlyRequest = { ceiling.currentRequest }
        player.musicOnlyFinder = { [sourceResolver, repository] video, request in
            await sourceResolver.musicOnlyAudio(for: video, request: request) {
                let row = await repository.resolveAudio(for: video, using: TrackMatcherVersions())
                return row.videoId == video.videoId || row.isVideo || row.isPodcast ? nil : row
            }
        }
        automix.mixesAlbumTracks = { [settings] in settings.automixSameAlbum }
        // With a direct source on, the row can still change to that source's copy, whose length and
        // mix points differ, until its stream is in hand.
        automix.isNextStreamReady = { [settings, engine] in settings.directSourceStream == .off || engine.isUpcomingLoaded }
        automix.songAfterLoop = { [player] in player.queue.state.upcoming.first }
        engine.transitionPlanner = automix
        player.automix = automix
        player.qualityUpgrades = qualityUpgrades
        qualityUpgrades.follow(ceiling)
        let alignment = versionAlignment
        player.versionAligner = { source, target in await alignment.offset(from: source, to: target) }
        alignment.publishStatus(to: player)
        player.onSongLiked = { [weak self] song in self?.offlineSync.handleSongLiked(song) }
    }

    /// The live app: shared settings, the Keychain, the shared InnerTube client, the disk cache.
    static func live(launch: AppLaunchOptions = .current) -> AppModel {
        // Before anything that logs: the file opens with the build and the device, or stays off.
        DiagnosticLog.shared.setEnabled(AppSettings.shared.keepDiagnosticLog, header: DiagnosticLog.launchHeader())
        CrashReports.shared.start()
        // First, before any cache opens: the first launch of a new build drops what the old one
        // wrote, the audio cache an earlier build left in Caches included.
        // Before that: the wipe records this build, and an install that has no record yet is new.
        Welcome.settle(hadPriorLaunch: launch.isUITest || AppSettings.shared.hasRecordedVersion)
        VersionUpdateWipe.run(settings: .shared)
        // Migrate legacy songs before the store checks each entry's format and cached ranges.
        AudioStreamCache.moveCache()
        let cache: AudioStreamCache?
        do {
            let opened = try AudioStreamCache(configuration: .standard(limitBytes: AppSettings.shared.audioCacheLimitBytes))
            cache = opened
            // Nothing plays yet, so no partial add-on copy has anyone to finish it (Android's start-up
            // `dropForeignEntries(keep = emptySet())`). Whole ones stay.
            Task { await opened.dropPartialAddonEntries(keepingTracks: []) }
        } catch {
            DebugLog.e("App", "the audio cache could not be opened; streaming uncached", error: error)
            cache = nil
        }
        let model = AppModel(
            settings: .shared,
            likeState: .shared,
            searchHistory: .shared,
            network: NetworkMonitor(),
            innerTube: .shared,
            audioCache: cache,
            launch: launch
        )
        current = model
        return model
    }

    /// The resolver's walk (StreamResolution's default catalog: VISIONOS first, then the embedded
    /// player and the cipher tier) and the playback ceiling read live from the per-network setting.
    nonisolated static func streamConfiguration(ceiling: PlaybackQualityCeiling) -> StreamResolver.Configuration {
        var configuration = StreamResolver.Configuration()
        configuration.catalog = streamCatalog
        configuration.playbackCeilingKbps = { ceiling.effectiveQuality.maxKbps ?? Int.max }
        configuration.preferAuthenticatedClients = { Self.premiumAudioSetting.value }
        configuration.ageRestrictionMessage = { signedIn in
            L10n.tr(signedIn ? "age_restricted_account" : "age_restricted_sign_in")
        }
        configuration.preferredAudioCodec = { Self.youtubeCodecSetting.value }
        configuration.language = { InnerTubeLocale.currentLanguage() }
        return configuration
    }

    /// StreamResolution's default walk, in its order.
    nonisolated static var streamCatalog: [StreamClientProfile] {
        StreamClientProfile.defaultCatalog
    }

    // MARK: - Startup

    /// Everything that can wait until the first frame: restoring the signed-in session and last
    /// session's queue, the cache following its size setting, playback observers.
    func start() {
        guard !started else { return }
        started = true
        if UIApplication.shared.applicationState == .background { isInForeground = false }
        Self.atmosSetting.value = settings.dolbyAtmos
        trackers.append(ChangeTracker.track({ [settings] in settings.dolbyAtmos }) { on in Self.atmosSetting.value = on })
        Self.premiumAudioSetting.value = settings.youtubePremiumAudio && accounts.isSignedIn
        trackers.append(ChangeTracker.track({ [settings, accounts] in settings.youtubePremiumAudio && accounts.isSignedIn }, initial: false) { [weak self] on in
            Self.premiumAudioSetting.value = on
            guard let self else { return }
            self.player.sources.invalidateReadAhead()
            let resolver = self.streamResolver
            Task { [weak self] in
                await resolver.forgetResolved()
                self?.player.refreshPrefetch()
            }
        })
        Self.youtubeCodecSetting.value = settings.youtubeAudioCodec
        trackers.append(ChangeTracker.track({ [settings] in settings.youtubeAudioCodec }, initial: false) { [weak self] codec in
            Self.youtubeCodecSetting.value = codec
            guard let self else { return }
            self.player.sources.invalidateReadAhead()
            let resolver = self.streamResolver
            Task { [weak self] in
                await resolver.forgetResolved()
                self?.player.refreshPrefetch()
            }
        })
        // A renewed sign-in may have the same listener key. Reset only after the session is active.
        accounts.onIdentityChange = { [weak self] _ in
            Task { [weak self] in await self?.refreshStreamSession() }
        }
        if let audioCache { _ = audioCache.followLimit(of: settings) }
        // The settings switch: off deletes the log file, on starts a fresh one.
        trackers.append(ChangeTracker.track({ [settings] in settings.keepDiagnosticLog }, initial: false) { on in
            DiagnosticLog.shared.setEnabled(on, header: DiagnosticLog.launchHeader())
        })

        // Keep the same tap across mic toggles. This checks for the file only,
        // without loading weights or running the separator at launch.
        trackers.append(ChangeTracker.track({ [settings, player] in
            settings.karaokeFeature && !player.karaokeSafety.tooSlow && !player.isInParty
        }) { [weak self] eligible in
            guard let self else { return }
            self.player.engine.standbyStereoTap = eligible && self.karaokeModel.isInstalled
        })
        // Automix measures nothing while it is off or a party is on (every device then moves
        // through the plain transition together), and at the CPU budget the listener chose.
        trackers.append(ChangeTracker.track({ [settings, player] in !settings.effectiveAutomix || player.isInParty || player.karaoke != nil }) { [automixStopped] stopped in
            automixStopped.value = stopped
        })
        // Direct source stream stands aside during a party: every member starts where the host is.
        trackers.append(ChangeTracker.track({ [player] in player.isInParty }) { [qualityCeiling] inParty in qualityCeiling.setInParty(inParty) })
        // Disabling, editing, or reordering sources drops stale read-ahead lookups and cancels
        // active upgrade searches when no higher-ranked sources remain active.
        trackers.append(ChangeTracker.track({ [sourceRegistry] in sourceRegistry.configs }, initial: false) { [weak self] _ in
            guard let self else { return }
            self.player.sources.invalidateReadAhead()
            self.player.invalidateMusicOnlyLookups()
            self.sourceResolver.clearStillLooking()
            self.player.refreshPrefetch()
            let canSubstitute = self.sourceResolver.canSubstituteForYouTube(self.qualityCeiling.currentRequest)
            self.qualityUpgrades.sourcesChanged(canSubstitute: canSubstitute)
        })
        trackers.append(ChangeTracker.track({ [settings] in settings.automixPerformanceMode }) { [automixBudget] mode in
            automixBudget.value = AutomixAnalysisBudget(mode)
        })
        listenTogether.start()
        // Keep the audio output route snapshot fresh even while Now Playing is closed (e.g. Discord status).
        outputRouteTask?.cancel()
        outputRouteTask = AudioOutputStatus.shared.followAudioSession()
        // What Replay already knows about each artist, and whether it may ask MusicBrainz for
        // genres.
        let facts = replayFacts
        Task.detached { facts.load() }
        trackers.append(ChangeTracker.track({ [settings] in ReplayText.genresAvailable(settings: settings) }) { facts.genresEnabled = $0 })
        // Lyrics load when the track changes, whether or not the player is open.
        currentLyrics.follow(player: player, settings: settings)
        // And the lock screen's animated cover is resolved on the same trigger, for the
        // `MPMediaItemAnimatedArtwork` the engine publishes.
        currentCanvas.follow(app: self)
        // The covers a skip lands on are warmed while this track plays.
        trackers.append(ChangeTracker.track({ [player] in
            let queue = player.queueState
            return [queue.previousIndex, queue.nextIndex].map { index in
                index.flatMap { queue.songs.indices.contains($0) ? queue.songs[$0].thumbnailUrl : nil }
            }
        }) { [player, artworkWarmer] _ in
            artworkWarmer.schedule(PlayerArtworkWarmer.neighbours(in: player.queueState))
        })

        let widgetSnapshotObserver = WidgetSnapshotObserver(player: player)
        widgetSnapshotObserver.shouldPublish = { [weak self] in
            guard let self else { return false }
            if self.player.playWhenReady || self.player.isPlaying {
                self.hasActiveWidgetSession = true
            }
            return self.hasActiveWidgetSession
        }
        self.widgetObserver = widgetSnapshotObserver
        let observers: [PlaybackEventObserver] = [
            ScrobblingObserver(settings: settings, network: network),
            DiscordPresenceObserver(
                settings: settings,
                speed: { [weak self] in self?.player.speed ?? 1 },
                stats: { [weak self] song in
                    // Only the figures measured on this row's own copy: after a track change the
                    // engine still reports the outgoing one's until the sampler runs again.
                    guard let player = self?.player, let stats = player.stats,
                          stats.itemID == player.sources.engineItemID(for: song) else { return nil }
                    return stats
                }
            ),
            ReplayObserver(recorder: replayRecorder, enrichment: replayEnrichment),
            YouTubeHistoryObserver(tracker: historyTracker),
            widgetSnapshotObserver,
            OfflineBackupObserver(backup: offlineBackup, upcoming: { [weak self] in
                Array((self?.player.queue.state.upcoming ?? []).prefix(AudioStreamCache.queueDepth))
            }),
        ]
        observers.forEach(player.addObserver)
        self.observers = observers

        if launch.restoresQueue {
            _ = player.restore()
        }
        // Keep widgets in their idle state after a cold launch/termination until playback starts.
        widgetSnapshotObserver.clearSnapshot()
        if #available(iOS 18.0, *) {
            PlayerControlState.publishPlayback(player.playWhenReady)
            trackers.append(ChangeTracker.track({ [player] in player.sleepTimer }) { [player] _ in
                PlayerControlState.publishTimer(of: player)
            })
        }
        trackers.append(ChangeTracker.track({ [player] in player.playWhenReady }, initial: false) { [weak self] playing in
            if #available(iOS 18.0, *) { PlayerControlState.publishPlayback(playing) }
            self?.playbackIntentChanged(playing)
        })
        if sceneDisconnectObserver == nil {
            sceneDisconnectObserver = NotificationCenter.default.addObserver(
                forName: UIScene.didDisconnectNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let windowScene = note.object as? UIWindowScene,
                          windowScene.session.role == .windowApplication else { return }
                    self?.handleWindowSceneRemoved(excludingSessions: [windowScene.session], disconnectedScene: windowScene)
                }
            }
        }
        if appTerminateObserver == nil {
            appTerminateObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleTermination()
                }
            }
        }
        // The rest reads the Keychain and asks YouTube: not from a unit test.
        guard launch.integratesWithSystem else { return }
        accountStartup = Task { [weak self] in
            guard let self else { return }
            await self.accounts.restore()
            if self.accounts.isSignedIn {
                await self.refreshStreamSession()
                Task { await self.accounts.loadChannels() }
            }
            self.offlineSync.start(in: self)
        }
        Task { [weak self] in
            guard let self else { return }
            await self.accountStartup?.value
            // Downloads re-attach to their background session soon after launch, off the first frame.
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                DebugLog.d("Downloads", "Startup interrupted")
                return
            }
            _ = self.downloads
            if UIApplication.shared.applicationState != .background {
                self.offlineSync.catchUpIfDue()
            }
            await self.syncLocalMusicOnWake()
        }
        Task.detached(priority: .utility) { [streamResolver] in
            await streamResolver.prewarm()
        }
    }

    func networkProxyChanged() {
        sourceRegistry.reloadAddonRoutes()
        Task { await refreshStreamSession() }
    }

    private func refreshStreamSession() async {
        do {
            player.sources.invalidateReadAhead()
            await streamResolver.onSessionChanged()
            try Task.checkCancellation()
            player.refreshPrefetch()
        } catch {
            DebugLog.d("Playback", "Session refresh interrupted")
        }
    }

    /// The app went to the background: write the restart snapshot and refresh widgets now.
    func didEnterBackground() {
        streamFacts.flushLoudness()
        player.flushPersistence()
        if hasActiveWidgetSession {
            widgetObserver?.flushReload()
        }
    }

    /// Writes the latest player state into the App Group and requests an immediate widget reload.
    func refreshWidgets() {
        guard hasActiveWidgetSession else {
            widgetObserver?.clearSnapshot()
            return
        }
        widgetObserver?.flushReload()
    }

    /// Handles an iPhone/iPad window scene being swiped away or disconnected when no CarPlay/window scene remains.
    func handleWindowSceneRemoved(excludingSessions discardedSessions: Set<UISceneSession> = [], disconnectedScene: UIScene? = nil) {
        let otherInterfaceActive = UIApplication.shared.connectedScenes.contains { scene in
            if let disconnectedScene, scene === disconnectedScene { return false }
            if discardedSessions.contains(scene.session) { return false }
            if scene is CPTemplateApplicationScene { return true }
            if let windowScene = scene as? UIWindowScene,
               windowScene.session.role == .windowApplication {
                return windowScene.activationState != .unattached
            }
            return false
        }
        guard !otherInterfaceActive else { return }
        handleTermination()
    }

    /// Stops playback, deactivates the audio session, and returns widgets/Live Activities to idle when the app is terminated.
    func handleTermination() {
        streamFacts.flushLoudness()
        let needsWidgetReset = hasActiveWidgetSession || NowPlayingSnapshot.load() != nil
        hasActiveWidgetSession = false
        player.stopPlaybackForIdle()
        if #available(iOS 18.0, *) {
            PlayerControlState.publishPlayback(false)
            PlayerControlState.publishTimer(of: player)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if needsWidgetReset {
            widgetObserver?.clearSnapshot()
        }
    }

    private func playbackIntentChanged(_ playing: Bool) {
        if playing {
            let becameActive = !hasActiveWidgetSession
            hasActiveWidgetSession = true
            if becameActive {
                widgetObserver?.flushReload()
            }
        }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isInForeground = phase != .background
        if phase == .inactive { streamFacts.flushLoudness() }
        if phase == .active {
            offlineSync.catchUpIfDue()
            if downloadsInitialized {
                downloads.appDidBecomeActive()
            }
            Task { @MainActor [weak self] in
                await self?.syncLocalMusicOnWake()
            }
            // Activation diagnostics. One cheap line per activation so a user's pasted log can answer:
            // which build, which kind of in-app page was on top (for example the sign-in web view),
            // whether the app published anything to the system, and where the audio is
            // routed. It is kept in Release builds, so it carries no titles, ids or device names.
            let top = router.path(for: router.selectedTab).last.map { route in
                // The case name only: describing the whole route would build its payload (ids, titles) just to cut it off.
                Mirror(reflecting: route).children.first?.label ?? String(describing: route)
            } ?? "root"
            let nowPlayingSet = MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.prefix(4).map(\.portType.rawValue)
            TrackLog.i("Activation", "bundle=\(Bundle.main.bundleIdentifier ?? "?") top=\(top) np=\(nowPlayingSet) route=\(outputs)")

            // Note: opening the player here on every foreground is intentionally NOT done.
            // Widgets and the Dynamic Island already send bitchord://player via widgetURL,
            // which is handled by onOpenURL → model.open() → DeepLink.player → router.
            // Calling router.handle(.player) here unconditionally would open the player
            // every time the user switches back to the app, even from an unrelated foreground.
        }
        if phase == .background {
            // Held open until the list is on disk: the process may be suspended a moment from now.
            let token = UIApplication.shared.beginBackgroundTask(withName: "offline-backup")
            Task {
                await offlineBackup.flush()
                UIApplication.shared.endBackgroundTask(token)
            }
            if downloadsInitialized {
                downloads.appDidEnterBackground()
            }
            didEnterBackground()
        }
    }

    /// Changes the in-app language (nil follows the system) and rebuilds the UI in it.
    func setLanguage(_ code: String?) {
        LanguageBundle.override = code
        homeFeed = HomeFeedModel()
        languageRevision += 1
    }

    private func syncLocalMusicOnWake() async {
        let hasFolder = settings.isLocalMusicFolderLinked
        let hasMedia = settings.localMusicMediaLibraryEnabled && LocalMediaLibrarySync.shared.permission == .authorized
        guard hasFolder || hasMedia else { return }
        await DownloadsContext.shared(for: self).syncLocalMusic(force: false, notifyWhenEmpty: false)
    }

    // MARK: - Links

    /// A URL opened into the app (`onOpenURL`, a Universal Link, the Share Extension).
    func open(_ url: URL) {
        // A cold launch can hand the app its first link before the UI's task has started it, and
        // the queue the link plays or opens on is only there once it has. Idempotent.
        start()
        guard let link = DeepLink.parse(url) else { return }
        handle(link)
    }

    func handle(_ link: DeepLink) {
        let repository = self.repository
        router.handle(link, player: player) { videoId in
            try? await repository.trackLinks(videoId: videoId)
        }
    }

    // MARK: - Files and shares behind rows

    private func savedFile(for song: Song) -> SavedAudioFile? {
        let library = downloadLibrary
        guard let url = library.savedFileURL(for: song.videoId) else { return nil }
        let record = library.records[song.videoId]
        let isYouTube = record.map { $0.origin == .download && url.pathExtension.lowercased() == "m4a" && ($0.downloadFormat?.hasPrefix("AAC") ?? true) } ?? false
        return SavedAudioFile(url: url, isYouTubeOrigin: isYouTube)
    }

    private func networkSource(for song: Song) -> (any AudioRangeDataSource)? {
        if SmbConfig.isSmbId(song.videoId), let stream = song.localUri, SmbConfig.isSmbUrl(stream), settings.isSMBConfigured {
            let credentials = SmbCredentials(host: settings.smbHost, share: settings.smbShare, basePath: settings.smbBasePath,
                                             username: settings.smbUsername, password: settings.smbPassword)
            let client = SmbClient(credentials: credentials, pool: smbPool(for: credentials))
            let source = SmbAudioSource(streamURL: stream, client: client)
            return NetworkShareAudioSource(contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        if WebDavConfig.isWebDavId(song.videoId), let file = WebDavConfig.fileUrlOf(song.videoId), settings.isWebDAVConfigured {
            let credentials = WebDavCredentials(url: settings.webdavUrl, username: settings.webdavUsername, password: settings.webdavPassword)
            let source = WebDavAudioSource(fileURL: file, client: WebDavClient(), credentials: credentials)
            return NetworkShareAudioSource(contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        return nil
    }

    @ObservationIgnored private var smbPools: [SmbCredentials: SmbConnectionPool] = [:]
    /// What dials a share; tests stand in a share held in memory. Set before the first read.
    @ObservationIgnored var smbSessionFactory: any SmbSessionFactory = AmSmbSessionFactory()

    /// One pooled SMB session per credentials set, as NetworkLibrary expects.
    func smbPool(for credentials: SmbCredentials) -> SmbConnectionPool {
        if let pool = smbPools[credentials] { return pool }
        let pool = SmbConnectionPool(credentials: credentials, factory: smbSessionFactory)
        smbPools[credentials] = pool
        return pool
    }

    // MARK: - Versions

    /// The music video for a song, or the song for a music video (InnerTube's resolveAudio /
    /// resolveVideo with Sources' track matcher).
    private func otherVersion(of song: Song) async -> Song? {
        if song.isVideo {
            let audio = await repository.resolveAudio(for: song, using: TrackMatcherVersions())
            return audio.videoId == song.videoId ? nil : audio
        }
        return await repository.resolveVideo(for: song, using: TrackMatcherVersions())
    }

    /// The Dolby Atmos switch, readable from the stream factory's background closures.
    nonisolated static let atmosSetting = AtomicFlag(true)
    /// Whether YouTube Premium audio is enabled while signed in, readable off the main actor.
    nonisolated static let premiumAudioSetting = AtomicFlag(false)
    /// Preferred YouTube audio codec (`auto`, `opus`, or `aac`), readable off the main actor.
    nonisolated static let youtubeCodecSetting = LockedValue<YouTubeAudioCodec>(.auto)
}

/// A Bool readable from any thread.
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) { stored = value }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A value readable and writable from any thread.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// NetworkLibrary's SMB and WebDAV byte sources behind AudioCache's protocol ("the app adapts in
/// one line" — NetworkLibrary report): the module can't import AudioCache, so the shapes meet here.
struct NetworkShareAudioSource: AudioRangeDataSource {
    let contentInfoProvider: @Sendable () async throws -> RemoteContentInfo
    let reader: @Sendable (Range<Int64>) async throws -> Data

    init(contentInfo: @escaping @Sendable () async throws -> RemoteContentInfo, read: @escaping @Sendable (Range<Int64>) async throws -> Data) {
        contentInfoProvider = contentInfo
        reader = read
    }

    func contentInfo() async throws -> AudioContentInfo {
        let info = try await contentInfoProvider()
        return AudioContentInfo(contentLength: info.contentLength, mimeType: info.mimeType ?? RemoteMimeTypes.mimeType(forExtension: info.fileExtension))
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        try await reader(range)
    }
}

/// Sources' track matcher as InnerTube's version matcher (song ↔ music video).
struct TrackMatcherVersions: SongVersionMatching {
    func searchQueries(for song: Song) -> [String] {
        TrackMatcher.queries(TrackMatcher.targetOf(song))
    }

    func bestMatch(among candidates: [Song], for song: Song) -> Song? {
        TrackMatcher.best(candidates, TrackMatcher.targetOf(song))
    }

    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? {
        TrackMatcher.bestOfficialAudioForVideo(candidates, TrackMatcher.targetOf(song))
    }
}

extension LyricsPreferences {
    /// The listener's lyric settings as the Lyrics module reads them.
    @MainActor
    init(settings: AppSettings) {
        // Core and Lyrics each declare `LyricsSource` with the same raw values (Android's enum
        // names); settings hold Core's, the repository takes its own.
        self.init(
            syncedLyricsEnabled: settings.syncedLyrics,
            enabledSources: Set(settings.lyricsSources.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) }),
            sourceOrder: settings.lyricsSourceOrder.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) },
            prioritizeSyllableSync: settings.prioritizeSyllableSync,
            offsetMs: settings.lyricsOffsetMs,
            translationLanguage: settings.translationLanguage,
            blurUnfocusedLines: settings.lyricsBlur
        )
    }
}
