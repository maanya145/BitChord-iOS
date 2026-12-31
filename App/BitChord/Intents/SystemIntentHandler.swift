import BitChordCore
import Foundation
import Playback
import WidgetKit

/// The app's side of ``SystemIntentHandling``: the widget buttons and "play X", run against the
/// player. Registered by its Objective-C name so the Shared intents can find it without the widget
/// (which compiles the same intents) needing to know the app's types.
@objc(BitChordSystemIntentHandler)
final class SystemIntentHandler: NSObject, SystemIntentHandling, SystemControlHandling {
    @MainActor
    static func openSearch() throws {
        var components = URLComponents()
        components.scheme = SharedConstants.urlScheme
        components.host = "search"
        guard let url = components.url, let model = SystemAppAccess.model() else { throw CocoaError(.featureUnsupported) }
        model.open(url)
    }

    @MainActor
    static func setSleepTimer(enabled: Bool) throws {
        guard let player = SystemAppAccess.model()?.player else { throw CocoaError(.featureUnsupported) }
        if enabled {
            // A delayed request must not reset a timer already chosen in the player.
            if player.sleepTimer == nil { player.startSleepTimer(minutes: 30) }
        } else {
            player.cancelSleepTimer()
        }
        if #available(iOS 18.0, *) { PlayerControlState.publishTimer(of: player) }
    }

    @MainActor
    static func perform(_ action: WidgetTransportAction) async {
        guard let model = SystemAppAccess.model() else { return }
        WidgetTransport.perform(action, player: model.player)
    }

    @MainActor
    static func seek(toFraction fraction: Double) async {
        guard let model = SystemAppAccess.model() else { return }
        WidgetTransport.seek(toFraction: fraction, player: model.player)
    }

    @MainActor
    static func play(request: String?) async -> SystemPlayOutcome {
        guard let model = SystemAppAccess.model() else { return .unavailable }
        return await VoicePlayback.play(request: request, player: model.player, router: model.router, search: VoicePlayback.searchSongs(model.repository))
    }
}

/// Control Center reads the requested playback state even while the stream is buffering.
@available(iOS 18.0, *)
@MainActor
extension PlayerControlState {
    static func publishPlayback(_ playing: Bool) {
        guard let defaults = NowPlayingSnapshot.sharedDefaults, defaults.bool(forKey: playback.rawValue) != playing else { return }
        defaults.set(playing, forKey: playback.rawValue)
        ControlCenter.shared.reloadControls(ofKind: playback.rawValue)
    }

    static func publishTimer(of player: PlayerController) {
        guard let defaults = NowPlayingSnapshot.sharedDefaults else { return }
        // The engine's monotonic deadline is local to the app process. Only the
        // control's display uses a wall-clock date. End-of-track has no deadline.
        let end = player.sleepTimer.map { timer in
            timer.afterTrack ? Date.distantFuture : Date(timeIntervalSinceNow: player.sleepTimerRemaining ?? 0)
        }
        let previous = defaults.object(forKey: sleepTimer.rawValue) as? Date
        if let end, let previous, abs(end.timeIntervalSince(previous)) < 1 { return }
        guard end != previous else { return }
        defaults.set(end, forKey: sleepTimer.rawValue)
        ControlCenter.shared.reloadControls(ofKind: sleepTimer.rawValue)
    }
}

/// What a widget button does (MediaWidgetActions.execute).
@MainActor
enum WidgetTransport {
    static func perform(
        _ action: WidgetTransportAction,
        player: PlayerController,
        defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults,
        reloadWidgets: Bool = true
    ) {
        // No live or restored queue means the buttons have nothing to control.
        guard player.currentSong != nil else { return }
        switch action {
        case .togglePlayPause:
            // Follows playWhenReady, like the glyph: a tap during a stream's resolve pauses it.
            _ = player.handleRemoteCommand(.togglePlayPause)
            if #available(iOS 18.0, *), reloadWidgets { PlayerControlState.publishPlayback(player.playWhenReady) }
        case .next:
            // Skipping while paused leaves you paused, here as everywhere else.
            _ = player.handleRemoteCommand(.nextTrack)
        case .previous:
            _ = player.handleRemoteCommand(.previousTrack)
        case .like:
            // Optimistic, with the YouTube write behind it; the snapshot observer republishes.
            _ = player.toggleLike()
        case .shuffle:
            player.toggleShuffle()
            publishQueueShape(of: player, to: defaults, reload: reloadWidgets)
        }
    }

    /// Seeks the active track to `fraction` (`0...1`) and updates the widget snapshot immediately.
    static func seek(
        toFraction fraction: Double,
        player: PlayerController,
        defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults,
        reloadWidgets: Bool = true
    ) {
        guard player.currentSong != nil else { return }
        let clamped = min(1, max(0, fraction))
        let duration = max(player.duration, 0)
        guard duration > 0 else { return }
        let targetSeconds = clamped * duration
        player.seek(to: targetSeconds)
        if var snapshot = NowPlayingSnapshot.load(from: defaults) {
            snapshot.positionMs = Int64(targetSeconds * 1_000)
            snapshot.durationMs = Int64(duration * 1_000)
            snapshot.updatedAt = Date()
            snapshot.save(to: defaults)
        }
        if reloadWidgets { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Shuffle changes the widget's face (the 4×1's Shuffle, and which ends of the queue are
    /// dimmed). WidgetSnapshotObserver picks that up on its next main-actor turn, but the widget
    /// redraws as soon as the intent returns, so the snapshot is written here synchronously too.
    static func publishQueueShape(of player: PlayerController, to defaults: UserDefaults?, reload: Bool) {
        guard var snapshot = NowPlayingSnapshot.load(from: defaults) else { return }
        snapshot.shuffleEnabled = player.shuffleEnabled
        snapshot.hasNext = player.hasNext
        snapshot.hasPrevious = player.hasPrevious
        snapshot.save(to: defaults)
        if reload { WidgetCenter.shared.reloadAllTimelines() }
    }
}
