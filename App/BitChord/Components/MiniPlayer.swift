import BitChordCore
import SwiftUI

// Ports ui/components/MiniPlayer.kt: the frosted bar above the tab bar. Play/pause, next, a
// horizontal swipe to change track, and a tap that opens Now Playing.

/// What a horizontal drag on the mini player does when it ends (Android's `miniPlayerTrackSwipe`):
/// left past the threshold is next, right is previous. Deciding on release means one long drag
/// never skips more than one track.
enum MiniPlayerSwipe: Hashable {
    case next
    case previous
    /// Past the threshold while a party host holds the controls: say so rather than skip.
    case blocked
    case none

    /// Android's `TRACK_SWIPE_THRESHOLD`.
    static let threshold: CGFloat = 72

    static func action(forTranslation dx: CGFloat, verticalTranslation dy: CGFloat = 0, locked: Bool, threshold: CGFloat = threshold) -> MiniPlayerSwipe {
        // A mostly vertical drag is someone scrolling the page behind the bar.
        guard abs(dx) > abs(dy) else { return .none }
        let crossed = dx <= -threshold || dx >= threshold
        if locked { return crossed ? .blocked : .none }
        if dx <= -threshold { return .next }
        if dx >= threshold { return .previous }
        return .none
    }
}

/// The mini player. Hosted natively inside iOS 26's `.tabViewBottomAccessory` (adapting between
/// `.expanded` and scroll-collapsed `.inline` densities) or as a standalone Liquid Glass capsule.
struct MiniPlayer: View {
    var glass = GlassAppearance()
    let tab: AppTab
    var inSystemAccessory: Bool = false
    /// The system accessory's layout on our own glass, for where that accessory is too wide.
    var accessoryLayout: Bool = false
    var isInline: Bool = false

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reducedMotion: Bool { reduceMotion || settings.reduceAnimation }

    @State private var dragOffset: CGFloat = 0
    /// How far a pull has raised the bar (a rubber band on the finger's travel).
    @State private var lift: CGFloat = 0
    @State private var axis: PlayerDockMotion.MiniAxis?
    @State private var slop: (y: CGFloat, began: Date)?
    /// True while the drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var dragging = false

    var body: some View {
        if let song = player.currentSong {
            content(song)
        }
    }

    private func content(_ song: Song) -> some View {
        let shape = Capsule(style: .continuous)
        let slim = inSystemAccessory || accessoryLayout
        let artSize: CGFloat = isInline ? 30 : (slim ? 34 : 40)
        let artCorner: CGFloat = isInline ? 6 : (slim ? 6.5 : AppTheme.artCorner)
        let leadingPad: CGFloat = isInline ? 12 : (slim ? 15 : 14)
        let trailingPad: CGFloat = isInline ? 6 : (slim ? 10 : 12)
        let verticalPad: CGFloat = isInline ? 4 : (slim ? 6 : 8)

        let row = HStack(spacing: isInline ? 8 : 10) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: artCorner)
                .overlay {
                    MixOutgoingCover(setting: \.automixMiniArtTransition) { song in
                        if let image = PlayerArtworkLoader.standIn(for: song) {
                            ArtworkImage(image: image, cornerRadius: artCorner)
                        }
                    }
                }
                .onChange(of: player.isSmartMixInProgress) { _, mixing in
                    // In memory by the hand-over, so the dissolve ends on a cover and not on the tile.
                    guard mixing, settings.automixMiniArtTransition, let next = player.automix?.pairStatus?.nextSong,
                          let url = Artwork.resized(next.thumbnailUrl, to: ArtworkSize.row).flatMap(URL.init(string:)) else { return }
                    ArtworkImageCache.shared.prefetch([url], pixels: ArtworkSize.row)
                }
                .trackThumbnailFrame(isVideo: song.isVideo, height: artSize)
                .overlay(
                    RoundedRectangle(cornerRadius: artCorner, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
                .opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    router.nowPlaying.reportMiniArt(MiniArt(rect: rect, corner: artCorner), on: tab)
                }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(song.title)
                        .font(AppTheme.Typeface.styled(.system(size: isInline ? 13 : (slim ? 14 : 16)), .semibold))
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.title")
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 5) {
                    MiniPlayerQuality(isInline: isInline)
                        .layoutPriority(1)
                    Text(song.artist)
                        .font(isInline ? .system(size: 12) : (slim ? .system(size: 12.5) : AppTheme.Typeface.bodySmall))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.artist")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailingEdgeFade(active: isInline)
            .offset(x: dragOffset * 0.35)

            playPauseButton
            if !isInline {
                nextButton
            }
        }
        .padding(.leading, leadingPad)
        .padding(.trailing, trailingPad)
        .padding(.vertical, verticalPad)
        .overlay(alignment: .bottom) {
            if !isInline && !slim {
                MiniPlayerProgress()
                    .padding(.horizontal, 24)
                    .padding(.bottom, 2)
            }
        }
        .contentShape(shape)
        .onTapGesture {
            // Deliberately silent (Android): the sheet rising is its own confirmation.
            router.nowPlaying.open()
        }
        .gesture(drag)
        .onChange(of: dragging) { _, now in
            guard !now, let cancelled = axis else { return }
            cancelDrag(cancelled)
        }
        .offset(y: -lift)
        .scaleEffect(dragging && !reducedMotion ? 1.015 : 1.0)
        .animation(reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: dragging)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
        .accessibilityAction(named: Text(L10n.nowPlaying)) { router.nowPlaying.open() }

