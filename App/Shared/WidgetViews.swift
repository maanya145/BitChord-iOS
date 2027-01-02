// Home-screen widget entry views (Compact 2×2, Wide 4×2, Pill 4×1), shared backdrops, and tactile transport controls.

import AppIntents
import SwiftUI
import WidgetKit

// Ports res/layout/widget_media_compact.xml, widget_media_wide.xml and widget_media_pill.xml.
//
// Compiled into the app as well as the widget so the app's tests and Widgets screen can lay
// them out; the widget draws them through WidgetKit's container background, the app inline.

/// Where a widget view is being drawn.
enum WidgetCanvas {
    /// On the Home Screen / Lock Screen: the background goes to WidgetKit (`containerBackground`).
    case widgetKit
    /// Inside the app (tests, Settings preview, debug gallery): drawn inline and clipped like a widget.
    case inline
}

/// Shared BitChord crimson accent color matching the app tint.
enum WidgetPalette {
    static let crimson = Color(red: 0.98, green: 0.16, blue: 0.27)
    static let minimalSurface = Color(red: 0x0B / 255, green: 0x0C / 255, blue: 0x10 / 255)
}

/// The Android widget's stand-in cover (`widget_preview_art.xml`): used when a track has no art and
/// in idle states. The bottom third darkens on its own, standing in for the scrim.
struct WidgetPlaceholderArt: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color(red: 0x2E / 255, green: 0x34 / 255, blue: 0x46 / 255), location: 0),
                .init(color: Color(red: 0x1B / 255, green: 0x21 / 255, blue: 0x30 / 255), location: 0.45),
                .init(color: Color(red: 0x07 / 255, green: 0x09 / 255, blue: 0x0E / 255), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Optional live SwiftUI callbacks used when rendering the interactive 4×1 Music Bar inside BitChord.
struct PillWidgetInteraction {
    var onTogglePlayPause: () -> Void
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onToggleLike: () -> Void
    var onToggleShuffle: () -> Void
    var onSeek: (Double) -> Void
    var onOpenOutput: () -> Void
}

/// Full-bleed crisp cover anchored with subject-safe alignment and a clean bottom scrim for transport controls.
struct WidgetCoverBackdrop: View {
    var art: WidgetArt?
    /// Height of the transport band in points (`widget_band_compact` 72 / `widget_band_wide` 64).
    var band: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 1)
            let bandStart = max(0, (height - band) / height)
            ZStack(alignment: .top) {
                if let art {
                    let layout = coverLayout(for: art.cover, in: proxy.size)
                    Image(uiImage: art.cover)
                        .resizable()
                        .widgetAccentedArt()
                        .frame(width: layout.width, height: layout.height)
                        .offset(y: layout.yOffset)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                        .clipped()

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: max(0, bandStart - 0.08)),
                            .init(color: .black.opacity(0.42), location: min(1, bandStart + 0.08)),
                            .init(color: .black.opacity(0.76), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    WidgetPlaceholderArt()
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// Computes aspect-fill dimensions and upper-subject focal crop for wide 4×2 posters so portraits aren't decapitated.
    private func coverLayout(for image: UIImage, in container: CGSize) -> (width: CGFloat, height: CGFloat, yOffset: CGFloat) {
        let cw = max(container.width, 1)
        let ch = max(container.height, 1)
        let iw = max(image.size.width * image.scale, 1)
        let ih = max(image.size.height * image.scale, 1)
        let imageAspect = iw / ih
        let containerAspect = cw / ch
        if containerAspect > imageAspect {
            let scaledHeight = cw / imageAspect
            let overflowY = max(0, scaledHeight - ch)
            let focalY: CGFloat = containerAspect > 1.35 ? 0.10 : 0.25
            return (cw, scaledHeight, -overflowY * focalY)
        } else {
            let scaledWidth = ch * imageAspect
            return (scaledWidth, ch, 0)
        }
    }
}

/// Reusable 3-layer Dynamic Album Artwork Background: blurred enlarged cover (Layer 1) + luminance-adaptive
/// color & darkness gradient (Layer 2) with optional layered 650ms crossfade between tracks.
struct DynamicArtworkBackground: View {
    var art: WidgetArt?
    var trackKey: String = ""
    var animateTransitions: Bool = false

    @State private var activeArt: WidgetArt?
    @State private var activeKey: String = ""
    @State private var previousArt: WidgetArt?
    @State private var previousKey: String = ""
    @State private var foregroundOpacity: Double = 1

    var body: some View {
        let shownArt = animateTransitions ? (activeArt ?? art) : art
        ZStack {
            Color.black

            if animateTransitions {
                if let prev = previousArt {
                    layerContent(for: prev)
                        .id("prev-\(previousKey)")
                }
                if let curr = shownArt {
                    layerContent(for: curr)
                        .opacity(foregroundOpacity)
                        .id("curr-\(activeKey)")
                } else if previousArt == nil {
                    WidgetPlaceholderArt()
                }
            } else {
                if let art {
                    layerContent(for: art)
                } else {
                    WidgetPlaceholderArt()
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .onAppear {
            guard animateTransitions else { return }
            activeArt = art
            activeKey = trackKey
            foregroundOpacity = 1
        }
        .onChange(of: trackKey) { _, nextKey in
            guard animateTransitions else { return }
            // Wait until incoming art exists before replacing old background so track switches never flash blank.
            guard let nextArt = art else { return }
            transitionTo(nextArt, key: nextKey)
        }
        .onChange(of: art != nil) { _, hasArt in
            guard animateTransitions, hasArt, let nextArt = art else { return }
            if nextArt.cover !== activeArt?.cover || trackKey != activeKey {
                transitionTo(nextArt, key: trackKey)
            }
        }
        .onChange(of: art?.cover) { _, newCover in
            guard animateTransitions, let newCover, let nextArt = art else { return }
            if newCover !== activeArt?.cover {
                transitionTo(nextArt, key: trackKey)
            }
        }
    }

    private func transitionTo(_ nextArt: WidgetArt, key: String) {
        if let current = activeArt, current.cover === nextArt.cover, activeKey == key {
            return
        }
        previousArt = activeArt
        previousKey = activeKey
        activeArt = nextArt
        activeKey = key
        foregroundOpacity = previousArt == nil ? 1 : 0
        withAnimation(.easeInOut(duration: 0.65)) {
            foregroundOpacity = 1
        }
    }

    @ViewBuilder
    private func layerContent(for art: WidgetArt) -> some View {
        let lumAdjust = art.luminance * 0.14

        GeometryReader { proxy in
            let w = max(proxy.size.width, 1)
            let h = max(proxy.size.height, 1)
            let layout = posterLayout(for: art.cover, in: CGSize(width: w, height: h))

            ZStack {
                // Layer 1 (Legacy Mesh OFF base): Cover's own 6×6 ArtworkMesh color backdrop across the card.
                Image(uiImage: art.pillDistorted)
                    .resizable()
                    .widgetAccentedArt()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: w, height: h, alignment: .center)
                    .clipped()

                // ArtworkMeshBackdropStyle scrim + gentle lower legibility floor.
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.06), location: 0),
                        .init(color: Color.black.opacity(0.18 + lumAdjust * 0.5), location: 0.56),
                        .init(color: Color.black.opacity(0.34 + lumAdjust), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Layer 2 (PlayerHeroBanner + BannerDissolve): Crisp unblurred cover dissolving into ArtworkMesh at the slider.
                Image(uiImage: art.cover)
                    .resizable()
                    .widgetAccentedArt()
                    .frame(width: layout.width, height: layout.height)
                    .offset(y: layout.yOffset)
                    .frame(width: w, height: h, alignment: .top)
                    .clipped()
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.28),
                                .init(color: .black.opacity(0.45), location: 0.46),
                                .init(color: .clear, location: 0.60),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                // Lightweight top band contrast fade (mirrors PortraitPlayer.topScrim) for header readability.
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.28 + lumAdjust), location: 0),
                        .init(color: Color.black.opacity(0.10 + lumAdjust * 0.4), location: 0.18),
                        .init(color: .clear, location: 0.34),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    /// Computes aspect-fill geometry anchored at upper-subject framing (focalY ~ 0.16) so faces & cover art stay intact above the dissolve seam.
    private func posterLayout(for image: UIImage, in container: CGSize) -> (width: CGFloat, height: CGFloat, yOffset: CGFloat) {
        let cw = max(container.width, 1)
        let ch = max(container.height, 1)
        let iw = max(image.size.width * image.scale, 1)
        let ih = max(image.size.height * image.scale, 1)
        let imageAspect = iw / ih
        let containerAspect = cw / ch
        if containerAspect > imageAspect {
            let scaledHeight = cw / imageAspect
            let overflowY = max(0, scaledHeight - ch)
            return (cw * 1.01, scaledHeight * 1.01, -overflowY * 0.16)
        } else {
            let scaledWidth = ch * imageAspect
            return (scaledWidth * 1.01, ch * 1.01, 0)
        }
    }
}

/// Dynamic Album Artwork backdrop adapter used by 4×1 Pill WidgetKit and live previews.
struct WidgetPillBackdrop: View {
    var art: WidgetArt?
    var trackKey: String = ""
    var animateTransitions: Bool = false

    var body: some View {
        DynamicArtworkBackground(art: art, trackKey: trackKey, animateTransitions: animateTransitions)
    }
}

/// Tactile transport glyph button with optional foreground tint and slim active highlight pill.
struct WidgetControl<Intent: AppIntent>: View {
    var intent: Intent
    var symbol: String
    var label: String
    var opacity: Double
    var isLive: Bool
    var glyph: CGFloat
    var height: CGFloat
    var fillsWidth = true
    var tint: Color = .white
    var pillHighlight = false

    var body: some View {
        let icon = Image(systemName: symbol)
            .font(.system(size: glyph, weight: .semibold))
            .foregroundStyle(tint)
            .opacity(opacity)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(width: fillsWidth ? nil : max(28, height * 0.85), height: height)
            .background {
                if pillHighlight {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.18))
                        .frame(width: 28, height: 24)
                }
            }
            .contentShape(Rectangle())
        if isLive {
            Button(intent: intent) { icon }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
        } else {
            icon.accessibilityLabel(label)
        }
    }
}

/// Focal play/pause button variants (frosted glass disc, solid white hero disc, or dark OLED capsule).
enum WidgetPlayButtonAppearance {
    case frostedCircle(size: CGFloat)
    case solidWhiteCircle(size: CGFloat)
    case minimalCapsule(width: CGFloat, height: CGFloat)
}

struct WidgetPlayControl: View {
    var face: WidgetFace
    var appearance: WidgetPlayButtonAppearance
    var glyphSize: CGFloat

    var body: some View {
        let buttonFace = Group {
            switch appearance {
            case .frostedCircle(let size):
                Image(systemName: face.toggleSymbol)
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.18), in: Circle())
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.8)
                    }
            case .solidWhiteCircle(let size):
                Image(systemName: face.toggleSymbol)
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.90))
                    .frame(width: size, height: size)
                    .background(.white.opacity(face.hasTrack ? 0.96 : 0.40), in: Circle())
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            case .minimalCapsule(let width, let height):
                Image(systemName: face.toggleSymbol)
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: width, height: height)
                    .background(.white.opacity(0.14), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.8)
                    }
            }
        }
        .opacity(face.opacity(.togglePlayPause))

        if face.hasTrack {
            Button(intent: TogglePlaybackIntent()) { buttonFace }
                .buttonStyle(.plain)
                .accessibilityLabel(face.toggleLabel)
        } else {
            buttonFace.accessibilityLabel(face.toggleLabel)
        }
    }
}

