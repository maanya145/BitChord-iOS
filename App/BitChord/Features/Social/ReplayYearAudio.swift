// Dual-deck AVPlayer clip controller that crossfades Best-Part audio previews across Replay year cards.

import AudioCache
import AVFoundation
import BitChordCore
import Foundation
import OSLog
import StreamResolution

private let replayAudioLog = Logger(subsystem: "com.music.bitchord", category: "ReplayYearAudio")

/// Plays short, crossfaded Best-Part audio previews for each story card without touching the
/// listener's main queue, listening stats, or Now Playing metadata.
@MainActor
final class ReplayYearClipPlayer {
    struct Clip {
        let key: String
        let song: Song
        let startMs: Int64
    }

    private final class Deck {
        let player: AVPlayer
        var key: String?
        var loadTask: Task<Void, Never>?
        var fadeTask: Task<Void, Never>?
        var isPlaying = false

        init() {
            let p = AVPlayer()
            p.automaticallyWaitsToMinimizeStalling = false
            p.volume = 0
            self.player = p
        }
    }

    private static let fadeInDuration: Duration = .milliseconds(500)
    private static let fadeOutDuration: Duration = .milliseconds(420)
    private static let muteFadeDuration: Duration = .milliseconds(200)
    private static let stepInterval: Duration = .milliseconds(16)
    private static let mutedStorageKey = "replay_year_muted"

    private let app: AppModel
    private let decks = [Deck(), Deck()]
    private var liveIndex = 0
    private var held = false
    private var released = false

    var muted: Bool {
        didSet {
            UserDefaults.standard.set(muted, forKey: Self.mutedStorageKey)
            let deck = decks[liveIndex]
            if deck.key != nil {
                fade(deck: deck, to: muted ? 0 : 1, duration: Self.muteFadeDuration)
            }
        }
    }

    init(app: AppModel) {
        self.app = app
        self.muted = UserDefaults.standard.bool(forKey: Self.mutedStorageKey)
    }

    func clip(for song: Song?, startMs: Int64) -> Clip? {
        guard let song else { return nil }
        let id = song.videoId
        let hasLocal = PlaybackSourceFactory.localFileURL(of: song) != nil
            || app.player.sources.savedFile(song) != nil
        if !hasLocal && !BestPartStore.isYouTubeVideoID(id) {
            return nil
        }
        return Clip(key: "\(id)@\(startMs)", song: song, startMs: startMs)
    }

    /// Preloads `clip` on the waiting deck so advancing cards enters directly on the hook.
    func prime(_ clip: Clip?) {
        guard !released, let clip else { return }
        let liveDeck = decks[liveIndex]
        if liveDeck.key == clip.key { return }
        let waiting = decks[1 - liveIndex]
        if waiting.key == clip.key { return }

        let oldFade = waiting.fadeTask
        waiting.loadTask?.cancel()
        waiting.loadTask = Task { [weak self, weak waiting] in
            await oldFade?.value
            guard let self, let waiting, !Task.isCancelled, !self.released else { return }
            if self.decks[self.liveIndex] !== waiting && waiting.key != clip.key {
                _ = await self.prepare(deck: waiting, clip: clip)
            }
        }
    }

    /// Crossfades out the current deck and fades in `clip`.
    func play(_ clip: Clip?) {
        guard !released else { return }
        let current = decks[liveIndex]
        if let clip, current.key == clip.key {
            if !held {
                current.player.play()
                current.isPlaying = true
            }
            return
        }

        stop(deck: current, duration: Self.fadeOutDuration)
        guard let clip else { return }

        let nextIndex = 1 - liveIndex
        let next = decks[nextIndex]
        liveIndex = nextIndex

        if next.key == clip.key, next.player.currentItem != nil {
            next.loadTask?.cancel()
            next.player.volume = 0
            if !held {
                next.player.play()
                next.isPlaying = true
            }
            fade(deck: next, to: muted ? 0 : 1, duration: Self.fadeInDuration)
        } else {
            next.loadTask?.cancel()
            next.player.volume = 0
            next.key = nil
            next.loadTask = Task { [weak self, weak next] in
                guard let self, let next, !Task.isCancelled, !self.released else { return }
                guard await self.prepare(deck: next, clip: clip),
                      !Task.isCancelled, !self.released, self.decks[self.liveIndex] === next else { return }
                if !self.held {
                    next.player.play()
                    next.isPlaying = true
                }
                self.fade(deck: next, to: self.muted ? 0 : 1, duration: Self.fadeInDuration)
            }
        }
    }

