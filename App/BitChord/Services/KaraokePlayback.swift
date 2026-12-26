// Coordinates SCNet look-ahead with the exact asset playing on the current deck.
import AudioCache
import Automix
import Foundation
import Observation
import Playback
import UIKit
import os

extension AppModel {
    @discardableResult
    func startKaraoke(mix: KaraokeMix = KaraokeMix()) -> Bool {
        guard settings.karaokeFeature else { return false }
        if let current = player.karaoke {
            current.mix = mix
            return true
        }
        guard player.karaokeSafety.startFailure == nil,
              let session = KaraokePlayback(player: player, renditions: automixRenditions,
                                           model: karaokeModel, mix: mix) else { return false }
        player.karaoke = session
        session.start()
        return true
    }
}

@MainActor @Observable
final class KaraokePlayback {
    private static let log = Logger(subsystem: "com.music.bitchord", category: "Karaoke")
    private static let step = 7.3
    private weak var player: PlayerController?
    private let renditions: AudioCacheRenditions?
    private let model: KaraokeModel
    private let itemID: String
    private let asset: URL
    private let local: URL?
    private let key: AudioCacheKey?
    private var windows: [Int: KaraokeWindow] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    private(set) var delayMs = 0
    private(set) var ready = false
    var mix: KaraokeMix { didSet { publish() } }

    fileprivate init?(player: PlayerController, renditions: AudioCacheRenditions?,
                      model: KaraokeModel, mix: KaraokeMix) {
        let engine = player.engine
        guard !player.settings.pureAudio, !player.isInParty, !engine.isTransitioning,
              let item = engine.currentItem, let asset = engine.currentAssetURL,
              engine.signalPath == .processed || engine.signalPath == .bitTransparent,
              (engine.stats?.channels ?? 2) == 2, !player.processors.isEmpty else { return nil }
        let key = AudioStreamCache.key(from: asset)
        var file = asset.isFileURL ? asset : nil
        if let song = item.song, key == .youtube(videoId: song.videoId, rendition: "download"),
           let saved = player.sources.savedFile(song), saved.isYouTubeOrigin {
            file = saved.url
        }
        guard file != nil || (key != nil && renditions != nil) else { return nil }
        self.player = player
        self.model = model
        self.renditions = renditions
        self.mix = mix
        self.asset = asset
        self.itemID = item.id
        self.local = file
        self.key = key
    }

