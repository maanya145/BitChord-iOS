import BitChordCore
import Observation
import Playback
import SwiftUI

// Ports the covers' half of an Automix mix (AutoMixVisualState.kt, AutoMixCover.kt): the outgoing
// song's cover stays up past the hand-over, then dissolves into the incoming one's. The incoming
// cover and clip are drawn as on any other song change, underneath, so whatever ends the dissolve
// early leaves the right picture.

/// How much of the outgoing song's artwork shows at each moment of a blend.
enum MixArtDissolve {
    /// Android's `AutoMixArtworkTuning`, in seconds: the wait after the hand-over, the dissolve, and
    /// the least room it is worth starting in.
    static let lag: TimeInterval = 0.6
    static let length: TimeInterval = 2.6
    static let shortest: TimeInterval = 0.8
    /// How long the outgoing song's clip takes to fade back to its cover, ending at the hand-over
    /// (Android's `AUTOMIX_CANVAS_RETIRE_MS`).
    static let clipFade: TimeInterval = 0.7

    /// The dissolve in seconds from the start of the blend, or nil when the hand-over comes too late
    /// to fit one. A short tail takes from the wait first, then from the dissolve.
    ///
    /// ponytail: a blend the engine shortened (a late start) runs this window faster by the same
    /// share; the readout would have to carry its real length to hold it at 2.6 s.
    static func window(of spec: TransitionSpec) -> ClosedRange<TimeInterval>? {
        let swap = spec.handoff * spec.overlap
        let remaining = spec.overlap - swap
        guard remaining >= shortest else { return nil }
        let duration = min(length, remaining)
        let start = swap + min(lag, remaining - duration)
        return start...(start + duration)
    }

    /// The outgoing cover's opacity over the incoming one, once the session has moved on.
    static func coverOpacity(_ blend: BlendReadout) -> Double {
        guard blend.handedOff, let window = window(of: blend.spec) else { return 0 }
        let elapsed = blend.progress * blend.spec.overlap - window.lowerBound
        let progress = min(max(elapsed / (window.upperBound - window.lowerBound), 0), 1)
        // Android's `revealProgress`: a soft start and finish, without losing most of a short
        // dissolve in them.
        let smooth = progress * progress * (3 - 2 * progress)
        return 1 - (smooth + (progress - smooth) * 0.25)
    }

    /// The outgoing clip's opacity over its own cover: gone by the hand-over, which takes the clip
    /// away, so nothing jumps there.
    static func clipOpacity(_ blend: BlendReadout) -> Double {
        guard !blend.handedOff, window(of: blend.spec) != nil else { return 1 }
        let left = (blend.spec.handoff - blend.progress) * blend.spec.overlap
        return min(max(left / clipFade, 0), 1)
    }

    /// The song a mix from `outgoing` to `incoming` is leaving, once `incoming` is the current one.
    /// Read from the queue's own row, whose cover is the one that was on screen.
    static func songLeft(_ outgoing: Song, for incoming: Song, current: Song?, queue: [Song]) -> Song? {
        guard current?.id == incoming.id, outgoing.id != incoming.id else { return nil }
        return queue.first { $0.id == outgoing.id } ?? outgoing
    }
}

extension PlayerController {
    /// The song still fading out of a mix whose hand-over has happened.
    var mixOutgoingSong: Song? {
        guard isSmartMixInProgress, let pair = automix?.pairStatus else { return nil }
        return MixArtDissolve.songLeft(pair.currentSong, for: pair.nextSong, current: currentSong, queue: songs)
    }
}

/// Whether the mix under way has had its dissolve. One for the player and the mini player, so a
/// dissolve cut short on one can't come back on the other.
@MainActor
@Observable
private final class MixArtProgress {
    static let shared = MixArtProgress()
    var isOver = false
}

/// The outgoing song's cover, over the incoming one's, from the hand-over to the end of the
/// dissolve. Empty at any other time, and always with its switch off.
///
/// A pause ends the dissolve for good, as on Android: a paused player shows the song it is on. So
/// does moving the switch while one is running.
struct MixOutgoingCover<Cover: View>: View {
    let setting: KeyPath<AppSettings, Bool>
    @ViewBuilder let cover: (Song) -> Cover

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AppSettings.self) private var settings: AppSettings?

    var body: some View {
        let progress = MixArtProgress.shared
        let runs = settings?[keyPath: setting] == true && player?.playWhenReady == true
        ZStack {
            if runs, !progress.isOver, let song = player?.mixOutgoingSong {
                TimelineView(.animation) { _ in
                    let opacity = player?.blend.map(MixArtDissolve.coverOpacity) ?? 0
                    cover(song)
                        .opacity(opacity)
                        // Done: nothing is left to redraw each frame.
                        .onChange(of: opacity <= 0, initial: true) { _, done in
                            if done { progress.isOver = true }
                        }
                }
                // Up at once: a layout animation at the hand-over would fade it in over the new cover.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: runs) {
            if player?.mixOutgoingSong != nil { progress.isOver = true }
        }
        .onChange(of: player?.isSmartMixInProgress == true) { _, mixing in
            if !mixing { progress.isOver = false }
        }
    }
}

extension View {
    /// The player's clip, fading back to the cover under it as a mix nears its hand-over.
    func mixClipFade(hasCover: Bool) -> some View { modifier(MixClipFade(hasCover: hasCover)) }
}

private struct MixClipFade: ViewModifier {
    let hasCover: Bool
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        let fades = hasCover && settings?.automixArtTransition == true
            && player?.isSmartMixInProgress == true && player?.mixOutgoingSong == nil
        // Always here, paused, so the clip keeps its identity (and its video player) as a mix starts.
        TimelineView(.animation(paused: !fades)) { _ in
            content.opacity(fades ? player?.blend.map(MixArtDissolve.clipOpacity) ?? 1 : 1)
        }
    }
}
