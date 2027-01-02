import BitChordCore
import Canvas
import SwiftUI
import Theming

// The pieces of ui/screens/DetailScreen.kt both page kinds share: the artwork backdrop and the
// glass across its foot, the circular action buttons and the white Play pill, the About block,
// section headings, and the three kinds of track row (full, compact, suggested).

extension ArtworkPalette {
    var backgroundColor: Color { background.color }
    var washColor: Color { wash.color }
    var accentColor: Color { accent.color }
    var onBackgroundColor: Color { onBackground.color }
    var onBackgroundVariantColor: Color { onBackgroundVariant.color }
    var dividerColor: Color { divider.color }
    var elevatedColor: Color { elevated.color }
}

/// How far past the foot of the artwork the title block hangs, so it sits on the blurred colour
/// rather than on whatever the bottom of the sleeve is busy with (DetailScreen.kt's HEADER_DROP).
let detailHeaderDrop: CGFloat = 44

/// The artwork's height: the page's width over the ratio, capped at 60% of the page so a wide
/// window doesn't get a hero taller than itself. The page is measured with the strip under the
/// bar (`topInset`) put back, as Android measures the box the artwork runs up under: on iPad the
/// bar grows a row when its title comes in, and a hero sized off what is left below the bar
/// shrank by that much at the hand-over, jumping the whole list up.
func detailArtHeight(size: CGSize, topInset: CGFloat, isArtist: Bool) -> CGFloat {
    let ratio: CGFloat = isArtist ? 0.95 : 0.92
    return min(size.width / ratio, (size.height + topInset) * 0.6)
}

/// The track list's bottom inset, so the last rows scroll clear of the tab bar and the mini
/// player (MainActivity's `listPadding.bottom`: 210 dp with something playing, 140 dp without).
/// The scroll view's own safe-area inset already covers what the system reports it covers; the
/// rest of Android's inset is added on top of it.
func detailBottomInset(bottomInset: CGFloat, isPlaying: Bool) -> CGFloat {
    max(0, (isPlaying ? 210 : 140) - bottomInset)
}

/// `detailBottomInset` for a page that isn't laid out in a GeometryReader of its own (the Library,
/// Show all, History, an artist): MainActivity hands every one of them the same `listPadding`, so
/// their last card or row scrolls clear of the mini player and the tab bar too. Reads the scroll
/// view's reported bottom inset and adds the rest of Android's as a content margin.
struct CollectionsListBottomInset: ViewModifier {
    @Environment(PlayerController.self) private var player
    @State private var reported: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { reported = $0 }
            .contentMargins(.bottom, detailBottomInset(bottomInset: reported, isPlaying: player.currentSong != nil),
                            for: .scrollContent)
    }
}

extension View {
    func collectionsListBottomInset() -> some View { modifier(CollectionsListBottomInset()) }
}

/// The page wash (ArtworkBackdrop.kt's ArtworkWash): the wash colour down to where the artwork
/// stops, easing into the page background below, with two faint lobes of the accent and the
/// elevated colour just under the sleeve.
struct ArtworkWash: View {
    let palette: ArtworkPalette
    var washFraction: CGFloat = 0.62