    fileprivate func start() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.fail("karaoke_memory") }
        }
        pressure = source
        source.resume()
        // Keep clock compensation responsive even while inference occupies the model actor.
        monitor = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    guard let self, let player, player.karaoke === self else { return }
                    guard player.engine.currentAssetURL == asset, player.engine.currentItem?.id == itemID,
                          !player.settings.pureAudio, (player.stats?.channels ?? 2) == 2 else { return stop() }
                    if KaraokeSafety.hot { return fail("karaoke_hot") }
                    let position = player.engine.position
                    ready = windows.values.contains { $0.start <= position && position < $0.end }
                    let latency = player.processors.reduce(0.0) { max($0, $1.karaoke.latency) }
                    delayMs = Int((latency * 1_000).rounded())
                    let warming = player.isPlaying && ready && delayMs == 0
                    try await Task.sleep(for: .milliseconds(warming ? 25 : 100))
                }
            } catch is CancellationError {
                return
            } catch {
                Self.log.error("Karaoke clock stopped: \(error.localizedDescription)")
                self?.stop()
            }
        }
        task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                await player?.karaokeRelease?.value
                try Task.checkCancellation()
                if let reason = player?.karaokeSafety.startFailure { return fail(reason) }
                do {
                    try await model.prepare()
                    try Task.checkCancellation()
                    // First installation can finish mid-song. Set up pass-through
                    // before inference, separately from the first audible mix.
                    guard let player, player.karaoke === self, player.settings.karaokeFeature,
                          !player.settings.pureAudio, !player.isInParty else { return stop() }
                    player.engine.standbyStereoTap = true
                } catch {
                    if !Task.isCancelled {
                        Self.log.error("Karaoke setup failed: \(error.localizedDescription)")
                        fail("karaoke_setup_failed")
                    }
                    return
                }
                var waitingSince: ContinuousClock.Instant?
                while !Task.isCancelled, let player, player.karaoke === self {
                    let position = player.engine.position
                    guard position.isFinite, position >= 0 else { stop(); return }
                    let index = max(0, Int((position - 0.25) / Self.step))
                    let retained = windows.filter { (index...index + 2).contains($0.key) }
                    if retained.count != windows.count {
                        windows = retained
                        publish()
                    }
                    let duration = player.duration
                    let next = (index...index + 2).first { i in
                        self.windows[i] == nil && (duration <= 0 || Double(i) * Self.step < duration)
                    }
                    if let next {
                        let start = Double(next) * Self.step
                        if let url = await readableFile(start: start, duration: duration) {
                            waitingSince = nil
                            try Task.checkCancellation()
                            if KaraokeSafety.hot { return fail("karaoke_hot") }
                            let eligible = canBenchmark
                            let began = ContinuousClock.now
                            let window = try await model.separate(file: url, from: start)
                            try Task.checkCancellation()
                            guard player.karaoke === self, player.engine.currentAssetURL == asset else { return stop() }
                            if KaraokeSafety.hot { return fail("karaoke_hot") }
                            let safety = player.karaokeSafety
                            guard safety.accepts(window: window, step: Self.step, elapsed: began.duration(to: .now),
                                                 canMeasure: eligible && canBenchmark) else {
                                return fail(safety.tooSlow ? "karaoke_setting_unsupported" : "karaoke_busy")
                            }
                            guard player.engine.position.isFinite else { return stop() }
                            let current = max(0, Int((player.engine.position - 0.25) / Self.step))
                            guard (current...current + 2).contains(next) else { continue }
                            let first = !player.processors.contains { $0.karaoke.targets(self.itemID) }
                            windows[next] = window
                            publish()
                            if first {
                                if player.engine.signalPath != .processed { player.engine.audioProcessingDidChange() }
                                guard player.engine.signalPath == .processed else { return fail("karaoke_not_on_output") }
                            }
                            continue
                        }
                    }
                    if next == index {
                        if let waitingSince {
                            if waitingSince.duration(to: .now) >= .seconds(30) {
                                Self.log.notice("No readable karaoke audio after 30 seconds")
                                return fail("karaoke_failed")
                            }
                        } else { waitingSince = .now }
                    } else { waitingSince = nil }
                    try await Task.sleep(for: .milliseconds(next == nil ? 150 : 500))
                }
            } catch is CancellationError {
                return
            } catch {
                Self.log.error("Karaoke stopped: \(error.localizedDescription)")
                fail("karaoke_failed")
            }
        }
    }

    private var canBenchmark: Bool {
        UIApplication.shared.applicationState == .active &&
            ProcessInfo.processInfo.thermalState == .nominal &&
            !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func fail(_ key: String) {
        guard let player, player.karaoke === self else { return }
        stop()
        player.notice = QueueNotice(message: L10n.tr(key), symbol: "mic.slash")
    }

    /// Never substitute the cheapest Automix copy. Wait for a contiguous prefix when streaming.
    private func readableFile(start: Double, duration: Double) async -> URL? {
        if let local { return local }
        guard let key, let renditions else { return nil }
        let copies = await renditions.refresh(trackID: key.trackID)
        guard let copy = copies.first(where: { $0.key == key.rawValue }) else { return nil }
        if !copy.isComplete {
            guard duration > 0, copy.contentLength > 0,
                  Double(copy.cachedPrefix) / Double(copy.contentLength) * duration >= start + KaraokeModel.segmentSeconds + 1
            else { return nil }
        }
        return copy.fileURL
    }

    private func publish() {
        guard let player, player.karaoke === self else { return }
        let ordered = windows.sorted { $0.key < $1.key }.map(\.value)
        for processor in player.processors {
            let mixer = processor.karaoke
            // During a seek keep the tap and its delay until the new masks arrive.
            if !ordered.isEmpty || mixer.targets(itemID) {
                mixer.publish(item: itemID, windows: ordered, mix: mix, sourceEnd: player.engine.currentSourceEnd)
            }
        }
    }

    func stop() {
        guard let player, player.karaoke === self else { return }
        task?.cancel()
        task = nil
        pressure?.cancel()
        pressure = nil
        monitor?.cancel()
        monitor = nil
        windows.removeAll()
        for processor in player.processors {
            processor.karaoke.publish(item: nil, windows: [], mix: mix)
        }
        player.karaoke = nil
        player.engine.audioProcessingDidChange()
        let discard = player.karaokeSafety.tooSlow
        player.karaokeRelease = Task { [model] in
            if discard { await model.discardWeights() }
            else { await model.release() }
        }
    }
}
