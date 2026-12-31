import BitChordCore
import SwiftUI

// "Best Part": PlayerControls.kt's `BestPartPill` and `SleeveNerdStats`. Taken from K007-K's fork
// (7d25f7c27), reshaped to Android's: the pill sits under the stats, and goes while Automix mixes.

/// The foot of the sleeve: stats for nerds while that setting is on, and under them the Best Part
/// pill while there is one to offer. Either can be there without the other; with neither, nothing
/// is drawn. Only the pill takes touches: the stats pass them through to the player.
struct ArtworkFootOverlay: View {
    let song: Song
    let model: NowPlayingModel
    let rect: CGRect
    let pose: ArtworkPose
    let visible: Bool

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings

    /// Nil under Pure Audio too: it stands Automix down, so there is nothing to report on.
    private var automixLine: (@MainActor () -> String)? {
        guard settings.effectiveAutomix else { return nil }
        return { PlayerNerdStatsText.automixLine(player: player, inParty: model.party.inParty, song: song) }
    }

    var body: some View {
        if visible && (settings.showBestPart || settings.showNerdStats) {
            VStack(spacing: 0) {
                if settings.showNerdStats {
                    PlayerNerdStatsOverlay(
                        statsLine: PlayerNerdStatsText.line(PlayerQuality.snapshot(player: player)),
                        automixLine: automixLine,
                        lockArt: app.currentCanvas.diagnostic
                    )
                }
                if settings.showBestPart {
                    BestPartPill(song: song, model: model)
                }
            }
            .frame(width: rect.width, height: rect.height, alignment: .bottom)
            .scaleEffect(pose.scale)
            .offset(pose.offset)
            .position(x: rect.midX, y: rect.midY)
            .dockStats()
            .transition(.opacity)
        }
    }
}

/// A glass pill that skips to the part of the song people replay most, or failing that to its
/// chorus. Offered only while it is still ahead: once the playhead has reached the best part, by
/// the pill or by just listening, it goes for the rest of the track. A track with no best part
/// known never shows it.
struct BestPartPill: View {
    let song: Song
    let model: NowPlayingModel

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the pill shows. Follows ``isOffered`` through `withAnimation`, so the stats above it glide
    /// into the room it opens instead of jumping.
    @State private var shown = false

    /// 0 while the engine has no reading (NaN or infinite before an item is ready).
    private var positionMs: Int64 {
        let seconds = player.position
        return seconds.isFinite ? Int64(seconds * 1_000) : 0
    }

    /// Not while Automix is mixing into the next track: what is ahead then is the next song, not
    /// this one's best part.
    private var isOffered: Bool {
        guard settings.showBestPart, !player.isSmartMixInProgress,
              let startMs = model.bestPartStartMs(for: song),
              !model.isBestPartHeard(for: song) else { return false }
        return BestPartAnalyzer.isAhead(positionMs: positionMs, startMs: startMs)
    }

    var body: some View {
        ZStack {
            if shown {
                Button(action: jump) {
                    HStack(spacing: 6) {
                        Image(systemName: AppSymbol.musicNote)
                            .font(.system(size: 13, weight: .semibold))
                        Text(L10n.bestPart)
                            .font(.footnote.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 12)
                    .padding(.trailing, 15)
                    .padding(.vertical, 7)
                    .frame(minHeight: 34)
                    .pillGlass(reduceBlur: settings.reduceDynamicBlur)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.bestPartDescription)
                .accessibilityIdentifier("nowPlaying.bestPart")
                .padding(.top, 8)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .onChange(of: isOffered, initial: true) { _, now in
            withAnimation(reduceMotion || settings.reduceAnimation ? nil : .easeInOut(duration: 0.28)) { shown = now }
        }
        // Only a playhead inside the best part counts as hearing it: further on is a skip past it,
        // and the pill should come back for a seek to before it.
        .onChange(of: reaching) { _, reaching in
            if reaching { model.markBestPartHeard(for: song) }
        }
    }

    private var reaching: Bool {
        guard let startMs = model.bestPartStartMs(for: song) else { return false }
        return BestPartAnalyzer.isReaching(positionMs: positionMs, startMs: startMs)
    }

    private func jump() {
        guard let startMs = model.bestPartStartMs(for: song) else { return }
        Haptics.shared.play(.tap)
        // A guest in a listen-together session is told it is the host's to seek, and the pill stays.
        if !player.controlsLocked { model.markBestPartHeard(for: song) }
        player.seek(to: TimeInterval(startMs) / 1_000)
    }
}

private extension View {
    /// System glass from iOS 26, a material before it, and a flat fill under Reduce dynamic blur.
    @ViewBuilder
    func pillGlass(reduceBlur: Bool) -> some View {
        if reduceBlur {
            background(Capsule().fill(Color.black.opacity(0.72)))
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
        }
    }
}