    var body: some View {
        GeometryReader { proxy in
            let wash = palette.wash
            let background = palette.background
            ZStack {
                LinearGradient(stops: [
                    .init(color: wash.color, location: 0),
                    .init(color: wash.color, location: washFraction),
                    .init(color: wash.mixed(with: background, fraction: 0.12).color, location: washFraction + (1 - washFraction) * 0.35),
                    .init(color: wash.mixed(with: background, fraction: 0.55).color, location: washFraction + (1 - washFraction) * 0.70),
                    .init(color: background.color, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                // Centred in place rather than offset, so no lobe is cut off by its own frame.
                RadialGradient(colors: [palette.accent.withAlpha(0.13).color, .clear],
                               center: UnitPoint(x: 0.12, y: washFraction + 0.08), startRadius: 0,
                               endRadius: proxy.size.width * 0.8)
                RadialGradient(colors: [palette.elevated.withAlpha(0.30).color, .clear],
                               center: UnitPoint(x: 0.96, y: washFraction + 0.30), startRadius: 0,
                               endRadius: proxy.size.width * 0.95)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Soft ambient blurred artwork backdrop for framed album/playlist detail pages: radiates the
/// cover's own tones behind the sleeve and dissolves smoothly into a deep dark floor behind the
/// track list (reusing `ArtworkPaletteCache.shared.blurredArtwork`).
struct ReleaseBlurBackdrop: View {
    let artwork: String?
    let palette: ArtworkPalette
    let reduceBlur: Bool

    @State private var image: CGImage?
    @State private var shownURL: URL?

    private var url: URL? {
        Artwork.resized(artwork, to: ArtworkSize.player).flatMap(URL.init(string:))
    }

    init(artwork: String?, palette: ArtworkPalette, reduceBlur: Bool) {
        self.artwork = artwork
        self.palette = palette
        self.reduceBlur = reduceBlur
        let initialURL = Artwork.resized(artwork, to: ArtworkSize.player).flatMap(URL.init(string:))
        let cached = initialURL.flatMap(ArtworkPaletteCache.shared.cachedBlurredArtwork(for:))?.makeCGImage()
        _image = State(initialValue: cached)
        _shownURL = State(initialValue: cached == nil ? nil : initialURL)
    }

    var body: some View {
        let dark = palette.background.luminance < 0.5
        let floorColor = dark ? Color(red: 0.04, green: 0.04, blue: 0.05) : palette.backgroundColor

        GeometryReader { proxy in
            let glowHeight = max(420, proxy.size.height * 0.68)
            ZStack(alignment: .top) {
                floorColor

                if let image, !reduceBlur {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: glowHeight)
                        .scaleEffect(1.18)
                        .saturation(1.35)
                        .blur(radius: 22, opaque: true)
                        .clipped()
                        .mask(
                            LinearGradient(stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black.opacity(0.86), location: 0.42),
                                .init(color: .black.opacity(0.30), location: 0.78),
                                .init(color: .clear, location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                        )
                        .overlay {
                            LinearGradient(
                                stops: dark ? [
                                    .init(color: Color.black.opacity(0.18), location: 0),
                                    .init(color: Color.black.opacity(0.10), location: 0.36),
                                    .init(color: floorColor.opacity(0.70), location: 0.82),
                                    .init(color: floorColor, location: 1),
                                ] : [
                                    .init(color: Color.white.opacity(0.28), location: 0),
                                    .init(color: Color.white.opacity(0.16), location: 0.40),
                                    .init(color: floorColor.opacity(0.78), location: 0.85),
                                    .init(color: floorColor, location: 1),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .transition(.opacity)
                        .id(shownURL)
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: palette.washColor.opacity(dark ? 0.55 : 0.78), location: 0),
                            .init(color: floorColor.opacity(0.92), location: 0.48),
                            .init(color: floorColor, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: proxy.size.width, height: glowHeight)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .animation(.easeOut(duration: 0.35), value: shownURL)
        .task(id: url) {
            guard let url else {
                image = nil
                shownURL = nil
                return
            }
            if let cached = ArtworkPaletteCache.shared.cachedBlurredArtwork(for: url)?.makeCGImage() {
                image = cached
                shownURL = url
                return
            }
            guard let pixels = await ArtworkPaletteCache.shared.blurredArtwork(for: url, artPixels: ArtworkSize.player),
                  !Task.isCancelled, let made = pixels.makeCGImage() else { return }
            image = made
            shownURL = url
        }
    }
}

/// The artwork across the top of the page, settled onto the wash at its foot, with one pane of
/// glass laid across the join (DetailScreen.kt's PageBackground + MergeBand). The blur samples both
/// sides of the join so the sleeve and the page read as one surface; with "Reduce dynamic blur" on,
/// only the gradient settles the foot, as on Android.
struct DetailArtworkHeaderBackground: View {
    let artwork: String?
    var pixels = ArtworkSize.header
    var cropAnchor: Alignment = .center
    let palette: ArtworkPalette
    let artHeight: CGFloat
    let reduceBlur: Bool
    /// Loop over the still image while the header is visible, underneath the page gradient.
    var canvas: CanvasArtwork?
    var canvasPlaying = true
    var onCanvasRendered: (Bool) -> Void = { _ in }
    var onLoadFailure: (() -> Void)?

    var body: some View {
        ZStack(alignment: .top) {
            art
                .frame(height: artHeight)
                .overlay {
                    if let canvas {
                        PlayerCanvasView(canvas: canvas, isPlaying: canvasPlaying, onRenderedChange: onCanvasRendered)
                            .accessibilityIdentifier("detail.canvas")
                    }
                }
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.55),
                        .init(color: palette.wash.withAlpha(0.88).color, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .clipped()
                // Pulled down past the top, the artwork stays on the top edge and grows from its
                // foot to fill the pull, rather than riding down and leaving the bare wash above
                // it (Android's overscroll stretches; it never opens a gap). Read at render time,
                // so the pull re-lays nothing out.
                .visualEffect { content, proxy in
                    let pull = max(0, proxy.frame(in: .scrollView).minY)
                    let height = max(proxy.size.height, 1)
                    return content.scaleEffect((height + pull) / height, anchor: .bottom)
                }
            if !reduceBlur {
                // The merge band: centred on the artwork's foot, arriving from nothing and leaving
                // to nothing so it has no edge of its own.
                art
                    .frame(height: artHeight)
                    .blur(radius: 40, opaque: true)
                    .overlay(palette.wash.withAlpha(0.35).color)
                    .frame(height: 220, alignment: .bottom)
                    .clipped()
                    .mask(LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.5),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    .offset(y: artHeight - 110)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: artHeight + detailHeaderDrop, alignment: .top)
        .accessibilityHidden(true)
    }

    private var art: some View {
        GeometryReader { proxy in
            ArtworkImage(artwork, pixels: pixels, cornerRadius: 0, cropAnchor: cropAnchor, onLoadFailure: onLoadFailure)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .background(palette.elevatedColor)
        }
    }
}

/// Whether a page's header title has gone under the bar, so the bar shows the title instead
/// (MainActivity's `detailScrolled`). Read only by ``DetailBar``: it flips mid-scroll, and read by
/// the page it would rebuild the whole list each time it did.
@MainActor
@Observable
final class DetailBarState {
    var scrolled = false
}

/// The bar's title (and before iOS 26 its background), which come in once the header's own title
/// has gone under it. A modifier of its own so the flag is read here alone: the page's body, and
/// the list it builds, stay put as the flag flips.
struct DetailBar: ViewModifier {
    let state: DetailBarState
    let title: String

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // The bar's background is left to the system, as on every other screen: its soft
            // scroll-edge effect settles what runs under the bar. Switched on here, the old opaque
            // background cut in with a hard edge in a single frame.
            content.navigationTitle(state.scrolled ? title : "")
        } else {
            content
                .navigationTitle(state.scrolled ? title : "")
                .toolbarBackground(state.scrolled ? .visible : .hidden, for: .navigationBar)
        }
    }
}

/// Put on the header's title: flips ``DetailBarState`` as that title's top edge crosses the bar's
/// bottom edge. `space` is a coordinate space named on a view that keeps the safe area, so its
/// origin is the bar's bottom on any device (status bar alone, a notch, or iPad's tab row). On
/// iPad the bar grows a row when its title comes in, which moves that origin down: the bar then
/// gives the title back only once the header's title is out below the taller bar, so the two
/// titles are never both in sight and the flag cannot flicker at the edge. Only the crossing
/// itself is reported, not every frame of the scroll.
struct DetailTitleHandOff: ViewModifier {
    let state: DetailBarState
    let space: String
    /// False until the page has a size: laid out at zero, the title reads as above the bar.
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self, of: { $0.frame(in: .named(space)).minY < 0 }) { underBar in
            guard active, underBar != state.scrolled else { return }
            // Android cross-fades the bar over 220 ms; with Reduce Motion the bar just switches.
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { state.scrolled = underBar }
        }
    }
}

/// A small circular icon button over glass (DetailScreen.kt's CircleIconButton): Shuffle, Search,
/// More, and the save / subscribe toggle.
struct CircleIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 50
    var haptic: Haptic = .tap
    var enabled: Bool = true
    var identifier: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let fill = dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
        let stroke = dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        Button {
            Haptics.shared.play(haptic)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.42))
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .overlay(Circle().strokeBorder(stroke, lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// The Play capsule defaults to white. Artist headers can provide an editorial fill.
struct PlayPill: View {
    var iconOnly = false
    var expanded = false
    var size: CGFloat = 50
    var fill: ThemeColor = .white
    let action: () -> Void

    private var ink: Color {
        ThemeColor.black.contrastRatio(over: fill) >= ThemeColor.white.contrastRatio(over: fill) ? .black : .white
    }

    var body: some View {
        Button {
            Haptics.shared.play(.resume)
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: AppSymbol.play)
                    .font(.system(size: iconOnly ? size * 0.4 : 17, weight: .bold))
                if !iconOnly {
                    Text(L10n.play).font(CollectionsType.title)
                }
            }
            .foregroundStyle(ink)
            .frame(width: iconOnly ? size : nil, height: size)
            .frame(maxWidth: expanded ? .infinity : nil)
            .padding(.horizontal, iconOnly ? 0 : (expanded ? 20 : 32))
            .background(fill.color, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.play)
        .accessibilityIdentifier("detail.play")
    }
}

/// Translucent Liquid Glass secondary action pill for on-device releases (`Play` white pill alongside `Shuffle` pill).
struct DetailSecondaryPill: View {
    let symbol: String
    let label: String
    var size: CGFloat = 50
    var haptic: Haptic = .resume
    var identifier: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let tint = dark ? Color(white: 0.09).opacity(0.78) : Color.black.opacity(0.05)
        Button {
            Haptics.shared.play(haptic)
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                Text(label).font(CollectionsType.title)
            }
            .foregroundStyle(.primary)
            .frame(height: size)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 18)
            .liquidGlassSurface(in: Capsule(style: .continuous), interactive: true, tint: tint)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// A section heading on a page, in the page's colours (DetailScreen.kt's SectionHeading).
struct DetailSectionHeading: View {
    let title: String
    let palette: ArtworkPalette
    var onShowAll: (() -> Void)?

    var body: some View {
        HStack {
            Text(title)
                .font(CollectionsType.headline)
                .foregroundStyle(palette.onBackgroundColor)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let onShowAll {
                Button(L10n.showAll, action: onShowAll)
                    .font(CollectionsType.titleSmall)
                    .foregroundStyle(palette.accentColor)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("showAll")
            }
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

/// YouTube's editorial note, collapsed to three lines with a tap to read the rest
/// (DetailScreen.kt's AboutSection). "More" only appears once the collapsed text is measured to
/// have lost something, so a two-line bio has no toggle with nothing behind it.
struct AboutSection: View {
    let title: String
    let text: String
    let palette: ArtworkPalette

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clippedHeight: CGFloat = 0

    private var clipped: Bool { fullHeight > clippedHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(CollectionsType.title)
                .foregroundStyle(palette.onBackgroundColor)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(CollectionsType.body.weight(.medium))
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(expanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) { measurements }
                .contentShape(Rectangle())
                .onTapGesture { if clipped || expanded { toggle() } }
            if clipped || expanded {
                Button(expanded ? L10n.less : L10n.more, action: toggle)
                    .font(CollectionsType.label)
                    .foregroundStyle(palette.accentColor)
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, CollectionsMetrics.aboutGutter)
        .accessibilityIdentifier("detail.about")
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
    }

    /// The text laid out twice, invisibly — whole and at three lines — to learn whether the
    /// collapsed copy hides anything.
    private var measurements: some View {
        ZStack(alignment: .topLeading) {
            Text(text).font(CollectionsType.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { Color.clear.preference(key: FullHeightKey.self, value: $0.size.height) })
            Text(text).font(CollectionsType.body.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { Color.clear.preference(key: ClippedHeightKey.self, value: $0.size.height) })
        }
        .hidden()
        .onPreferenceChange(FullHeightKey.self) { fullHeight = $0 }
        .onPreferenceChange(ClippedHeightKey.self) { clippedHeight = $0 }
        .accessibilityHidden(true)
    }

    private struct FullHeightKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private struct ClippedHeightKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// One track on a page or list (Common.kt's SongRow): the artwork or, on an album, the sleeve's own
/// track number; the title (accent while it's the current track); artist and download format; the
/// downloaded tick; the now-playing glyph; the duration; and the ⋮ menu. Tap plays, hold or ⋮ opens
/// the song menu, a sideways swipe queues it. A Spotify page's row being matched shows a spinner
/// in place of its length; one with no match, or whose matching has stopped, is dimmed. None of them
/// has a menu, a swipe or a tap.
struct CollectionsSongRow: View {
    let song: Song
    let isCurrent: Bool
    var trackNumber: Int?
    var subtitleColor: Color = .secondary
    var titleColor: Color = .primary
    /// Nil leaves downloaded rows unmarked (a page that is itself a reading of this device).
    var downloadedTint: Color? = .accentColor
    var activeTint: Color = .accentColor
    var swipeToQueue = true
    /// Whether the Spotify page this row is on is being matched: a pending row spins only then.
    var matching = true
    /// The track as the menu gets it, where the page knows more than the row draws (its album).
    var menuSong: Song?
    let onTap: () -> Void
    let onMore: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        let isPlaying = isCurrent && player.isPlaying
        let actionable = !song.isUnresolvedSpotify
        let spinning = song.isSpotifyPending && matching
        HStack(spacing: 0) {
            leading(isCurrent: isCurrent, isPlaying: isPlaying)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: isCurrent ? activeTint : titleColor)
                Text([song.artist.isEmpty ? nil : song.artist, song.downloadFormat].compactMap { $0 }.joined(separator: " · "))
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let downloadedTint {
                DownloadedBadge(videoId: song.videoId, tint: downloadedTint)
            }
            if isCurrent && trackNumber == nil && !isPlaying {
                nowPlayingGlyph(isPlaying: false, size: 20)
                    .padding(.leading, 8)
            }
            if spinning {
                ProgressView()
                    .controlSize(.small)
                    .tint(subtitleColor)
                    .padding(.leading, 8)
            } else if let duration = song.durationText, !duration.isEmpty {
                Text(duration)
                    .font(CollectionsType.label.weight(.medium).monospacedDigit())
                    .foregroundStyle(subtitleColor)
                    .padding(.leading, 8)
            }
            if actionable {
                Button {
                    Haptics.shared.play(.tap)
                    onMore()
                } label: {
                    Image(systemName: AppSymbol.more)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.more)
            }
        }
        .opacity(song.isUnresolvedSpotify && !spinning ? 0.45 : 1)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.vertical, 4)
        // Inset and rounded rather than a full-width band: on a release page the first row sits on
        // the glass at the artwork's foot, and a band's straight top edge cut across it.
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? activeTint.opacity(0.14) : .clear)
                .padding(.horizontal, 8)
        }
        .contentShape(Rectangle())
        .onTapGesture { if actionable { onTap() } }
        .heldContextMenu(actionable ? .song(menuSong ?? song) : nil)
        .modifier(SwipeToQueue(enabled: swipeToQueue && actionable, playNext: player.settings.swipeToPlayNext) {
            player.queueFromSwipe(song)
        })
        .animation(.easeInOut(duration: 0.2), value: isCurrent)
        .modifier(SongRowAccessibility(song: song, isCurrent: isCurrent, actionable: actionable, onTap: onTap, onMore: onMore))
        .accessibilityActions {
            if actionable {
                Button(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue) { player.queueFromSwipe(song) }
            }
        }
    }

    @ViewBuilder
    private func leading(isCurrent: Bool, isPlaying: Bool) -> some View {
        if let trackNumber {
            ZStack {
                if isPlaying {
                    PlayingBars()
                } else if isCurrent {
                    nowPlayingGlyph(isPlaying: false, size: 20)
                } else {
                    Text("\(trackNumber)")
                        .font(CollectionsType.body.monospacedDigit())
                        .foregroundStyle(subtitleColor)
                }
            }
            .frame(width: 52, height: 52)
        } else {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .trackThumbnailFrame(isVideo: song.isVideo, height: 52)
                .playingOverlay(isCurrent)
        }
    }
}

/// The compact row of an artist's song grid (DetailScreen.kt's CompactSongRow): no swipe, so the
/// sideways pager's gesture stays unambiguous.
struct CompactSongRow: View {
    let song: Song
    let isCurrent: Bool
    let palette: ArtworkPalette
    let onTap: () -> Void
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 7)
                .trackThumbnailFrame(isVideo: song.isVideo, height: 48)
                .playingOverlay(isCurrent)
            VStack(alignment: .leading, spacing: 0) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: isCurrent ? palette.accentColor : palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DownloadedBadge(videoId: song.videoId, tint: palette.accentColor)
            MenuAnchorButton(showsPreviewCard: false) {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .songContextMenu(song)
        .modifier(SongRowAccessibility(song: song, isCurrent: isCurrent, onTap: onTap, onMore: onMore))
    }
}

/// A track row as one VoiceOver element named by its song (``DetailText/songRowLabel(_:)``): the
/// title first, so neither the sleeve number nor the now-playing glyph leads; activating plays it,
/// and the ⋮ menu is a named action.
struct SongRowAccessibility: ViewModifier {
    let song: Song
    let isCurrent: Bool
    /// False for a Spotify row with no YouTube Music song: read, but nothing to activate.
    var actionable = true
    let onTap: () -> Void
    let onMore: () -> Void
    var detail: String?

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([DetailText.songRowLabel(song), detail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue(isCurrent ? L10n.nowPlaying : "")
            .accessibilityAddTraits(actionable ? .isButton : [])
            .accessibilityIdentifier("songRow")
            .accessibilityActions {
                if actionable {
                    Button(L10n.more, action: onMore)
                }
            }
            .accessibilityAction { if actionable { onTap() } }
    }
}

/// A row under "Suggested" (DetailScreen.kt's SuggestedSongRow): the trailing spot a track on the
/// playlist spends on ⋮ goes to adding this one, the point of the row.
struct SuggestedSongRow: View {
    let song: Song
    let isCurrent: Bool
    let palette: ArtworkPalette
    let onTap: () -> Void
    let onMore: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .trackThumbnailFrame(isVideo: song.isVideo, height: 52)
                .playingOverlay(isCurrent)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: isCurrent ? palette.accentColor : palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            DownloadedBadge(videoId: song.videoId, tint: palette.accentColor)
            Button {
                Haptics.shared.play(.toggleOn)
                onAdd()
            } label: {
                Image(systemName: AppSymbol.plus)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.accentColor)
                    .frame(width: 36, height: 36)
                    .background(palette.accent.withAlpha(0.16).color, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .accessibilityLabel(L10n.addToPlaylist)
            .accessibilityIdentifier("suggested.add")
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .songContextMenu(song)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isCurrent ? L10n.nowPlaying : "")
        .accessibilityAction(named: Text(L10n.addToPlaylist), onAdd)
        .accessibilityAction(named: Text(L10n.more), onMore)
    }
}

/// An album card on an artist page (DetailScreen.kt's SectionCard).
struct SectionCard: View {
    let item: ShelfItem
    let isCurrent: Bool
    let palette: ArtworkPalette
    var width: CGFloat? = CollectionsMetrics.shelfCardWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 10)
                }
                .background(palette.elevatedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .playingOverlay(isCurrent)
            Text(item.title)
                .font(CollectionsType.title)
                .foregroundStyle(palette.onBackgroundColor)
                .lineLimit(1)
                .padding(.top, 8)
            Text(item.subtitle)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(1)
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isCurrent ? L10n.nowPlaying : "")
    }
}

/// A thin divider inset past a row's artwork, in the page's colour.
struct RowDivider: View {
    var color: Color = Color(.separator)

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 0.5)
            .padding(.leading, CollectionsMetrics.rowDividerInset)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A square cover at a fixed size, clipped to its rounded shape (Compose's `size` + `clip`).
    func artworkFrame(_ side: CGFloat, cornerRadius: CGFloat) -> some View {
        frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
