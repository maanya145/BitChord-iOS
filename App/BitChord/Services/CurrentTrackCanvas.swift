import AVFoundation
import BitChordCore
import Canvas
import Downloads
import Foundation
import MediaPlayer
import Observation
import UIKit
import Playback

/// The lock-screen animated cover: the playing track's Canvas clip, resolved here and handed to
/// the engine for `MPMediaItemAnimatedArtwork`. Follows the player from `start()`
/// like ``CurrentTrackLyrics`` does, and deliberately not the player screen — the lock screen is
/// where the motion shows, whether or not Now Playing is open.
///
/// iOS-only on purpose: Android's engine publishes no animated artwork, so there is no port to
/// mirror. iOS 26+ takes it (`NowPlayingInfoBuilder` gates the publish); below that the still
/// cover stays as it always was and nothing here is even asked for.
///
/// Diagnostic only: one test on a device shows which link in the chain broke.
@MainActor
@Observable
final class LockArtDiagnostic {
    var decision = "idle"
}

@MainActor
final class CurrentTrackCanvas {
    let saved = CanvasDownloads()
    /// The last decision, for the nerd-stats overlay.
    let diagnostic = LockArtDiagnostic()
    /// Publishes to the engine: `app.player.engine.nowPlayingAnimatedArtworks`.
    private let publish: @MainActor ([NowPlayingAnimatedArtwork]) -> Void
    private let lookup: PlayerCanvasLookup
    private let cache: CanvasClipCache
    /// Downloads go through the app's HTTP session; tests stub it.
    private let session: URLSession
    /// Reads the clip's real pixel size off the asset (never from the URL), injectable so tests
    /// answer without decoding a video.
    private let videoSize: @Sendable (URL) async -> CGSize?
    /// Why the 3:4 tall clip is not wanted here, nil when it is (an iPhone whose system lists
    /// the 3x4 key): it is only fetched when it has somewhere to go. Injectable for tests.
    private let tallSkip: @MainActor () -> String?

    /// What the resolution belongs to: the track and the policy inputs. A change drops the clip
    /// at once, before the new lookup even starts.
    struct Key: Equatable {
        /// The engine's item, not only the song: a rendition swap (a quality upgrade) or the same
        /// song in another queue slot is a new item, and the engine drops the clip on every item
        /// change, so the resolver has to run again for it.
        var itemID: String?
        var videoId: String?
        /// Whether the album is known yet: it often lands a beat after the track opens, and a
        /// lookup run without it is only a provisional miss in CanvasRepository, retried once
        /// asked again with the album (as the player screen's canvas key does).
        var hasAlbum: Bool
        var allowed: Bool
        var spotifyFirst: Bool
        var spotifyDisabled: Bool = false
        var offline: CanvasArtwork?
    }

    /// The key for what one turn of policy and track state asks about, as the tracker reads it.
    static func key(itemID: String? = nil, song: Song?, allowed: Bool, spotifyFirst: Bool, spotifyDisabled: Bool = false,
                    offline: CanvasArtwork? = nil) -> Key {
        Key(itemID: itemID, videoId: song?.videoId, hasAlbum: song?.albumName?.isEmpty == false,
            allowed: allowed, spotifyFirst: spotifyFirst, spotifyDisabled: spotifyDisabled, offline: offline)
    }

    private var tracker: ChangeTracker?
    private var networkTask: Task<Void, Never>?
    private var wanted: Key?
    private var loader: Task<Void, Never>?


    init(
        lookup: PlayerCanvasLookup,
        cache: CanvasClipCache,
        session: URLSession = BitChordHTTP.session,
        videoSize: @escaping @Sendable (URL) async -> CGSize? = CurrentTrackCanvas.assetSize,
        tallSkip: @escaping @MainActor () -> String? = CurrentTrackCanvas.systemTallSkip,
        publish: @escaping @MainActor ([NowPlayingAnimatedArtwork]) -> Void
    ) {
        self.lookup = lookup
        self.cache = cache
        self.session = session
        self.videoSize = videoSize
        self.tallSkip = tallSkip
        self.publish = publish
    }

    convenience init(app: AppModel) {
        self.init(
            lookup: app.canvas,
            cache: PlayerCanvasClips.cache
        ) { [weak app] in app?.player.engine.nowPlayingAnimatedArtworks = $0 }
    }