extension View {
    /// Draws widget backgrounds directly behind foreground content over an opaque `.black` containerBackground on WidgetKit
    /// unless `useGlassContainer` is true, in which case the background renders inside a dark-forced `.ultraThinMaterial`
    /// `containerBackground` so Liquid Glass never turns blinding white in iOS Light Mode.
    @ViewBuilder
    func widgetBackground<Background: View>(
        _ canvas: WidgetCanvas,
        borderOpacity: Double = 0,
        useGlassContainer: Bool = false,
        @ViewBuilder _ background: () -> Background
    ) -> some View {
        switch canvas {
        case .widgetKit:
            if useGlassContainer {
                self.containerBackground(for: .widget) {
                    ZStack {
                        Color.black.opacity(0.38)
                        Rectangle().fill(.ultraThinMaterial)
                        background()
                    }
                    .environment(\.colorScheme, .dark)
                    .overlay {
                        if borderOpacity > 0 {
                            ContainerRelativeShape()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(borderOpacity), .white.opacity(borderOpacity * 0.22)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1
                                )
                        }
                    }
                }
            } else {
                ZStack {
                    background()
                    self
                }
                .containerBackground(Color.black, for: .widget)
            }
        case .inline:
            self.background {
                if useGlassContainer {
                    ZStack {
                        Color.black.opacity(0.38)
                        Rectangle().fill(.ultraThinMaterial)
                        background()
                    }
                    .environment(\.colorScheme, .dark)
                } else {
                    background()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                if borderOpacity > 0 {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            useGlassContainer
                                ? LinearGradient(
                                    colors: [.white.opacity(borderOpacity), .white.opacity(borderOpacity * 0.22)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                : LinearGradient(
                                    colors: [.white.opacity(borderOpacity), .white.opacity(borderOpacity)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                            lineWidth: 1
                        )
                }
            }
        }
    }
}

extension Image {
    /// Preserves true full-color album covers in iOS 18+ WidgetKit containers instead of desaturating them.
    @ViewBuilder
    func widgetAccentedArt() -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            self.widgetAccentedRenderingMode(.fullColor)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Renders the cropped Home Screen wallpaper slice with optional dimming when a widget is idle.
struct TransparentIdleBackdrop: View {
    var image: UIImage
    var dimOpacity: Double

    var body: some View {
        Color.clear
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedArt()
                    .aspectRatio(contentMode: .fill)
            }
            .overlay {
                if dimOpacity > 0 {
                    Color.black.opacity(dimOpacity)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// The 2×2 (`systemSmall`) widget supporting `.artwork`, `.glass`, `.vinyl`, and `.minimal`.
struct CompactWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var style: WidgetStyle = .artwork
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now
    var idleWallpaper: UIImage? = nil
    var idleDimOpacity: Double = 0.16

    static let band: CGFloat = 72

    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        Group {
            if canvas == .widgetKit && !showsBackground {
                // Full-bleed Home Screen artwork lives outside the container for some styles.
                // Use only foreground content when WidgetKit removes the background.
                StandByWidgetContent(face: face, art: art, style: style)
                    .padding(.horizontal, max(8, margins.leading, margins.trailing))
                    .padding(.vertical, max(8, margins.top, margins.bottom))
                    .containerBackground(.clear, for: .widget)
            } else {
                StyledCompactContent(face: face, art: art, style: style)
                    .styleBackground(
                        style,
                        art: art,
                        band: Self.band,
                        canvas: canvas,
                        idleWallpaper: snapshot == nil ? idleWallpaper : nil,
                        idleDimOpacity: idleDimOpacity
                    )
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .widgetURL(SharedConstants.openPlayerURL)
    }
}

/// The 4×2 (`systemMedium`) wide widget supporting `.artwork`, `.glass`, `.vinyl`, and `.minimal`.
struct WideWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var style: WidgetStyle = .artwork
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now
    var idleWallpaper: UIImage? = nil
    var idleDimOpacity: Double = 0.16

    static let band: CGFloat = 64

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        StyledWideContent(face: face, art: art, style: style)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .styleBackground(
                style,
                art: art,
                band: Self.band,
                canvas: canvas,
                idleWallpaper: snapshot == nil ? idleWallpaper : nil,
                idleDimOpacity: idleDimOpacity
            )
            .widgetURL(SharedConstants.openPlayerURL)
    }
}

/// The 4×1 Dynamic Album Artwork music bar placed in the `.systemMedium` slot.
struct PillWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var style: WidgetStyle = .artwork
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now
    var interaction: PillWidgetInteraction? = nil
    var animateTransitions: Bool = false
    var idleWallpaper: UIImage? = nil
    var idleDimOpacity: Double = 0.16

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        StyledPillContent(face: face, art: art, style: style, interaction: interaction)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .pillBackground(
                style,
                art: art,
                trackKey: snapshot?.videoId ?? "idle",
                animateTransitions: animateTransitions,
                canvas: canvas,
                idleWallpaper: snapshot == nil ? idleWallpaper : nil,
                idleDimOpacity: idleDimOpacity
            )
            .widgetURL(interaction == nil ? SharedConstants.openPlayerURL : nil)
    }
}