    func hold(_ holding: Bool) {
        guard !released, held != holding else { return }
        held = holding
        let liveDeck = decks[liveIndex]
        guard liveDeck.key != nil, liveDeck.player.currentItem != nil else { return }
        if holding {
            liveDeck.player.pause()
            liveDeck.isPlaying = false
        } else {
            liveDeck.player.play()
            liveDeck.isPlaying = true
        }
    }

    /// Fades out any audible audio cleanly and tears down both decks when closing stories.
    func release() {
        guard !released else { return }
        released = true
        for deck in decks {
            deck.loadTask?.cancel()
            deck.fadeTask?.cancel()
            let player = deck.player
            if !deck.isPlaying || player.volume <= 0.01 {
                player.pause()
                player.replaceCurrentItem(with: nil)
                deck.key = nil
                deck.isPlaying = false
            } else {
                Task { @MainActor in
                    await Self.rampVolume(player: player, to: 0, duration: Self.fadeOutDuration)
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                }
                deck.key = nil
                deck.isPlaying = false
            }
        }
    }

    // MARK: - Helpers

    private func prepare(deck: Deck, clip: Clip) async -> Bool {
        deck.key = nil
        do {
            guard let asset = try await makeAsset(for: clip.song) else { return false }
            try Task.checkCancellation()
            let item = AVPlayerItem(asset: asset)
            let seekTime = CMTime(seconds: Double(max(0, clip.startMs)) / 1_000.0, preferredTimescale: 1_000)
            deck.fadeTask?.cancel()
            deck.player.pause()
            deck.player.volume = 0
            deck.player.replaceCurrentItem(with: item)
            let finished = await deck.player.seek(
                to: seekTime,
                toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 1_000),
                toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 1_000)
            )
            guard finished, !Task.isCancelled, !released else { return false }
            deck.key = clip.key
            return true
        } catch is CancellationError {
            return false
        } catch {
            replayAudioLog.debug("Could not prepare clip for \(clip.song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func makeAsset(for song: Song) async throws -> AVAsset? {
        if let local = PlaybackSourceFactory.localFileURL(of: song) {
            return AVURLAsset(url: local)
        }
        if let saved = app.player.sources.savedFile(song) {
            if saved.isYouTubeOrigin, let cache = app.audioCache {
                let key = AudioCacheKey.youtube(videoId: song.videoId, rendition: "download")
                let file = FileAudioSource(url: saved.url, mimeType: "audio/mp4", requiresYouTubeDurationFix: true)
                return cache.makeAsset(for: key, source: file)
            }
            return AVURLAsset(url: saved.url)
        }
        let resolved = try await app.streamResolver.resolveForDownload(song.videoId, maxKbps: 128, requireM4a: true)
        if let session = try AddonProxyStore.network.session(for: nil) {
            guard let cache = app.audioCache else { throw AddonProxy.Failure.unsupportedStream }
            let key = AudioCacheKey.youtube(videoId: song.videoId, rendition: "replay-\(resolved.itag)")
            let stream = ResolvedStream(url: resolved.url, origin: .youtube, mimeType: resolved.mimeType,
                                        headers: resolved.mediaHeaders, contentLength: resolved.contentLength)
            return cache.makeAsset(for: key, stream: stream, session: session)
        }
        let options: [String: Any]? = resolved.mediaHeaders.isEmpty
            ? nil
            : ["AVURLAssetHTTPHeaderFieldsKey": resolved.mediaHeaders]
        return AVURLAsset(url: resolved.url, options: options)
    }

    private func stop(deck: Deck, duration: Duration) {
        deck.loadTask?.cancel()
        deck.fadeTask?.cancel()
        guard deck.key != nil || deck.player.currentItem != nil else { return }
        let player = deck.player
        deck.key = nil
        deck.isPlaying = false
        deck.fadeTask = Task { @MainActor in
            await Self.rampVolume(player: player, to: 0, duration: duration)
            guard !Task.isCancelled else { return }
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private func fade(deck: Deck, to target: Float, duration: Duration) {
        deck.fadeTask?.cancel()
        let player = deck.player
        deck.fadeTask = Task { @MainActor in
            await Self.rampVolume(player: player, to: target, duration: duration)
        }
    }

    private static func rampVolume(player: AVPlayer, to target: Float, duration: Duration) async {
        let from = player.volume
        let totalMs = Double(duration.components.seconds) * 1_000.0 + Double(duration.components.attoseconds) / 1e15
        let steps = max(1, Int((totalMs / 16.0).rounded()))
        for step in 1...steps {
            do {
                try await Task.sleep(for: stepInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let t = Float(step) / Float(steps)
            let eased = target > from ? sqrt(t) : (t * t)
            player.volume = from + (target - from) * eased
        }
        player.volume = target
    }
}