    /// Follows `player` from now on, resolving as the track or the policy changes — through the
    /// settings the canvas switch and Wi-Fi-only rule read, and the network, whose changes are
    /// tracked separately (``NetworkStatusProviding/statusUpdates()``) because the network is
    /// not itself observed.
    func follow(app: AppModel) {
        saved.follow(app)
        tracker?.cancel()
        tracker = ChangeTracker.track({ [weak app, weak self] in
            Self.key(itemID: app?.player.engine.currentItem?.id,
                     song: app?.player.currentSong,
                     allowed: Self.allowed(for: app),
                     spotifyFirst: app?.settings.prioritizeSpotifyCanvas ?? false,
                     spotifyDisabled: app?.settings.disableSpotifyCanvas ?? false,
                     offline: self?.saved.artwork(for: app?.player.currentSong))
        }) { [weak self, weak app] key in
            guard let self, let app else { return }
            // Re-keyed here, in the same turn as the change, not in the task below: a resolve
            // still in flight for the last track must stop counting as wanted before it can
            // land its clip on this one.
            self.rekey(key)
            Task { [weak self] in await self?.apply(from: app) }
        }
        // The network is not an observable AppModel member, so a metered flip re-applies here.
        // A flutter of statuses resolves a burst of tasks; each is idempotent, and the loader's
        // tag check keeps only the newest one's answer.
        networkTask?.cancel()
        let network = app.network
        networkTask = Task { [weak self, weak app] in
            for await _ in network.statusUpdates() {
                guard let app else { return }
                Task { [weak self] in await self?.apply(from: app) }
            }
        }
    }

    func stopFollowing() {
        saved.stop()
        tracker?.cancel()
        tracker = nil
        networkTask?.cancel()
        networkTask = nil
    }

    // MARK: - Resolving

    /// Re-resolves for what is playing now. Called when the tracked key changes or the network
    /// status does; idempotent across repeats of the same key.
    func apply(from app: AppModel) async {
        let song = app.player.currentSong
        let allowed = Self.allowed(for: app)
        await update(itemID: app.player.engine.currentItem?.id, song: song, allowed: allowed,
                     spotifyFirst: app.settings.prioritizeSpotifyCanvas, spotifyDisabled: app.settings.disableSpotifyCanvas,
                     offline: saved.artwork(for: song))
    }

    /// Makes `key` the wanted one; on a change, drops the in-flight resolve and the last clip.
    private func rekey(_ key: Key) {
        guard key != wanted else { return }
        wanted = key
        loader?.cancel()
        loader = nil
        // First act, before anything is looked up again: the last track's clip must not stand
        // in for this one's while the lookup runs.
        publish([])
    }

    /// What one turn of policy and track state resolves to. Test entry point.
    func update(itemID: String? = nil, song: Song?, allowed: Bool, spotifyFirst: Bool, spotifyDisabled: Bool = false,
                offline: CanvasArtwork? = nil) async {
        let key = Self.key(itemID: itemID, song: song, allowed: allowed,
                           spotifyFirst: spotifyFirst, spotifyDisabled: spotifyDisabled, offline: offline)
        rekey(key)
        // A saved clip requires neither the catalogue nor a network connection.
        guard let song else { diagnostic.decision = "no song"; return }
        guard offline != nil || allowed else { diagnostic.decision = "skipped: canvas off or network unavailable"; return }
        guard offline != nil || song.localUri == nil else { diagnostic.decision = "skipped: a local file"; return }
        // Nor below iOS 26, where the system takes no animated artwork at all: resolving here
        // would only spend downloads the dictionary has nowhere to put.
        guard #available(iOS 26.0, *) else { diagnostic.decision = "skipped: iOS below 26"; return }
        diagnostic.decision = "looking up a clip"
        loader?.cancel()
        let tag = key
        let loader = Task { [weak self] in
            guard let self else { return }
            await self.resolve(song, spotifyFirst: spotifyFirst, for: tag)
        }
        self.loader = loader
        await loader.value
    }

