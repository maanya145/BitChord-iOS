import BitChordCore
import PlaybackQueue
import SwiftUI

extension EnvironmentValues {
    @Entry var playerControlScale: CGFloat = 1
}

/// The player in a landscape window — a phone on its side, or a tablet (ports
/// ui/player/LandscapePlayer.kt).
///
/// Two columns of equal width. The left one is the same in every state: the sleeve, and under it
/// the lyrics / output / queue row — the controls for which of three things the right column
/// shows. The right one is that thing: the credits and transport, the lyrics, or the queue, turned
/// like a page. Nothing is drawn twice and nothing moves between columns. The whole screen stands
/// on one blurred copy of the cover: there is no artwork edge here for a mesh to continue from.
struct LandscapePlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.layoutDirection) private var layoutDirection
    /// True while the player's drag is alive. SwiftUI resets it even when the system cancels the
    /// drag and `onEnded` never runs.
    @GestureState private var dragging = false
    @GestureState private var swiping = false
    @State private var sleeveDragAxis: Axis?
    /// The sleeve's side, and the height of the button row under it with the gap above.
    @State private var sleeveSide: CGFloat?
    @State private var actionsHeight: CGFloat = 0

    /// The widest the two columns get between them; lyrics are read down, not across.
    static let maxWidth: CGFloat = 1100
    /// The space either side of the glyph in its 44 pt button: the outer buttons reach this far past
    /// the sleeve, so what lines up with its edges is what is drawn.
    private static let glyphInset: CGFloat = 11

    /// A roomy tablet window draws the title and the controls larger.
    static func controlScale(for size: CGSize) -> CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad && size.width >= 880 && size.height >= 560 ? 1.18 : 1
    }

    var body: some View {
        let compact = size.height < NowPlayingLayout.landscapeCompactHeight
        let gutter: CGFloat = compact ? 20 : NowPlayingLayout.gutter
        ZStack(alignment: .top) {
            PlayerArtworkBlurBackdrop(url: PlayerArtworkLoader.url(for: song), palettes: app.palettes)
                .dockFade()
            if model.panes.lyricsOpen, let canvas = model.canvas.canvas, !settings.reduceDynamicBlur {
                PlayerCanvasBlurBackdrop(
                    canvas: canvas.lyricsBackdropCanvas,
                    isPlaying: player.isPlaying,
                    pausedForTransition: router.nowPlaying.isMoving || model.sheet != nil,
                    blurRadius: CGFloat(settings.lyricsCanvasBlurRadius)
                )
                .dockFade()
                .transition(.opacity.animation(.easeInOut(duration: 0.36)))
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    GeometryReader { geo in
                        let side = min(geo.size.width, geo.size.height)
                        sleeve(side: side)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .onGeometryChange(for: CGFloat.self) { min($0.size.width, $0.size.height) } action: { sleeveSide = $0 }
                    PlayerActions(song: song, model: model)
                        .frame(maxWidth: sleeveSide.map { $0 + Self.glyphInset * 2 })
                        .padding(.horizontal, -Self.glyphInset)
                        .padding(.top, compact ? 10 : 22)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
                }
                .padding(.horizontal, gutter)
                .frame(maxWidth: .infinity)

                ZStack {
                    switch model.panes.pane {
                    case .main:
                        // Centred beside the sleeve: the button row's height stays free below, as
                        // far as the window has room for it.
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            mainPane(compact: compact).layoutPriority(1)
                            Spacer(minLength: 0)
                            Color.clear.frame(maxHeight: actionsHeight).layoutPriority(1)
                        }
                        .padding(.horizontal, gutter)
                        .transition(.opacity)
                    case .lyrics:
                        LyricsPanel()
                            .padding(.horizontal, NowPlayingLayout.gutter)
                            .transition(.opacity)
                    case .queue:
                        QueuePanel()
                            .padding(.horizontal, NowPlayingLayout.gutter)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(.easeInOut(duration: 0.22), value: model.panes.pane)
            }
            .frame(maxWidth: Self.maxWidth)
            .padding(.top, 24)
            .padding(.bottom, compact ? 8 : 20)
            .dockFade()

            Button {
                router.nowPlaying.close()
            } label: {
                PlayerHandle()
                    .frame(width: 88, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            .dockFade()

            DockEdgeShade()
                .ignoresSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in
            artworkOverlay(slots)
        }
        .gesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    let down = value.translation.height > 0 && abs(value.translation.width) < value.translation.height
                    let dock = router.nowPlaying
                    let reach = PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
                    dock.hold(offset: down ? reach : 0)
                }
                .onEnded { value in
                    if value.translation.height > 120, abs(value.translation.width) < value.translation.height {
                        router.nowPlaying.close(velocity: value.velocity.height)
                    } else {
                        router.nowPlaying.open(velocity: value.velocity.height)
                    }
                }
        )
        .onChange(of: dragging) { _, now in
            if !now { router.nowPlaying.abandonHold(settlingOpen: true) }
        }
        .onChange(of: swiping) { _, now in
            if !now {
                sleeveDragAxis = nil
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
                if !dragging { router.nowPlaying.abandonHold(settlingOpen: true) }
            }
        }
    }

    /// The sleeve's place in the left column stays the same in every state. The artwork itself is
    /// drawn by ``artworkOverlay``: the still cover with the clip over it, which keeps playing
    /// whichever pane is up. With a panel up, tapping it is the way back. Sideways drags skip,
    /// vertical drags dismiss: here only, because the right column is full of horizontal sliders.
    private func sleeve(side: CGFloat) -> some View {
        let panelOpen = model.panes.panelOpen
        return Color.clear
            .frame(width: side, height: side / settings.thumbnailAspect(isVideo: song.isVideo))
            .artworkSlot(.landscape)
            .contentShape(Rectangle())
            .onTapGesture {
                if panelOpen { withAnimation(.easeInOut(duration: 0.22)) { model.panes.showMain() } }
            }
            .gesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .updating($swiping) { _, state, _ in state = true }
                    .onChanged { value in
                        if sleeveDragAxis == nil {
                            sleeveDragAxis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                        }
                        switch sleeveDragAxis {
                        case .horizontal:
                            model.swipeTranslation = value.translation.width
                        case .vertical:
                            let down = value.translation.height > 0
                            let dock = router.nowPlaying
                            let reach = PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
                            dock.hold(offset: down ? reach : 0)
                        case nil:
                            break
                        }
                    }
                    .onEnded { value in
                        let axis = sleeveDragAxis
                        sleeveDragAxis = nil
                        switch axis {
                        case .horizontal:
                            switch PlayerSkipSwipe.outcome(translation: model.swipeTranslation, controlsLocked: player.controlsLocked, rightToLeft: layoutDirection == .rightToLeft) {
                            case .next:
                                Haptics.shared.play(.skipNext)
                                player.next()
                            case .previous:
                                Haptics.shared.play(.skipPrevious)
                                player.previous()
                            case .blocked:
                                player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
                            case .none:
                                break
                            }
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
                        case .vertical:
                            if PlayerVerticalDrag.outcome(translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height, queueTravel: 0) == .dismiss {
                                router.nowPlaying.close(velocity: value.velocity.height)
                            } else {
                                router.nowPlaying.open(velocity: value.velocity.height)
                            }
                        case nil:
                            break
                        }
                    }
            )
            .accessibilityIdentifier("nowPlaying.landscapeArtwork")
    }

    /// The sleeve, once, above the player and outside its fade, and the stats on its foot. Paused,
    /// scrubbing and playing are its three settled poses.
    private func artworkOverlay(_ slots: [ArtworkSlot]) -> some View {
        GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == .landscape }) {
                let rect = proxy[slot.bounds]
                let image = model.artwork.image ?? PlayerArtworkLoader.standIn(for: song)
                let pose = ArtworkPose(
                    scale: PlayerArtworkPose.landscapeScale(isPlaying: player.playWhenReady, scrubbing: model.scrub.scrubbing),
                    offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: 0)
                )
                let sleeveCanvas = model.panes.lyricsOpen
                    ? (model.canvas.canvas?.squareCoverArtwork ?? model.canvas.canvas)
                    : model.canvas.canvas
                ZStack {
                    PlayerSleeve(
                        image: image,
                        canvas: sleeveCanvas,
                        isPlaying: player.isPlaying,
                        pausedForTransition: router.nowPlaying.isMoving || model.sheet != nil,
                        onCanvasRendered: { model.canvas.rendered = $0 }
                    )
                    .docked(open: rect, shape: ArtworkShape(corner: 10, castsShadow: image != nil), pose: pose)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: player.playWhenReady)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: model.scrub.scrubbing)
                    // The sleeve takes no touches; the Best Part pill on its foot does.
                    .allowsHitTesting(false)
                    ArtworkFootOverlay(song: song, model: model, rect: rect, pose: pose, visible: !model.panes.panelOpen)
                }
            }
        }
        .ignoresSafeArea()
    }

    /// Where the session came from, the credits, the scrubber, the transport and the volume — the
    /// portrait deck less the row the left column already has.
    private func mainPane(compact: Bool) -> some View {
        let scale = Self.controlScale(for: size)
        let roomy = scale > 1
        return VStack(alignment: .leading, spacing: compact ? 2 : 8 * scale) {
            if !settings.hideSongStatus, let caption = player.playingFrom?.caption {
                // Tappable, as LandscapeMainPane's `onOpenCaption`: back to where the music came from.
                Button {
                    PlayerPlaybackOrigin.open(song: song, player: player, router: router, model: model)
                } label: {
                    Text(caption)
                        .font((roomy ? Font.footnote : .caption2).weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nowPlaying.playingFrom")
            }
            PlayerCredits(song: song, model: model)
            PlayerDeck(song: song, model: model, showsActions: false, compact: compact)
        }
        .environment(\.playerControlScale, scale)
        .frame(maxWidth: NowPlayingLayout.maxWidth)
    }
}