        return Group {
            if inSystemAccessory {
                row
                    .background {
                        if glass.solid {
                            shape.fill(Color(.secondarySystemBackground))
                        }
                    }
            } else {
                row
                    .background {
                        if glass.solid {
                            shape.fill(Color(.secondarySystemBackground))
                        } else if #available(iOS 26.0, *), glass.refracting {
                            shape.fill(Color.clear)
                                .glassEffect(.regular.interactive(), in: shape)
                        } else {
                            shape.fill(.regularMaterial)
                        }
                    }
                    .overlay {
                        if !glass.refracting {
                            shape.strokeBorder(AppTheme.glassEdgeColor, lineWidth: 0.5)
                        }
                    }
                    .clipShape(shape)
                    .padding(.horizontal, AppTheme.gutter)
                    .frame(maxWidth: AppTheme.floatingBarMaxWidth)
            }
        }
    }

    @ViewBuilder
    private var nextButton: some View {
        Button {
            Haptics.shared.play(.skipNext)
            player.next()
        } label: {
            Image(systemName: AppSymbol.next)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerGlyphButtonStyle())
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(L10n.widgetNext)
        .accessibilityIdentifier("miniPlayer.next")
    }

    @ViewBuilder
    private var playPauseButton: some View {
        let slot: CGFloat = isInline ? 34 : 38
        if player.isBuffering && player.playWhenReady {
            ProgressView()
                .controlSize(isInline ? .small : .regular)
                .frame(width: slot, height: slot)
                .accessibilityIdentifier("miniPlayer.loading")
        } else {
            Button {
                Haptics.shared.play(player.playWhenReady ? .pause : .resume)
                player.togglePlayPause()
            } label: {
                Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                    .font(.system(size: isInline ? 18 : 22, weight: .semibold))
                    .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: slot, height: slot)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlayerGlyphButtonStyle())
            .accessibilityLabel(player.playWhenReady ? L10n.pause : L10n.play)
            .accessibilityIdentifier("miniPlayer.playPause")
        }
    }

    /// The finger is read in the window's space because the bar itself moves under it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                let dock = router.nowPlaying
                if axis == nil {
                    axis = PlayerDockMotion.miniAxis(value.translation, pullAllowed: dock.allowsPull)
                    slop = (value.translation.height, value.time)
                }
                switch axis {
                case .swipe:
                    dragOffset = value.translation.width
                case .pull:
                    dock.hold(offset: PlayerDockMotion.pullOffset(
                        value.translation.height, from: value.startLocation.y, travel: dock.travel))
                    lift = PlayerDockMotion.pullLift((slop?.y ?? 0) - value.translation.height)
                case .scroll, nil:
                    break
                }
            }
            .onEnded { value in
                defer { axis = nil; slop = nil }
                switch axis {
                case .swipe:
                    withAnimation(reducedMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
                    perform(MiniPlayerSwipe.action(
                        forTranslation: value.translation.width,
                        verticalTranslation: value.translation.height,
                        locked: player.controlsLocked
                    ))
                case .pull:
                    endPull(value)
                case .scroll, nil:
                    break
                }
            }
    }

    /// The drag died without `onEnded`. A pull raised the cover and nobody released it.
    private func cancelDrag(_ cancelled: PlayerDockMotion.MiniAxis) {
        axis = nil
        slop = nil
        switch cancelled {
        case .pull:
            withAnimation(reducedMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
            router.nowPlaying.abandonHold()
        case .swipe:
            withAnimation(reducedMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
        case .scroll:
            break
        }
    }

    private func endPull(_ value: DragGesture.Value) {
        let dock = router.nowPlaying
        withAnimation(reducedMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
        guard dock.isPresented else { return }
        let seconds = max(value.time.timeIntervalSince(slop?.began ?? value.time), 0.05)
        let release = PlayerDockMotion.pullRelease(
            offset: dock.travel * (1 - dock.fraction),
            travel: dock.travel,
            releaseVelocity: value.velocity.height,
            averageVelocity: (value.translation.height - (slop?.y ?? 0)) / seconds
        )
        if release.opens {
            dock.open(velocity: release.velocity)
        } else {
            dock.close(velocity: release.velocity)
        }
    }

    private func perform(_ action: MiniPlayerSwipe) {
        Self.perform(action, on: player)
    }

    /// Applies a swipe's outcome to the player (separate so tests can drive it).
    @MainActor
    static func perform(_ action: MiniPlayerSwipe, on player: PlayerController, haptics: Haptics? = nil) {
        let haptics = haptics ?? .shared
        switch action {
        case .next:
            haptics.play(.skipNext)
            player.next()
        case .previous:
            haptics.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
    }
}

/// Leave room for the artist when the system collapses the accessory or a translation runs long.
private struct MiniPlayerQuality: View {
    @ScaledMetric(relativeTo: .caption) private var glyphScale: CGFloat = 1
    let isInline: Bool
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app

    var body: some View {
        if let badge = PlayerQuality.badge(player: player, app: app), let label = badge.miniPlayerLabel {
            HStack(spacing: isInline ? 1 : 3) {
                if isInline, let asset = badge.playerAsset {
                    Image(asset.name)
                        .renderingMode(.template)
                        .resizable()
                        .frame(width: asset.size.width * glyphScale, height: asset.size.height * glyphScale)
                        .scaleEffect(badge == .dolbyAtmos ? 10.0 / 13.0 : 1)
                        .foregroundStyle(.primary)
                } else {
                    PlayerQualityGlyph(badge: badge, compact: true)
                }
                if !isInline {
                    Text(label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else if badge == .hiResLossless {
                    Image(systemName: "plus")
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.primary.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badge.playerLabel)
            .accessibilityIdentifier("miniPlayer.quality")
        }
    }
}

/// Reads iOS 26's native `tabViewBottomAccessoryPlacement` environment so `MiniPlayer` morphs cleanly
/// between `.expanded` (resting bar) and `.inline` (compact pill beside collapsed tab/search orbs).
@available(iOS 26.0, *)
struct MiniPlayerAccessoryHost: View {
    let tab: AppTab
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(tab: tab, inSystemAccessory: true, isInline: placement == .inline)
    }
}

private extension View {
    @ViewBuilder
    func trailingEdgeFade(active: Bool) -> some View {
        if active {
            mask {
                HStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 14)
                }
            }
        } else {
            self
        }
    }
}

/// The thin progress line along the bottom of the mini player. Its own view so the four-times-a-
/// second position only redraws this, not the bar (PlayerConnection.kt's `PlaybackPosition`).
private struct MiniPlayerProgress: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let duration = player.duration
        let position = player.position
        let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.primary.opacity(0.76))
                    .frame(width: proxy.size.width * fraction, height: 2)
            }
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityIdentifier("miniPlayer.progress")
        .accessibilityLabel(L10n.nowPlaying)
        .accessibilityValue(String(format: "%.1f", position))
    }
}