    private func resolve(_ song: Song, spotifyFirst: Bool, for tag: Key) async {
        var canvas = tag.offline
        if canvas == nil { canvas = await lookup.lookUpCanvas(for: song, spotifyFirst: spotifyFirst) }
        guard stillWanted(tag) else { return }
        guard let canvas else { diagnostic.decision = "no clip for this track"; return }

        var main: NowPlayingAnimatedArtwork?
        var mainNote = "no 1x1 clip"
        var uncroppedPortraitCandidate = false

        let primarySquareSource: CanvasArtwork? = canvas.source == .spotify ? canvas.companionArtwork : canvas
        if let primarySquareSource {
            let (candidate, note) = await localClip(primarySquareSource, song: song, for: tag)
            guard stillWanted(tag) else { return }
            if let candidate, Self.isLockScreenSupportedAspect(candidate.pixels) {
                main = candidate
                mainNote = note
            } else if candidate != nil {
                uncroppedPortraitCandidate = true
                mainNote = "\(note) (9:16 cropped for 3x4)"
            } else {
                mainNote = note
            }
        }

        // The main clip goes out at once, not behind the tall one's download or crop.
        var published = main != nil
        if let main { publish([main]) }
        // Ready before the player is next opened, so the sheet rises with the clip's own frame.
        await PlayerCanvasPosters.load(for: canvas)
        guard stillWanted(tag) else { return }
        if let companion = canvas.companionArtwork {
            await PlayerCanvasPosters.load(for: companion)
        }
        guard stillWanted(tag) else { return }

        // The 3:4 rendition beside it, for the iPhone's full-screen lock screen, under the same
        // switch and Wi-Fi rule the gate above already applied.
        var tallNote = "no tall clip"
        if let skip = tallSkip() {
            tallNote = skip
        } else if canvas.source == .spotify {
            let (tall, note) = await croppedTallClip(canvas, song: song, for: tag)
            guard stillWanted(tag) else { return }
            if let tall {
                tallNote = note
                publish([main, tall].compactMap { $0 })
                published = true
            } else if let fallbackTallUrl = canvas.companionArtwork?.tallUrl {
                let (fallbackTall, fallbackNote) = await localClip(CanvasArtwork(url: fallbackTallUrl), song: song, for: tag)
                guard stillWanted(tag) else { return }
                tallNote = fallbackNote
                if let fallbackTall {
                    publish([main, fallbackTall].compactMap { $0 })
                    published = true
                }
            } else {
                tallNote = note
            }
        } else if let tallUrl = canvas.tallUrl {
            let (tall, note) = await localClip(CanvasArtwork(url: tallUrl), song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                publish([main, tall].compactMap { $0 })
                published = true
            }
        } else if uncroppedPortraitCandidate {
            let (tall, note) = await croppedTallClip(canvas, song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                publish([main, tall].compactMap { $0 })
                published = true
            }
        } else if let companionSpotify = canvas.companionArtwork, companionSpotify.source == .spotify {
            let (tall, note) = await croppedTallClip(companionSpotify, song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                publish([main, tall].compactMap { $0 })
                published = true
            }
        }
        diagnostic.decision = "clip \(mainNote) · 3x4: \(tallNote)"
            + (published ? " · handed to the engine" : ": skipped")
    }

    private func croppedTallClip(
        _ canvas: CanvasArtwork, song: Song, for tag: Key
    ) async -> (NowPlayingAnimatedArtwork?, String) {
        let host = URL(string: canvas.url)?.host ?? "?"
        guard let croppedURL = await cache.fetchTallCroppedClip(for: canvas, session: session) else {
            return (nil, "from \(host) could not crop to 3:4")
        }
        guard let size = await videoSize(croppedURL), size.width > 0, size.height > 0 else {
            return (nil, "cropped \(host) has no readable video size")
        }
        let artwork = NowPlayingAnimatedArtwork(
            fileURL: croppedURL,
            pixels: size,
            artworkID: Self.artworkID(for: croppedURL, still: song.thumbnailUrl),
            itemID: tag.itemID
        )
        return (artwork, "\(Int(size.width))x\(Int(size.height)) (3:4 crop) from \(host)")
    }

    private static func isLockScreenSupportedAspect(_ pixels: CGSize) -> Bool {
        guard pixels.width > 0, pixels.height > 0 else { return false }
        let aspect = pixels.width / pixels.height
        return abs(aspect - 1) <= 0.1 || abs(aspect - 0.75) <= 0.075
    }

    /// One clip as a local file with its real pixel size, or nil and the step that failed.
    private func localClip(
        _ canvas: CanvasArtwork, song: Song, for tag: Key
    ) async -> (NowPlayingAnimatedArtwork?, String) {
        let host = URL(string: canvas.url)?.host ?? "?"
        // The local file under the system's rule: progressive MP4s download once to
        // CanvasClipCache and loop from disk; Apple's HLS is joined into one local MP4 there.
        guard let url = await cache.fetchLocalClip(for: canvas, session: session) else {
            return (nil, canvas.isHLS ? "HLS from \(host) could not be joined into a file" : "from \(host) did not download")
        }
        // A size that answers non-positively (corrupt video, audio-only) is as good as none:
        // no key can be chosen from it.
        guard let size = await videoSize(url), size.width > 0, size.height > 0 else {
            return (nil, "from \(host) has no readable video size")
        }
        let artwork = NowPlayingAnimatedArtwork(
            fileURL: url,
            pixels: size,
            artworkID: Self.artworkID(for: url, still: song.thumbnailUrl),
            itemID: tag.itemID
        )
        return (artwork, "\(Int(size.width))x\(Int(size.height)) from \(host)")
    }

    /// Still this key's turn, in the loader: a change of track, policy or network cancels and
    /// re-keys, and a stale resolution never lands.
    private func stillWanted(_ tag: Key) -> Bool {
        wanted == tag && !Task.isCancelled
    }

    /// The clip's identity together with its preview, per the system's rule that artworkID
    /// changes whenever either changes: the cache file name is itself a hash of the clip URL,
    /// which also names the preview (the clip's first frame); the cover URL stands for the still
    /// a square clip falls back to. "frame0" retires ids whose preview was the still cover, so
    /// the system drops the square previews it holds under them.
    static func artworkID(for clipFile: URL, still cover: String?) -> String {
        let clip = clipFile.deletingPathExtension().lastPathComponent
        return "\(clip)/frame0/\(cover ?? "none")"
    }

    /// The tall clip is for iPhone only (by design: iPad lists 1x1 alone, and Apple lays
    /// out the lock screen), and only where the system lists the 3x4 key. Nil when it is wanted,
    /// else why not, for the nerd-stats line.
    static func tallSkip(isPhone: Bool, offers3x4: Bool) -> String? {
        if !isPhone { return "iPad" }
        if !offers3x4 { return "not offered" }
        return nil
    }

    static func systemTallSkip() -> String? {
        guard #available(iOS 26.0, *) else { return "not offered" }
        return tallSkip(
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            offers3x4: MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork))
    }

    private static func allowed(for app: AppModel?) -> Bool {
        guard let app else { return false }
        return app.network.status.isOnline && CanvasPolicy.isAllowed(
            animatedCanvas: app.settings.animatedCanvas,
            canvasOverCellular: app.settings.canvasOverCellular,
            network: app.network.status)
    }

    /// The real pixel size of the video at `url`, from the asset's own track — width, height and
    /// any rotation note it carries — never guessed from the URL. Nil when it reads as no video.
    @Sendable nonisolated static func assetSize(of url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform),
              size.width > 0, size.height > 0 else { return nil }
        let applied = CGRect(origin: .zero, size: size).applying(transform).size
        return CGSize(width: abs(applied.width), height: abs(applied.height))
    }
}

// MARK: - Offline Canvas

/// Serial, best-effort artwork downloads. Audio has already committed before a job is queued.
@MainActor
@Observable
final class CanvasDownloads {
    private struct Policy: Equatable {
        let enabled: Bool
        let allowed: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool

        @MainActor init(_ app: AppModel) {
            let settings = app.settings
            let network = app.network.status
            enabled = settings.downloadCanvas && settings.animatedCanvas
            allowed = enabled && network.isOnline && settings.downloadsAllowed(on: network)
                && settings.animatedCanvasAllowed(on: network)
            spotifyFirst = settings.prioritizeSpotifyCanvas
            spotifyDisabled = settings.disableSpotifyCanvas
        }
    }

    private struct Selection: Equatable {
        var id: String
        var artwork: CanvasArtwork?
        var playing: Bool
        var album: String?
    }

    private var current: Selection?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    @ObservationIgnored private var pending: [String: Song] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?

    func artwork(for song: Song?) -> CanvasArtwork? {
        guard let song, current?.id == song.videoId else { return nil }
        return current?.artwork
    }

    func follow(_ app: AppModel) {
        stop()
        self.app = app
        app.downloadLibrary.onDownloadSaved = { [weak self] song in self?.enqueue(song) }
        trackers.append(ChangeTracker.track({ [weak app] in app.map { Policy($0) } }) { [weak self] policy in
            guard let self, let policy else { return }
            self.worker?.cancel()
            self.worker = nil
            if !policy.enabled { self.pending.removeAll() }
            if let app = self.app, app.player.playWhenReady, let song = app.player.currentSong {
                self.enqueue(song)
            }
            self.startIfAllowed()
        })
        trackers.append(ChangeTracker.track({ [weak app] () -> Selection? in
            guard let app, let song = app.player.currentSong else { return nil }
            let artwork = Self.localArtwork(app, id: song.videoId)
            return Selection(id: song.videoId, artwork: artwork, playing: app.player.playWhenReady, album: song.albumName)
        }) { [weak self, weak app] selection in
            guard let self else { return }
            let previous = self.current
            self.current = selection
            // Publishing a partial save must not immediately queue the same job again.
            guard let selection, selection.playing, let song = app?.player.currentSong,
                  previous?.playing != true || previous?.id != selection.id || previous?.album != selection.album
                    || selection.artwork == nil else { return }
            self.enqueue(song)
        })
    }

    func stop() {
        trackers.forEach { $0.cancel() }
        trackers.removeAll()
        worker?.cancel()
        worker = nil
        pending.removeAll()
        app?.downloadLibrary.onDownloadSaved = nil
        current = nil
    }

    private static func localArtwork(_ app: AppModel, id: String) -> CanvasArtwork? {
        guard app.settings.animatedCanvas, let files = app.downloadLibrary.canvasFiles(for: id) else { return nil }
        let cover = files.cover.map { CanvasArtwork(url: $0.absoluteString, tallUrl: files.tall?.absoluteString) }
        let spotify = app.settings.disableSpotifyCanvas ? nil : files.spotify.map {
            CanvasArtwork(url: $0.absoluteString, source: .spotify)
        }
        guard var main = app.settings.prioritizeSpotifyCanvas ? spotify ?? cover : cover ?? spotify else { return nil }
        if let other = main.source == .spotify ? cover : spotify {
            main.companion = .init(url: other.url, tallUrl: other.tallUrl, source: other.source)
        }
        return main
    }

    private func enqueue(_ song: Song) {
        guard let app, Policy(app).enabled,
              let record = app.downloadLibrary.records[song.videoId], record.origin == .download else { return }
        var request = song
        if request.albumName?.isEmpty != false { request.albumName = record.albumName }
        pending[record.path] = request
        startIfAllowed()
    }

    private func startIfAllowed() {
        guard worker == nil, !pending.isEmpty, let app, Policy(app).allowed else { return }
        worker = Task(priority: .utility) { [weak self, weak app] in
            guard let self, let app else { return }
            while !Task.isCancelled, let (path, song) = self.pending.first {
                let policy = Policy(app)
                guard policy.allowed else { break }
                if app.downloadLibrary.saved[song.videoId] == path {
                    await self.save(song, path: path, policy: policy, app: app)
                }
                guard !Task.isCancelled else { return }
                if self.pending[path] == song { self.pending[path] = nil }
            }
            if !Task.isCancelled { self.worker = nil }
        }
    }

    /// A missing or invalid rendition shouldn't discard the other clips for this song.
    private func fetch(_ candidate: CanvasArtwork?) async -> URL? {
        do {
            guard !Task.isCancelled, let candidate,
                  candidate.playbackURLs.allSatisfy({ $0.scheme == "https" }),
                  let file = await PlayerCanvasClips.cache.fetchLocalClip(for: candidate) else { return nil }
            guard await CurrentTrackCanvas.assetSize(of: file) != nil else {
                throw URLError(.cannotDecodeContentData)
            }
            return file
        } catch {
            if !Task.isCancelled { DebugLog.w("Canvas", "Skipping an unreadable video", error: error) }
            return nil
        }
    }

    private func save(_ song: Song, path: String, policy: Policy, app: AppModel) async {
        do {
            let saved = app.downloadLibrary.canvasFiles(for: song.videoId)
            if saved?.cover != nil, saved?.tall != nil, policy.spotifyDisabled || saved?.spotify != nil { return }
            guard let artwork = await app.canvas.canvasFor(song, spotifyFirst: policy.spotifyFirst) else { return }
            let square = artwork.squareCoverArtwork
            let vertical = artwork.lyricsBackdropCanvas
            let spotifyClip = vertical.source == .spotify && !policy.spotifyDisabled ? vertical : nil
            // The repository caches catalogue hits. Only fetch if a known rendition is missing.
            guard (saved?.cover == nil && square != nil)
                    || (saved?.tall == nil && square?.tallUrl != nil)
                    || (saved?.spotify == nil && spotifyClip != nil) else { return }
            // Only what is missing: saveCanvas keeps the files it already has.
            let cover = await fetch(saved?.cover == nil ? square : nil)
            let spotify = await fetch(saved?.spotify == nil ? spotifyClip : nil)
            let wantsTall = saved?.tall == nil && (saved?.cover ?? cover) != nil
            let tall = await fetch(wantsTall ? square?.tallUrl.map { CanvasArtwork(url: $0) } : nil)
            try Task.checkCancellation()
            guard Policy(app) == policy, cover != nil || tall != nil || spotify != nil else { return }
            app.downloadLibrary.saveCanvas(for: song.videoId, audioPath: path, cover: cover, tall: tall, spotify: spotify)
        } catch is CancellationError {
            return
        } catch {
            DebugLog.w("Canvas", "Offline artwork unavailable", error: error)
        }
    }
}
